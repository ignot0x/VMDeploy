#Requires -Version 5.1
# VMDeploy - Kernfunktionen: Templates aus ISO bauen, Test-VMs daraus bereitstellen.

Import-Module Hyper-V -ErrorAction Stop
Import-Module Dism -ErrorAction SilentlyContinue

$script:ModuleRoot = $PSScriptRoot
$script:Config     = $null
$script:LogQueue   = $null
$script:LogFile    = $null
$script:BuildMarker = 'VMDeploy'

# ---------------------------------------------------------------- Basis

function Get-VMDConfig {
    # config.json = Standardwerte (im Repo). config.local.json = eigene Werte (nicht im Repo), ueberschreibt einzelne Felder.
    if (-not $script:Config) {
        $cfg = Get-Content (Join-Path $script:ModuleRoot 'config.json') -Raw -Encoding UTF8 | ConvertFrom-Json
        $localFile = Join-Path $script:ModuleRoot 'config.local.json'
        if (Test-Path $localFile) {
            $local = Get-Content $localFile -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($p in $local.PSObject.Properties) {
                $target = $cfg.PSObject.Properties[$p.Name]
                if ($target -and $target.Value -is [pscustomobject] -and $p.Value -is [pscustomobject]) {
                    foreach ($sub in $p.Value.PSObject.Properties) {
                        $target.Value | Add-Member -NotePropertyName $sub.Name -NotePropertyValue $sub.Value -Force
                    }
                } else {
                    $cfg | Add-Member -NotePropertyName $p.Name -NotePropertyValue $p.Value -Force
                }
            }
        }
        $script:Config = $cfg
    }
    $script:Config
}

function Set-VMDLocalConfig {
    # Speichert einen Top-Level-Wert in config.local.json (eigene Einstellungen, nicht im Repo).
    param([Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)]$Value)
    $file = Join-Path $script:ModuleRoot 'config.local.json'
    $local = if (Test-Path $file) { Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{} }
    $local | Add-Member -NotePropertyName $Name -NotePropertyValue $Value -Force
    $local | ConvertTo-Json -Depth 5 | Set-Content $file -Encoding UTF8
    $script:Config = $null
}

function Get-VMDPath {
    param([ValidateSet('Root','Templates','VMs','Logs','IsoCache','Cache')][string]$Kind = 'Root')
    $root = (Get-VMDConfig).DataRoot
    $p = if ($Kind -eq 'Root') { $root } else { Join-Path $root $Kind }
    if (-not (Test-Path $p)) { New-Item -ItemType Directory -Path $p -Force | Out-Null }
    $p
}

function Set-VMDLogQueue { param($Queue) $script:LogQueue = $Queue }
function Set-VMDLogFile  { param([string]$Path) $script:LogFile = $Path }

function Write-VMDLog {
    param([string]$Message, [ValidateSet('INFO','WARN','ERROR','OK')][string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    if ($script:LogQueue) { $script:LogQueue.Enqueue($line) }
    if ($script:LogFile)  { try { Add-Content -Path $script:LogFile -Value $line -Encoding UTF8 } catch {} }
    if (-not $script:LogQueue -and -not $script:LogFile) { Write-Host $line }
    try {
        $daily = Join-Path (Get-VMDPath Logs) ('vmdeploy-{0:yyyy-MM-dd}.log' -f (Get-Date))
        Add-Content -Path $daily -Value $line -Encoding UTF8
    } catch {}
}

function Get-VMDFreeDriveLetter {
    param([string[]]$Exclude = @())
    $used = New-Object System.Collections.Generic.List[string]
    Get-CimInstance Win32_LogicalDisk | ForEach-Object { $used.Add($_.DeviceID.Substring(0,1)) }
    Get-PSDrive -PSProvider FileSystem | ForEach-Object { $used.Add($_.Name) }
    try { Get-ChildItem HKCU:\Network -ErrorAction Stop | ForEach-Object { $used.Add($_.PSChildName) } } catch {}
    foreach ($e in $Exclude) { $used.Add($e) }
    foreach ($c in [char[]]'YXWVUTSRQOKJHGFED') {
        if ($used -notcontains [string]$c) { return [string]$c }
    }
    throw 'Kein freier Laufwerksbuchstabe gefunden.'
}

function ConvertTo-VMDComputerName {
    param([string]$Name)
    $cn = ($Name -replace '[^A-Za-z0-9-]', '')
    if ($cn.Length -gt 15) { $cn = $cn.Substring(0, 15) }
    $cn = $cn.Trim('-')
    if (-not $cn) { $cn = 'TESTVM' }
    $cn.ToUpper()
}

function ConvertTo-PsLiteral { param([string]$s) "'" + ($s -replace "'", "''") + "'" }

# ---------------------------------------------------------------- ISO

function Get-VMDIsoList {
    $folder = (Get-VMDConfig).IsoFolder
    if (-not (Test-Path $folder)) { return @() }
    Get-ChildItem -Path $folder -Filter *.iso -File -ErrorAction SilentlyContinue | Sort-Object Name
}

function Mount-VMDIso {
    # Gibt @{ Root='X:\'; IsoPath=...; WeMounted=$bool } zurueck. Faellt bei Netzwerkproblemen auf lokale Kopie zurueck.
    param([Parameter(Mandatory)][string]$IsoPath)
    if (-not (Test-Path $IsoPath)) {
        throw "ISO nicht erreichbar: $IsoPath  (Tipp: Netzlaufwerke sind in Admin-Prozessen nicht sichtbar - UNC-Pfad in config.json verwenden.)"
    }

    $tryMount = {
        param($p)
        $img = Get-DiskImage -ImagePath $p -ErrorAction Stop
        $we = $false
        if (-not $img.Attached) { Mount-DiskImage -ImagePath $p -StorageType ISO -ErrorAction Stop | Out-Null; $we = $true }
        for ($i = 0; $i -lt 20; $i++) {
            $vol = Get-DiskImage -ImagePath $p | Get-Volume -ErrorAction SilentlyContinue | Select-Object -First 1
            if ($vol -and $vol.DriveLetter) { return @{ Root = "$($vol.DriveLetter):\"; IsoPath = $p; WeMounted = $we } }
            Start-Sleep -Milliseconds 500
        }
        throw "ISO gemountet, aber kein Laufwerksbuchstabe: $p"
    }

    try {
        return (& $tryMount $IsoPath)
    } catch {
        if ($IsoPath -notlike '\\*') { throw }
        Write-VMDLog "ISO kann nicht direkt vom Netzwerk gemountet werden ($($_.Exception.Message)) - kopiere lokal..." 'WARN'
        $item  = Get-Item $IsoPath
        $local = Join-Path (Get-VMDPath IsoCache) $item.Name
        if (-not (Test-Path $local) -or (Get-Item $local).Length -ne $item.Length) {
            Copy-Item -Path $IsoPath -Destination $local -Force
        }
        return (& $tryMount $local)
    }
}

function Dismount-VMDIso {
    param($Mount)
    if ($Mount -and $Mount.WeMounted) {
        try { Dismount-DiskImage -ImagePath $Mount.IsoPath -ErrorAction Stop | Out-Null } catch {}
    }
}

function Get-VMDWimPath {
    param([string]$IsoRoot)
    foreach ($n in 'install.wim', 'install.esd', 'install.swm') {
        $p = Join-Path $IsoRoot "sources\$n"
        if (Test-Path $p) { return $p }
    }
    throw "Keine install.wim/install.esd auf der ISO gefunden ($IsoRoot)."
}

function Get-VMDArchName { param($a) switch ([int]$a) { 0 {'x86'} 5 {'arm'} 9 {'x64'} 12 {'arm64'} default {"$a"} } }

function Get-VMDIsoEditions {
    param([Parameter(Mandatory)][string]$IsoPath)
    $item = Get-Item $IsoPath -ErrorAction Stop
    $key  = '{0}|{1}|{2}' -f $item.FullName, $item.Length, $item.LastWriteTimeUtc.Ticks
    $cacheFile = Join-Path (Get-VMDPath Cache) 'isoinfo.json'
    $cache = @{}
    if (Test-Path $cacheFile) {
        try { (Get-Content $cacheFile -Raw -Encoding UTF8 | ConvertFrom-Json).PSObject.Properties | ForEach-Object { $cache[$_.Name] = $_.Value } } catch {}
    }
    if ($cache.ContainsKey($key)) { return @($cache[$key]) }

    Write-VMDLog "Lese Editionen aus $($item.Name) ..."
    $m = Mount-VMDIso -IsoPath $IsoPath
    try {
        $wim = Get-VMDWimPath $m.Root
        $result = foreach ($img in (Get-WindowsImage -ImagePath $wim -ErrorAction Stop)) {
            $d = Get-WindowsImage -ImagePath $wim -Index $img.ImageIndex -ErrorAction Stop
            $lang = @($d.Languages)[[int]$d.DefaultLanguageIndex]
            if (-not $lang) { $lang = @($d.Languages)[0] }
            [pscustomobject]@{
                Index        = [int]$img.ImageIndex
                Name         = $d.ImageName
                Architecture = Get-VMDArchName $d.Architecture
                Language     = ("$lang" -replace '\s*\(.*\)', '').Trim()
                Version      = "$($d.Version)"
            }
        }
    } finally { Dismount-VMDIso $m }

    $cache[$key] = @($result)
    try { $cache | ConvertTo-Json -Depth 5 | Set-Content $cacheFile -Encoding UTF8 } catch {}
    Write-VMDLog "$(@($result).Count) Editionen gefunden." 'OK'
    @($result)
}

# ---------------------------------------------------------------- VHD-Helfer

function Invoke-VMDWithMountedVhd {
    # Mountet eine VHDX, findet die Windows-Partition und ruft $Action mit dem Laufwerksstamm (z.B. 'W:\') auf.
    param([Parameter(Mandatory)][string]$VhdPath, [Parameter(Mandatory)][scriptblock]$Action, [switch]$ReadOnly)
    $disk = Mount-VHD -Path $VhdPath -Passthru -ReadOnly:$ReadOnly -ErrorAction Stop | Get-Disk
    try {
        Start-Sleep -Milliseconds 800
        $root = $null
        $parts = Get-Partition -DiskNumber $disk.Number | Where-Object { $_.GptType -eq '{ebd0a0a2-b9e5-4433-87c0-68b6b72699c7}' -or $_.Type -eq 'Basic' -or $_.Type -eq 'IFS' }
        foreach ($p in $parts) {
            $dl = "$($p.DriveLetter)".Trim([char]0).Trim()
            if (-not $dl) {
                $dl = Get-VMDFreeDriveLetter
                Set-Partition -DiskNumber $disk.Number -PartitionNumber $p.PartitionNumber -NewDriveLetter $dl -ErrorAction Stop
                Start-Sleep -Milliseconds 500
            }
            if (Test-Path "$($dl):\Windows\System32") { $root = "$($dl):\"; break }
        }
        if (-not $root) { throw "Keine Windows-Partition in $VhdPath gefunden." }
        & $Action $root
    } finally {
        Dismount-VHD -Path $VhdPath -ErrorAction SilentlyContinue
    }
}

function Write-VMDTextFile {
    param([string]$Path, [string]$Content, [switch]$Bom)
    $dir = Split-Path $Path -Parent
    if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $enc = New-Object System.Text.UTF8Encoding($Bom.IsPresent)
    [IO.File]::WriteAllText($Path, $Content, $enc)
}

# ---------------------------------------------------------------- Unattend & Gast-Skripte

function New-VMDUnattendXml {
    param(
        [Parameter(Mandatory)][string]$ComputerName,
        [string]$UILanguage,
        [Parameter(Mandatory)][string]$AdminPassword,
        [string]$AutoLogonUser,
        [string]$AutoLogonPassword,
        [int]$AutoLogonCount = 9999999,
        [string[]]$FirstLogonCommands = @()
    )
    $cfg = Get-VMDConfig
    $loc = $cfg.Locale
    if (-not $UILanguage) { $UILanguage = $loc.FallbackUILanguage }
    $x = { param($s) [Security.SecurityElement]::Escape([string]$s) }
    $c = 'processorArchitecture="amd64" publicKeyToken="31bf3856ad364e35" language="neutral" versionScope="nonSxS"'

    $autoLogon = ''
    if ($AutoLogonUser) {
        $autoLogon = @"
      <AutoLogon>
        <Enabled>true</Enabled>
        <Username>$(& $x $AutoLogonUser)</Username>
        <Password><Value>$(& $x $AutoLogonPassword)</Value><PlainText>true</PlainText></Password>
        <LogonCount>$AutoLogonCount</LogonCount>
      </AutoLogon>
"@
    }
    $flc = ''
    if ($FirstLogonCommands.Count) {
        $i = 0
        $items = foreach ($cmd in $FirstLogonCommands) {
            $i++
            "        <SynchronousCommand wcm:action=`"add`"><Order>$i</Order><CommandLine>$(& $x $cmd)</CommandLine><RequiresUserInput>false</RequiresUserInput></SynchronousCommand>"
        }
        $flc = "      <FirstLogonCommands>`r`n$($items -join "`r`n")`r`n      </FirstLogonCommands>"
    }

@"
<?xml version="1.0" encoding="utf-8"?>
<unattend xmlns="urn:schemas-microsoft-com:unattend" xmlns:wcm="http://schemas.microsoft.com/WMIConfig/2002/State">
  <settings pass="specialize">
    <component name="Microsoft-Windows-Shell-Setup" $c>
      <ComputerName>$(& $x $ComputerName)</ComputerName>
      <TimeZone>$(& $x $loc.TimeZone)</TimeZone>
    </component>
    <component name="Microsoft-Windows-Deployment" $c>
      <RunSynchronous>
        <RunSynchronousCommand wcm:action="add"><Order>1</Order><Path>reg.exe add HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\OOBE /v BypassNRO /t REG_DWORD /d 1 /f</Path></RunSynchronousCommand>
        <RunSynchronousCommand wcm:action="add"><Order>2</Order><Path>powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\VMD-Specialize.ps1</Path></RunSynchronousCommand>
      </RunSynchronous>
    </component>
  </settings>
  <settings pass="oobeSystem">
    <component name="Microsoft-Windows-International-Core" $c>
      <InputLocale>$(& $x $loc.InputLocale)</InputLocale>
      <SystemLocale>$(& $x $loc.SystemLocale)</SystemLocale>
      <UILanguage>$(& $x $UILanguage)</UILanguage>
      <UserLocale>$(& $x $loc.UserLocale)</UserLocale>
    </component>
    <component name="Microsoft-Windows-Shell-Setup" $c>
      <OOBE>
        <HideEULAPage>true</HideEULAPage>
        <HideOEMRegistrationScreen>true</HideOEMRegistrationScreen>
        <HideOnlineAccountScreens>true</HideOnlineAccountScreens>
        <HideWirelessSetupInOOBE>true</HideWirelessSetupInOOBE>
        <HideLocalAccountScreen>true</HideLocalAccountScreen>
        <ProtectYourPC>3</ProtectYourPC>
      </OOBE>
      <UserAccounts>
        <AdministratorPassword><Value>$(& $x $AdminPassword)</Value><PlainText>true</PlainText></AdministratorPassword>
      </UserAccounts>
$autoLogon
$flc
      <TimeZone>$(& $x $loc.TimeZone)</TimeZone>
    </component>
  </settings>
</unattend>
"@
}

function New-VMDSpecializeScript {
    # Legt den lokalen Admin-Benutzer sprachunabhaengig an (Administratoren-Gruppe per SID) und entfernt alte Benutzer.
    param([string]$UserName, [string]$Password, [string[]]$RemoveUsers = @())
    $remove = ($RemoveUsers | ForEach-Object { ConvertTo-PsLiteral $_ }) -join ','
    if (-not $remove) { $remove = '' }
@"
`$ErrorActionPreference = 'Continue'
New-Item -ItemType Directory -Path 'C:\ProgramData\VMDeploy' -Force | Out-Null
Start-Transcript -Path 'C:\ProgramData\VMDeploy\specialize.log' -Append | Out-Null
`$user = $(ConvertTo-PsLiteral $UserName)
`$pw   = $(ConvertTo-PsLiteral $Password)
`$adminGroupSid = 'S-1-5-32-544'
try {
    `$sec = ConvertTo-SecureString `$pw -AsPlainText -Force
    if (Get-LocalUser -Name `$user -ErrorAction SilentlyContinue) {
        Set-LocalUser -Name `$user -Password `$sec -PasswordNeverExpires `$true
    } else {
        New-LocalUser -Name `$user -Password `$sec -FullName `$user -PasswordNeverExpires -AccountNeverExpires -ErrorAction Stop | Out-Null
    }
    Add-LocalGroupMember -SID `$adminGroupSid -Member `$user -ErrorAction SilentlyContinue
} catch {
    "LocalAccounts-Modul fehlgeschlagen: `$_ - verwende net.exe"
    net.exe user `$user `$pw /add /expires:never
    `$grp = (New-Object Security.Principal.SecurityIdentifier(`$adminGroupSid)).Translate([Security.Principal.NTAccount]).Value.Split('\')[-1]
    net.exe localgroup `$grp `$user /add
    wmic.exe useraccount where "name='`$user'" set PasswordExpires=false
}
foreach (`$old in @($remove)) {
    if (-not `$old -or `$old -eq `$user) { continue }
    `$u = Get-LocalUser -Name `$old -ErrorAction SilentlyContinue
    if (`$u) {
        `$sid = `$u.SID.Value
        Remove-LocalUser -Name `$old -ErrorAction SilentlyContinue
        try { Get-CimInstance Win32_UserProfile | Where-Object { `$_.SID -eq `$sid } | Remove-CimInstance -ErrorAction Stop } catch {
            Remove-Item "C:\Users\`$old" -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\`$sid" -Recurse -Force -ErrorAction SilentlyContinue
        }
        "Benutzer `$old entfernt."
    }
}
Stop-Transcript | Out-Null
"@
}

function New-VMDFirstLogonScript {
@'
$ErrorActionPreference = 'Continue'
$base = 'C:\ProgramData\VMDeploy'
New-Item -ItemType Directory -Path $base -Force | Out-Null
Start-Transcript -Path "$base\firstlogon.log" -Append | Out-Null
$pd = 'C:\Windows\Setup\Scripts\VMD-PostDeploy'
if (Test-Path $pd) {
    Get-ChildItem $pd -File | Where-Object { $_.Extension -in '.ps1', '.cmd', '.bat' } | Sort-Object Name | ForEach-Object {
        "=== $($_.Name)"
        if ($_.Extension -eq '.ps1') { & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $_.FullName }
        else { & cmd.exe /c "`"$($_.FullName)`"" }
        "=== ExitCode $LASTEXITCODE"
    }
}
Remove-Item 'C:\Windows\Setup\Scripts\VMD-*' -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item 'C:\Windows\Panther\unattend.xml' -Force -ErrorAction SilentlyContinue
Set-Content -Path "$base\ready.txt" -Value (Get-Date -Format o)
Stop-Transcript | Out-Null
'@
}

function Install-VMDBootloader {
    # Schreibt den UEFI-Bootloader auf die EFI-Partition. Versucht zuerst bcdboot aus dem Image, dann das des Hosts.
    # Erfolg = Bootdateien liegen tatsaechlich auf der EFI-Partition (Exit-Code allein ist nicht verlaesslich).
    param([string]$WindowsDrive, [string]$SystemDrive)
    $bootFile = "$($SystemDrive):\EFI\Microsoft\Boot\bootmgfw.efi"
    $bcdFile  = "$($SystemDrive):\EFI\Microsoft\Boot\BCD"
    $tools = @("$($WindowsDrive):\Windows\System32\bcdboot.exe", "$env:windir\System32\bcdboot.exe") | Select-Object -Unique
    foreach ($exe in $tools) {
        if (-not (Test-Path $exe)) { Write-VMDLog "bcdboot nicht gefunden: $exe" 'WARN'; continue }
        $outFile = Join-Path $env:TEMP "vmd-bcdboot-$PID.out"
        $errFile = Join-Path $env:TEMP "vmd-bcdboot-$PID.err"
        $bcdArgs = @("$($WindowsDrive):\Windows", '/s', "$($SystemDrive):", '/f', 'UEFI', '/v')
        Write-VMDLog "Starte: $exe $($bcdArgs -join ' ')"
        try {
            $p = Start-Process -FilePath $exe -ArgumentList $bcdArgs -NoNewWindow -Wait -PassThru `
                    -RedirectStandardOutput $outFile -RedirectStandardError $errFile -ErrorAction Stop
            $code = $p.ExitCode
        } catch {
            $code = 'Startfehler'; Write-VMDLog "  $($_.Exception.Message)" 'WARN'
        }
        $out = @(Get-Content $outFile, $errFile -ErrorAction SilentlyContinue | Where-Object { $_.Trim() })
        Remove-Item $outFile, $errFile -Force -ErrorAction SilentlyContinue
        $out | Select-Object -Last 15 | ForEach-Object { Write-VMDLog "  bcdboot: $_" }
        $ok = (Test-Path $bootFile) -and (Test-Path $bcdFile)
        Write-VMDLog "  ExitCode=$code  Bootdateien vorhanden=$ok"
        if ($ok) { Write-VMDLog 'Bootloader installiert.' 'OK'; return }
    }
    $ls = try { (Get-ChildItem "$($SystemDrive):\" -Recurse -ErrorAction Stop | Select-Object -First 20 | ForEach-Object FullName) -join ', ' } catch { "nicht lesbar: $($_.Exception.Message)" }
    throw "bcdboot fehlgeschlagen - keine Bootdateien auf $($SystemDrive): (Inhalt: $ls)"
}

# ---------------------------------------------------------------- Templates

function Get-VMDTemplate {
    param([string]$Name)
    $root = Get-VMDPath Templates
    $dirs = Get-ChildItem $root -Directory -ErrorAction SilentlyContinue
    if ($Name) { $dirs = $dirs | Where-Object Name -eq $Name }
    foreach ($d in $dirs) {
        $jf = Join-Path $d.FullName 'template.json'
        if (-not (Test-Path $jf)) { continue }
        try { $t = Get-Content $jf -Raw -Encoding UTF8 | ConvertFrom-Json } catch { continue }
        $t | Add-Member -NotePropertyName Folder -NotePropertyValue $d.FullName -Force
        $vhd = Join-Path $d.FullName 'template.vhdx'
        $t | Add-Member -NotePropertyName VhdPath -NotePropertyValue $vhd -Force
        $size = if (Test-Path $vhd) { [math]::Round((Get-Item $vhd).Length / 1GB, 1) } else { 0 }
        $t | Add-Member -NotePropertyName SizeGB -NotePropertyValue $size -Force
        if ($t.Status -eq 'Building' -and $t.ProcessId -and -not (Get-Process -Id $t.ProcessId -ErrorAction SilentlyContinue)) {
            $t.Status = 'Abgebrochen'
        }
        $t
    }
}

function Save-VMDTemplateInfo {
    param($Info, [string]$Folder)
    $copy = $Info | Select-Object * -ExcludeProperty Folder, VhdPath, SizeGB
    $copy | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $Folder 'template.json') -Encoding UTF8
}

function New-VMDTemplate {
    <#
      Baut ein Template vollautomatisch:
       1. install.wim aus der ISO auf eine neue VHDX anwenden (UEFI/GPT, bootfaehig)
       2. Build-VM starten: OOBE wird per unattend uebersprungen, Setup-Skript installiert Updates/Software/Skripte
       3. Sysprep /generalize /oobe /mode:vm -> VM faehrt herunter
       4. VHDX bereinigen, schreibgeschuetzt als Template ablegen, Build-VM entfernen
    #>
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$IsoPath,
        [Parameter(Mandatory)][int]$ImageIndex,
        [string]$EditionName,
        [string]$Language,
        [string[]]$WingetIds = @(),
        [bool]$InstallUpdates = $true,
        [string]$SwitchName
    )
    $ErrorActionPreference = 'Stop'
    $cfg = Get-VMDConfig
    if ($Name -notmatch '^[A-Za-z0-9._-]{1,40}$') { throw "Ungueltiger Template-Name '$Name' (erlaubt: A-Z 0-9 . _ -)." }
    $folder = Join-Path (Get-VMDPath Templates) $Name
    if (Test-Path (Join-Path $folder 'template.json')) { throw "Template '$Name' existiert bereits." }
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $vhd = Join-Path $folder 'template.vhdx'
    $buildVmName = "VMD-Build-$Name"

    $info = [pscustomobject]@{
        Name = $Name; Edition = $EditionName; ImageIndex = $ImageIndex; Language = $Language
        IsoPath = $IsoPath; Software = @($WingetIds); InstallUpdates = $InstallUpdates
        Status = 'Building'; Phase = 'Image anwenden'; ProcessId = $PID
        Created = (Get-Date).ToString('yyyy-MM-dd HH:mm'); BuildVM = $buildVmName
    }
    Save-VMDTemplateInfo $info $folder
    $setPhase = { param($p) $info.Phase = $p; Save-VMDTemplateInfo $info $folder; Write-VMDLog "== $p ==" }

    try {
        # ---------- 1. VHDX anlegen und Image anwenden
        & $setPhase 'Image auf VHDX anwenden'
        $iso = Mount-VMDIso -IsoPath $IsoPath
        try {
            $wim = Get-VMDWimPath $iso.Root
            Write-VMDLog "Image: $wim  Index $ImageIndex"
            New-VHD -Path $vhd -SizeBytes ([uint64]$cfg.Template.DiskSizeGB * 1GB) -Dynamic -BlockSizeBytes 1MB | Out-Null
            $disk = Mount-VHD -Path $vhd -Passthru | Get-Disk
            try {
                $sys = Get-VMDFreeDriveLetter
                $win = Get-VMDFreeDriveLetter -Exclude $sys
                $dp = @"
select disk $($disk.Number)
attributes disk clear readonly noerr
online disk noerr
convert gpt
create partition efi size=260
format quick fs=fat32 label="System"
assign letter=$sys
create partition msr size=16
create partition primary
format quick fs=ntfs label="Windows"
assign letter=$win
exit
"@
                $dpFile = Join-Path $env:TEMP "vmd-diskpart-$PID.txt"
                Set-Content -Path $dpFile -Value $dp -Encoding ASCII
                $out = & diskpart.exe /s $dpFile 2>&1
                Remove-Item $dpFile -Force -ErrorAction SilentlyContinue
                if ($LASTEXITCODE -ne 0 -or -not (Test-Path "$($win):\")) { throw "diskpart fehlgeschlagen:`n$($out -join "`n")" }
                Write-VMDLog "Partitionen erstellt (EFI=$($sys):, Windows=$($win):). Wende Image an - dauert einige Minuten..."

                Expand-WindowsImage -ImagePath $wim -Index $ImageIndex -ApplyPath "$($win):\" -ErrorAction Stop | Out-Null
                Write-VMDLog 'Image angewendet.' 'OK'

                Install-VMDBootloader -WindowsDrive $win -SystemDrive $sys

                # Offline-Registry: Store-Autoupdates aus (verhindert Sysprep-Fehler), keine Consumer-Apps, keine Auto-BitLocker
                $hS = 'HKLM\VMD_SOFTWARE'; $hY = 'HKLM\VMD_SYSTEM'
                & reg.exe load $hS "$($win):\Windows\System32\config\SOFTWARE" | Out-Null
                & reg.exe add "$hS\Policies\Microsoft\WindowsStore" /v AutoDownload /t REG_DWORD /d 2 /f | Out-Null
                & reg.exe add "$hS\Policies\Microsoft\Windows\CloudContent" /v DisableWindowsConsumerFeatures /t REG_DWORD /d 1 /f | Out-Null
                & reg.exe add "$hS\Microsoft\Windows\CurrentVersion\OOBE" /v BypassNRO /t REG_DWORD /d 1 /f | Out-Null
                [gc]::Collect(); & reg.exe unload $hS | Out-Null
                & reg.exe load $hY "$($win):\Windows\System32\config\SYSTEM" | Out-Null
                & reg.exe add "$hY\ControlSet001\Control\BitLocker" /v PreventDeviceEncryption /t REG_DWORD /d 1 /f | Out-Null
                [gc]::Collect(); & reg.exe unload $hY | Out-Null

                # Setup-Dateien in den Gast kopieren
                $setup = "$($win):\Setup"
                New-Item -ItemType Directory -Path $setup -Force | Out-Null
                Copy-Item (Join-Path $script:ModuleRoot 'Guest\TemplateSetup.ps1') $setup -Force
                $sw = Join-Path $script:ModuleRoot 'Software'
                foreach ($sub in 'Scripts', 'Files') {
                    $src = Join-Path $sw $sub
                    if (Test-Path $src) { Copy-Item $src (Join-Path $setup $sub) -Recurse -Force }
                }
                $settings = [pscustomobject]@{
                    WingetIds = @($WingetIds); InstallUpdates = $InstallUpdates; MaxUpdateRounds = [int]$cfg.Template.MaxUpdateRounds
                }
                Write-VMDTextFile -Path "$setup\setup.json" -Content ($settings | ConvertTo-Json -Depth 4)

                $bu = $cfg.Template.BuildUser; $bp = $cfg.Template.BuildPassword
                Write-VMDTextFile -Path "$($win):\Windows\Setup\Scripts\VMD-Specialize.ps1" -Bom -Content (New-VMDSpecializeScript -UserName $bu -Password $bp)
                $xml = New-VMDUnattendXml -ComputerName 'VMD-TEMPLATE' -UILanguage $Language -AdminPassword $bp `
                        -AutoLogonUser $bu -AutoLogonPassword $bp -AutoLogonCount 999 `
                        -FirstLogonCommands @('powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Setup\TemplateSetup.ps1 -Register')
                Write-VMDTextFile -Path "$($win):\Windows\Panther\unattend.xml" -Content $xml
            } finally {
                Dismount-VHD -Path $vhd -ErrorAction SilentlyContinue
            }
        } finally { Dismount-VMDIso $iso }

        # ---------- 2. Build-VM
        & $setPhase 'Build-VM: Setup, Updates, Software'
        if (Get-VM -Name $buildVmName -ErrorAction SilentlyContinue) { throw "VM $buildVmName existiert bereits." }
        $vmParams = @{ Name = $buildVmName; Generation = 2; MemoryStartupBytes = ([int64]$cfg.Template.MemoryGB * 1GB); VHDPath = $vhd; Path = (Join-Path $folder 'BuildVM') }
        if ($SwitchName) { $vmParams.SwitchName = $SwitchName }
        $vm = New-VM @vmParams
        Set-VMDCommonSettings -VM $vm -CPU $cfg.Template.CPU -MemoryGB $cfg.Template.MemoryGB -Dynamic $false
        Set-VM -VM $vm -Notes "$($script:BuildMarker)-Build;Template=$Name"
        Start-VM -VM $vm
        Write-VMDLog "Build-VM '$buildVmName' gestartet. Fortschritt erscheint hier, sobald der Gast angemeldet ist (Konsole: Doppelklick auf Template)."

        $cred = New-Object PSCredential ("VMD-TEMPLATE\$($cfg.Template.BuildUser)", (ConvertTo-SecureString $cfg.Template.BuildPassword -AsPlainText -Force))
        $deadline = (Get-Date).AddHours([double]$cfg.Template.TimeoutHours)
        $logPos = 0; $lastPoll = [datetime]::MinValue; $timedOut = $false
        while ($true) {
            $state = (Get-VM -Name $buildVmName).State
            if ($state -eq 'Off') { break }
            if ((Get-Date) -gt $deadline) { $timedOut = $true; Write-VMDLog 'Zeitlimit erreicht - schalte Build-VM aus.' 'ERROR'; Stop-VM -Name $buildVmName -TurnOff -Force; break }
            if (((Get-Date) - $lastPoll).TotalSeconds -ge 20) {
                $lastPoll = Get-Date
                try {
                    $lines = @(Invoke-Command -VMName $buildVmName -Credential $cred -ErrorAction Stop -ScriptBlock {
                        param($skip) if (Test-Path C:\Setup\setup.log) { @(Get-Content C:\Setup\setup.log -Encoding UTF8) | Select-Object -Skip $skip }
                    } -ArgumentList $logPos)
                    foreach ($l in $lines) { if ($l) { Write-VMDLog "[Gast] $l" } }
                    $logPos += $lines.Count
                } catch {}
            }
            Start-Sleep -Seconds 5
        }

        # ---------- 3. Ergebnis pruefen und Template finalisieren
        & $setPhase 'Finalisieren'
        $ok = Invoke-VMDWithMountedVhd -VhdPath $vhd -Action {
            param($root)
            if (Test-Path "$root\Setup\setup.log") { Copy-Item "$root\Setup\setup.log" (Join-Path $folder 'guest-setup.log') -Force }
            foreach ($f in 'setupact.log', 'setuperr.log') {
                $p = "$root\Windows\System32\Sysprep\Panther\$f"
                if (Test-Path $p) { Copy-Item $p (Join-Path $folder "sysprep-$f") -Force }
            }
            $succeeded = Test-Path "$root\Windows\System32\Sysprep\Sysprep_succeeded.tag"
            if ($succeeded) {
                Remove-Item "$root\Setup" -Recurse -Force -ErrorAction SilentlyContinue
                Remove-Item "$root\Windows\Panther\unattend.xml" -Force -ErrorAction SilentlyContinue
                Remove-Item "$root\Windows\Setup\Scripts\VMD-*" -Recurse -Force -ErrorAction SilentlyContinue
            }
            $succeeded
        }
        $ok = [bool]($ok | Select-Object -Last 1)
        if ($timedOut -or -not $ok) {
            throw "Sysprep wurde nicht erfolgreich abgeschlossen. Logs: $folder (guest-setup.log, sysprep-setuperr.log). Die Build-VM bleibt zur Analyse bestehen."
        }

        Remove-VM -Name $buildVmName -Force
        Remove-Item (Join-Path $folder 'BuildVM') -Recurse -Force -ErrorAction SilentlyContinue
        Write-VMDLog 'Komprimiere VHDX...'
        try { Mount-VHD -Path $vhd -ReadOnly -NoDriveLetter; Optimize-VHD -Path $vhd -Mode Full } catch { Write-VMDLog "Optimize-VHD: $($_.Exception.Message)" 'WARN' } finally { Dismount-VHD -Path $vhd -ErrorAction SilentlyContinue }
        (Get-Item $vhd).IsReadOnly = $true

        $info.Status = 'Ready'; $info.Phase = ''; $info.ProcessId = $null
        $info | Add-Member -NotePropertyName Finished -NotePropertyValue (Get-Date).ToString('yyyy-MM-dd HH:mm') -Force
        Save-VMDTemplateInfo $info $folder
        Write-VMDLog "Template '$Name' ist bereit ($([math]::Round((Get-Item $vhd).Length/1GB,1)) GB)." 'OK'
    } catch {
        $info.Status = 'Failed'; $info.ProcessId = $null
        $info | Add-Member -NotePropertyName Error -NotePropertyValue $_.Exception.Message -Force
        Save-VMDTemplateInfo $info $folder
        Write-VMDLog "Template-Build fehlgeschlagen: $($_.Exception.Message)" 'ERROR'
        throw
    }
}

function Remove-VMDTemplate {
    param([Parameter(Mandatory)][string]$Name)
    $t = Get-VMDTemplate -Name $Name
    if (-not $t) { throw "Template '$Name' nicht gefunden." }
    $users = @(Get-VMDTemplateUsage -VhdPath $t.VhdPath)
    if ($users.Count) { throw "Template wird noch von Linked-Clone-VMs verwendet: $($users -join ', ')" }
    if ($t.BuildVM -and (Get-VM -Name $t.BuildVM -ErrorAction SilentlyContinue)) {
        Stop-VM -Name $t.BuildVM -TurnOff -Force -ErrorAction SilentlyContinue
        Remove-VM -Name $t.BuildVM -Force
    }
    if (Test-Path $t.VhdPath) { (Get-Item $t.VhdPath).IsReadOnly = $false }
    Remove-Item $t.Folder -Recurse -Force
    Write-VMDLog "Template '$Name' geloescht." 'OK'
}

function Get-VMDTemplateUsage {
    param([string]$VhdPath)
    foreach ($vm in Get-VM) {
        foreach ($hd in (Get-VMHardDiskDrive -VM $vm)) {
            $p = $hd.Path
            for ($i = 0; $p -and $i -lt 20; $i++) {
                if ($p -eq $VhdPath) { $vm.Name; break }
                try { $p = (Get-VHD -Path $p -ErrorAction Stop).ParentPath } catch { $p = $null }
            }
        }
    }
}

# ---------------------------------------------------------------- VMs

function Set-VMDCommonSettings {
    param($VM, [int]$CPU, [int]$MemoryGB, [bool]$Dynamic)
    Set-VMProcessor -VM $VM -Count $CPU
    if ($Dynamic) {
        Set-VMMemory -VM $VM -DynamicMemoryEnabled $true -StartupBytes ([int64]$MemoryGB * 1GB) -MinimumBytes 2GB -MaximumBytes ([int64]$MemoryGB * 1GB)
    } else {
        Set-VMMemory -VM $VM -DynamicMemoryEnabled $false -StartupBytes ([int64]$MemoryGB * 1GB)
    }
    Set-VMFirmware -VM $VM -EnableSecureBoot On -SecureBootTemplate MicrosoftWindows -FirstBootDevice (Get-VMHardDiskDrive -VM $VM | Select-Object -First 1)
    Set-VMKeyProtector -VM $VM -NewLocalKeyProtector
    Enable-VMTPM -VM $VM
    Set-VM -VM $VM -AutomaticCheckpointsEnabled $false -CheckpointType Standard -AutomaticStopAction ShutDown
    # Gastdienstschnittstelle (Copy-VMFile) - per ID, da Namen lokalisiert sind
    Get-VMIntegrationService -VM $VM | Where-Object { $_.Id -like '*6C09BB55-D683-4DA0-8931-C9BF705F6480' } | Enable-VMIntegrationService
}

function New-VMDVirtualMachine {
    param(
        [Parameter(Mandatory)][string]$TemplateName,
        [Parameter(Mandatory)][string]$VMName,
        [int]$CPU = 4,
        [int]$MemoryGB = 8,
        [bool]$DynamicMemory = $true,
        [string]$SwitchName,
        [Parameter(Mandatory)][string]$UserName,
        [Parameter(Mandatory)][string]$Password,
        [bool]$AutoLogon = $true,
        [bool]$LinkedClone = $true,
        [bool]$Start = $true,
        [bool]$Connect = $false,
        [bool]$CheckpointWhenReady = $false
    )
    $ErrorActionPreference = 'Stop'
    $cfg = Get-VMDConfig
    $t = Get-VMDTemplate -Name $TemplateName
    if (-not $t -or $t.Status -ne 'Ready') { throw "Template '$TemplateName' ist nicht bereit." }
    if ($VMName -notmatch '^[A-Za-z0-9-]{1,60}$') { throw "Ungueltiger VM-Name '$VMName' (erlaubt: A-Z 0-9 -)." }
    if ($UserName -eq $cfg.Template.BuildUser) { throw "Der Benutzername '$UserName' ist fuer den Template-Build reserviert." }
    if (Get-VM -Name $VMName -ErrorAction SilentlyContinue) { throw "VM '$VMName' existiert bereits." }
    $vmRoot = Get-VMDPath VMs
    $vmDir = Join-Path $vmRoot $VMName
    if (Test-Path $vmDir) { throw "Ordner existiert bereits: $vmDir" }
    $sw = [Diagnostics.Stopwatch]::StartNew()
    Write-VMDLog "[$VMName] Erstelle Disk ($(if ($LinkedClone) {'Linked Clone'} else {'Vollkopie'})) aus '$TemplateName'..."
    $diskDir = Join-Path $vmDir 'Virtual Hard Disks'
    New-Item -ItemType Directory -Path $diskDir -Force | Out-Null
    $disk = Join-Path $diskDir "$VMName.vhdx"
    try {
        if ($LinkedClone) {
            New-VHD -Path $disk -ParentPath $t.VhdPath -Differencing | Out-Null
        } else {
            Copy-Item $t.VhdPath $disk
            (Get-Item $disk).IsReadOnly = $false
        }

        $cn = ConvertTo-VMDComputerName $VMName
        Write-VMDLog "[$VMName] Injiziere Unattend (Computername $cn, Benutzer $UserName)..."
        $alUser = if ($AutoLogon) { $UserName } else { $null }
        $xml  = New-VMDUnattendXml -ComputerName $cn -UILanguage $t.Language -AdminPassword $Password -AutoLogonUser $alUser -AutoLogonPassword $Password `
                    -FirstLogonCommands @('powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Windows\Setup\Scripts\VMD-FirstLogon.ps1')
        $spec = New-VMDSpecializeScript -UserName $UserName -Password $Password -RemoveUsers @($cfg.Template.BuildUser)
        $fl   = New-VMDFirstLogonScript
        $post = Join-Path $script:ModuleRoot 'Software\PostDeploy'
        Invoke-VMDWithMountedVhd -VhdPath $disk -Action {
            param($root)
            Write-VMDTextFile -Path "$root\Windows\Panther\unattend.xml" -Content $xml
            Write-VMDTextFile -Path "$root\Windows\Setup\Scripts\VMD-Specialize.ps1" -Content $spec -Bom
            Write-VMDTextFile -Path "$root\Windows\Setup\Scripts\VMD-FirstLogon.ps1" -Content $fl -Bom
            if ((Test-Path $post) -and (Get-ChildItem $post -File | Where-Object { $_.Extension -in '.ps1', '.cmd', '.bat' })) {
                Copy-Item $post "$root\Windows\Setup\Scripts\VMD-PostDeploy" -Recurse -Force
            }
        }

        $vmParams = @{ Name = $VMName; Generation = 2; MemoryStartupBytes = ([int64]$MemoryGB * 1GB); VHDPath = $disk; Path = $vmRoot }
        if ($SwitchName) { $vmParams.SwitchName = $SwitchName }
        $vm = New-VM @vmParams
        Set-VMDCommonSettings -VM $vm -CPU $CPU -MemoryGB $MemoryGB -Dynamic $DynamicMemory
        Set-VM -VM $vm -Notes ("{0};Template={1};User={2};Created={3:yyyy-MM-dd HH:mm};Clone={4}" -f $script:BuildMarker, $TemplateName, $UserName, (Get-Date), $(if ($LinkedClone) {'Linked'} else {'Full'}))
    } catch {
        Write-VMDLog "[$VMName] Fehler: $($_.Exception.Message) - raeume auf." 'ERROR'
        if (Get-VM -Name $VMName -ErrorAction SilentlyContinue) { Remove-VM -Name $VMName -Force -ErrorAction SilentlyContinue }
        Remove-Item $vmDir -Recurse -Force -ErrorAction SilentlyContinue
        throw
    }
    Write-VMDLog "[$VMName] VM erstellt in $([math]::Round($sw.Elapsed.TotalSeconds)) s." 'OK'

    if ($Start) {
        Start-VM -Name $VMName
        Write-VMDLog "[$VMName] gestartet - Windows richtet sich ein (ca. 1-3 Minuten)."
        if ($Connect) { Start-Process vmconnect.exe -ArgumentList 'localhost', "`"$VMName`"" }
        if ($CheckpointWhenReady) {
            if (-not $AutoLogon) {
                Write-VMDLog "[$VMName] Checkpoint 'Frisch' wird erst erstellt, wenn Auto-Login aktiv ist - uebersprungen." 'WARN'
            } elseif (Wait-VMDReady -VMName $VMName -ComputerName $cn -UserName $UserName -Password $Password -TimeoutMinutes $cfg.Deploy.ReadyTimeoutMinutes) {
                Checkpoint-VM -Name $VMName -SnapshotName 'Frisch eingerichtet'
                Write-VMDLog "[$VMName] Bereit nach $([math]::Round($sw.Elapsed.TotalMinutes,1)) min - Checkpoint 'Frisch eingerichtet' erstellt." 'OK'
            } else {
                Write-VMDLog "[$VMName] Bereitschaft nicht innert $($cfg.Deploy.ReadyTimeoutMinutes) min erkannt - kein Checkpoint." 'WARN'
            }
        }
    }
}

function Wait-VMDReady {
    param([string]$VMName, [string]$ComputerName, [string]$UserName, [string]$Password, [int]$TimeoutMinutes = 20)
    $sec = ConvertTo-SecureString $Password -AsPlainText -Force
    $creds = @("$ComputerName\$UserName", ".\$UserName", $UserName) | ForEach-Object { New-Object PSCredential ($_, $sec) }
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    Start-Sleep -Seconds 30
    while ((Get-Date) -lt $deadline) {
        if ((Get-VM -Name $VMName).State -ne 'Running') { return $false }
        foreach ($c in $creds) {
            try {
                $r = Invoke-Command -VMName $VMName -Credential $c -ErrorAction Stop -ScriptBlock { Test-Path 'C:\ProgramData\VMDeploy\ready.txt' }
                if ($r) { Start-Sleep -Seconds 15; return $true }
                break
            } catch {}
        }
        Start-Sleep -Seconds 10
    }
    $false
}

function Get-VMDVirtualMachine {
    param([switch]$All)
    $vms = Get-VM
    foreach ($vm in $vms) {
        $managed = $vm.Notes -like "$($script:BuildMarker);*"
        if (-not $All -and -not $managed) { continue }
        $n = @{}
        foreach ($kv in ($vm.Notes -split ';')) { $p = $kv -split '=', 2; if ($p.Count -eq 2) { $n[$p[0]] = $p[1] } }
        $ip = ''
        try { $ip = (Get-VMNetworkAdapter -VM $vm | Select-Object -ExpandProperty IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' } | Select-Object -First 1) } catch {}
        $stateDe = switch ("$($vm.State)") { 'Running' {'LÃ¤uft'} 'Off' {'Aus'} 'Saved' {'Gespeichert'} 'Paused' {'Angehalten'} 'Starting' {'Startet'} 'Stopping' {'FÃ¤hrt herunter'} default { "$($vm.State)" } }
        [pscustomobject]@{
            Name        = $vm.Name
            Status      = $stateDe
            State       = "$($vm.State)"
            CPU         = $vm.ProcessorCount
            RAM         = if ($vm.MemoryAssigned) { '{0:N1} GB' -f ($vm.MemoryAssigned / 1GB) } else { '{0:N0} GB' -f ($vm.MemoryStartup / 1GB) }
            IP          = $ip
            Uptime      = if ($vm.Uptime.TotalSeconds -gt 0) { '{0:hh\:mm}' -f $vm.Uptime } else { '' }
            Template    = $n['Template']
            Benutzer    = $n['User']
            Checkpoints = @(Get-VMSnapshot -VM $vm -ErrorAction SilentlyContinue).Count
            Erstellt    = $n['Created']
            Managed     = $managed
        }
    }
}

function Remove-VMDVirtualMachine {
    param([Parameter(Mandatory)][string]$Name)
    $vm = Get-VM -Name $Name -ErrorAction Stop
    if ($vm.Notes -notlike "$($script:BuildMarker);*") { throw "VM '$Name' wurde nicht mit VMDeploy erstellt - wird nicht geloescht." }
    if ($vm.State -ne 'Off') { Stop-VM -VM $vm -TurnOff -Force }
    $vmRoot = Get-VMDPath VMs
    $paths = @(Get-VMHardDiskDrive -VM $vm | ForEach-Object Path)
    Remove-VM -VM $vm -Force
    $dir = Join-Path $vmRoot $Name
    Start-Sleep -Seconds 1
    if (Test-Path $dir) { Remove-Item $dir -Recurse -Force }
    foreach ($p in $paths) { if ($p -like "$vmRoot\*" -and (Test-Path $p)) { Remove-Item $p -Force -ErrorAction SilentlyContinue } }
    Write-VMDLog "VM '$Name' geloescht." 'OK'
}

Export-ModuleMember -Function *-VMD*
