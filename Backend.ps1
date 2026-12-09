# Backend fuer die Rust/GPUI-Oberflaeche (VMDeploy.exe).
#
#   -Server        : Abfrage-Server. Liest JSON-Anfragen zeilenweise von stdin
#                    ({"id":1,"cmd":"vms","args":{...}}) und antwortet je Zeile mit
#                    {"id":1,"ok":true,"data":...}. Fuer schnelle Abfragen (Listen, Konfiguration).
#   -Op <Name>     : Lange Vorgaenge (Deploy, VM-Aktionen, Editionen lesen, Template loeschen).
#                    Log-Zeilen gehen als Text nach stdout, das Ergebnis als letzte Zeile
#                    "@@RESULT <json>" bzw. "@@ERROR <text>".
param(
    [switch]$Server,
    [string]$Op,
    [string]$ArgsBase64
)

$ErrorActionPreference = 'Stop'
$ProgressPreference    = 'SilentlyContinue'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
[Console]::InputEncoding  = New-Object System.Text.UTF8Encoding($false)
Import-Module (Join-Path $PSScriptRoot 'VMDeploy.psm1') -Force -DisableNameChecking

function Out-Line { param([string]$s) [Console]::Out.WriteLine($s); [Console]::Out.Flush() }
function ConvertTo-OneLineJson { param($o) if ($null -eq $o) { 'null' } else { ConvertTo-Json -InputObject $o -Depth 6 -Compress } }

function Get-HostInfo {
    $cs = Get-CimInstance Win32_ComputerSystem
    [pscustomobject]@{
        LogicalProcessors = [int]$cs.NumberOfLogicalProcessors
        MemoryGB          = [math]::Round($cs.TotalPhysicalMemory / 1GB)
        ComputerName      = $env:COMPUTERNAME
    }
}

function Get-TemplatesForUi {
    @(Get-VMDTemplate | ForEach-Object {
        [pscustomobject]@{
            Name      = [string]$_.Name
            Status    = [string]$_.Status
            Phase     = [string]$_.Phase
            Edition   = [string]$_.Edition
            Language  = [string]$_.Language
            SizeGB    = [double]$_.SizeGB
            Created   = [string]$_.Created
            Folder    = [string]$_.Folder
            BuildVM   = [string]$_.BuildVM
            Software  = @($_.Software | ForEach-Object { [string]$_ })
            Error     = [string]$_.Error
        }
    })
}

function Get-VmsForUi {
    param([bool]$All)
    @(Get-VMDVirtualMachine -All:$All | Sort-Object Name | ForEach-Object {
        [pscustomobject]@{
            Name = [string]$_.Name; Status = [string]$_.Status; State = [string]$_.State
            CPU = [int]$_.CPU; RAM = [string]$_.RAM; IP = [string]$_.IP; Uptime = [string]$_.Uptime
            Template = [string]$_.Template; User = [string]$_.Benutzer; Checkpoints = [int]$_.Checkpoints
            Created = [string]$_.Erstellt; Managed = [bool]$_.Managed
        }
    })
}

function Invoke-Query {
    param([string]$Cmd, $A)
    switch ($Cmd) {
        'ping'      { 'pong' }
        'config'    { & (Get-Module VMDeploy) { $script:Config = $null }; Get-VMDConfig }
        'host'      { Get-HostInfo }
        'switches'  { @(Get-VMSwitch | ForEach-Object { [string]$_.Name }) }
        'isos'      { @(Get-VMDIsoList | ForEach-Object { [pscustomobject]@{ Name = $_.Name; FullName = $_.FullName; SizeGB = [math]::Round($_.Length / 1GB, 1) } }) }
        'templates' { Get-TemplatesForUi }
        'vms'       { Get-VmsForUi -All ([bool]$A.all) }
        'winget'    {
            $f = Join-Path $PSScriptRoot 'Software\winget.txt'
            if (Test-Path $f) { [string](Get-Content $f -Raw -Encoding UTF8) } else { '' }
        }
        'save-winget' {
            Set-Content -Path (Join-Path $PSScriptRoot 'Software\winget.txt') -Value ([string]$A.text) -Encoding UTF8
            $true
        }
        'set-local-config' { Set-VMDLocalConfig -Name ([string]$A.name) -Value $A.value; $true }
        'script-counts' {
            $count = { param($d) @(Get-ChildItem (Join-Path $PSScriptRoot $d) -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -in '.ps1', '.cmd', '.bat' }).Count }
            [pscustomobject]@{ Template = (& $count 'Software\Scripts'); PostDeploy = (& $count 'Software\PostDeploy') }
        }
        'next-vm-name' {
            $existing = @(Get-VM | ForEach-Object Name)
            $n = 'Test-VM'
            for ($i = 1; $i -lt 1000; $i++) { $c = 'Test-{0:00}' -f $i; if ($existing -notcontains $c) { $n = $c; break } }
            $n
        }
        'vm-exists' { [bool](Get-VM -Name ([string]$A.name) -ErrorAction SilentlyContinue) }
        'start-build' {
            $name = [string]$A.Name
            $existing = Get-VMDTemplate -Name $name
            if ($existing) {
                if ($existing.Status -in 'Ready', 'Building') { throw "Template '$name' existiert bereits." }
                Remove-VMDTemplate -Name $name
            }
            $pf = Join-Path $env:TEMP "vmd-build-$name.json"
            $A | ConvertTo-Json -Depth 5 | Set-Content $pf -Encoding UTF8
            Start-Process powershell.exe -WindowStyle Hidden -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'Invoke-VMDTemplateBuild.ps1')`" -ParamFile `"$pf`""
            $true
        }
        'connect' { Start-Process vmconnect.exe -ArgumentList 'localhost', "`"$([string]$A.name)`""; $true }
        'open-path' { Start-Process explorer.exe "`"$([string]$A.path)`""; $true }
        'open-file' { if (Test-Path ([string]$A.path)) { Start-Process notepad.exe "`"$([string]$A.path)`"" }; $true }
        default     { throw "Unbekannter Befehl: $Cmd" }
    }
}

# ---------------------------------------------------------------- Server-Modus
if ($Server) {
    while ($true) {
        $line = [Console]::In.ReadLine()
        if ($null -eq $line) { break }
        if (-not $line.Trim()) { continue }
        $id = 0
        try {
            $req = $line | ConvertFrom-Json
            $id = $req.id
            $data = Invoke-Query -Cmd $req.cmd -A $req.args
            Out-Line ('{{"id":{0},"ok":true,"data":{1}}}' -f $id, (ConvertTo-OneLineJson $data))
        } catch {
            Out-Line ('{{"id":{0},"ok":false,"error":{1}}}' -f $id, (ConvertTo-OneLineJson $_.Exception.Message))
        }
    }
    exit 0
}

# ---------------------------------------------------------------- Vorgangs-Modus
if ($Op) {
    $A = if ($ArgsBase64) { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($ArgsBase64)) | ConvertFrom-Json } else { [pscustomobject]@{} }
    try {
        $result = switch ($Op) {
            'Deploy' {
                $p = @{}
                foreach ($prop in $A.PSObject.Properties) { $p[$prop.Name] = $prop.Value }
                foreach ($k in 'CPU', 'MemoryGB') { if ($p.ContainsKey($k)) { $p[$k] = [int]$p[$k] } }
                foreach ($k in 'DynamicMemory', 'AutoLogon', 'LinkedClone', 'Start', 'Connect', 'CheckpointWhenReady') { if ($p.ContainsKey($k)) { $p[$k] = [bool]$p[$k] } }
                if (-not $p.SwitchName) { $p.Remove('SwitchName') }
                New-VMDVirtualMachine @p
                $true
            }
            'Editions' { @(Get-VMDIsoEditions -IsoPath ([string]$A.IsoPath)) }
            'RemoveTemplate' { Remove-VMDTemplate -Name ([string]$A.Name); $true }
            'VmAction' {
                foreach ($n in @($A.Names)) {
                    try {
                        switch ([string]$A.Action) {
                            'start'      { Start-VM -Name $n; Write-VMDLog "[$n] gestartet." 'OK' }
                            'shutdown'   { Stop-VM -Name $n -Force; Write-VMDLog "[$n] heruntergefahren." 'OK' }
                            'turnoff'    { Stop-VM -Name $n -TurnOff -Force; Write-VMDLog "[$n] ausgeschaltet." 'OK' }
                            'checkpoint' { $cp = "Checkpoint $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"; Checkpoint-VM -Name $n -SnapshotName $cp; Write-VMDLog "[$n] $cp erstellt." 'OK' }
                            'revert' {
                                $s = Get-VMSnapshot -VMName $n | Sort-Object CreationTime | Select-Object -Last 1
                                if (-not $s) { throw 'Kein Checkpoint vorhanden.' }
                                Restore-VMSnapshot -VMSnapshot $s -Confirm:$false
                                if ((Get-VM -Name $n).State -eq 'Off') { Start-VM -Name $n }
                                Write-VMDLog "[$n] zurückgesetzt auf '$($s.Name)'." 'OK'
                            }
                            'delete'     { Remove-VMDVirtualMachine -Name $n }
                            default      { throw "Unbekannte Aktion $($A.Action)" }
                        }
                    } catch { Write-VMDLog "[$n] $($_.Exception.Message)" 'ERROR' }
                }
                $true
            }
            default { throw "Unbekannter Vorgang: $Op" }
        }
        Out-Line ('@@RESULT ' + (ConvertTo-OneLineJson $result))
        exit 0
    } catch {
        Out-Line ('@@ERROR ' + $_.Exception.Message)
        exit 1
    }
}
