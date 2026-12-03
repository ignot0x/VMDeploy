# Laeuft IM GAST waehrend des Template-Builds (als Build-Benutzer, erhoeht, per geplanter Aufgabe bei Anmeldung).
# Phasen: Prep -> Updates -> Software (winget) -> Scripts -> Sysprep. Zustand ueberlebt Neustarts (state.json).
param([switch]$Register)

$ErrorActionPreference = 'Continue'
$ProgressPreference    = 'SilentlyContinue'
$Root      = 'C:\Setup'
$LogFile   = "$Root\setup.log"
$StateFile = "$Root\state.json"
$TaskName  = 'VMD-TemplateSetup'
$Settings  = Get-Content "$Root\setup.json" -Raw | ConvertFrom-Json

function Log {
    param([string]$Message, [string]$Level = 'INFO')
    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'HH:mm:ss'), $Level, $Message
    Add-Content -Path $LogFile -Value $line -Encoding UTF8
    Write-Host $line
}

if ($Register) {
    Log 'Erste Anmeldung - registriere Setup-Aufgabe.'
    $action    = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$Root\TemplateSetup.ps1`""
    $trigger   = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
    $trigger.Delay = 'PT15S'
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
    $set       = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -ExecutionTimeLimit ([TimeSpan]::Zero) -MultipleInstances IgnoreNew
    Register-ScheduledTask -TaskName $TaskName -Action $action -Trigger $trigger -Principal $principal -Settings $set -Force | Out-Null
    Start-ScheduledTask -TaskName $TaskName
    return
}

if (Test-Path $StateFile) { $state = Get-Content $StateFile -Raw | ConvertFrom-Json }
else { $state = [pscustomobject]@{ Phase = 'Prep'; UpdateRound = 0; UpdatesInstalled = $false; ScriptsDone = @() } }
function Save-State { $state | ConvertTo-Json -Depth 4 | Set-Content $StateFile -Encoding UTF8 }
function Set-Phase { param($p) $state.Phase = $p; Save-State; Log "===== Phase: $p =====" }
function Restart-Now { Save-State; Log 'Neustart...'; Start-Sleep 3; Restart-Computer -Force; exit }

$host.UI.RawUI.WindowTitle = 'VMDeploy Template-Setup - bitte nicht schliessen'
Log "TemplateSetup laeuft (Phase $($state.Phase))."

# ------------------------------------------------------------ Helfer
function Wait-Network {
    for ($i = 0; $i -lt 60; $i++) {
        try {
            $r = Invoke-WebRequest 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 10
            if ($r.Content -like 'Microsoft Connect Test*') { return $true }
        } catch {}
        Start-Sleep 5
    }
    $false
}

function Invoke-UpdateRound {
    $session  = New-Object -ComObject Microsoft.Update.Session
    $searcher = $session.CreateUpdateSearcher()
    Log 'Suche Updates...'
    $res = $searcher.Search("IsInstalled=0 and IsHidden=0 and Type='Software'")
    if ($res.Updates.Count -eq 0) { return 'None' }
    $coll = New-Object -ComObject Microsoft.Update.UpdateColl
    foreach ($u in $res.Updates) {
        if ($u.InstallationBehavior.CanRequestUserInput) { continue }
        if (-not $u.EulaAccepted) { $u.AcceptEula() }
        Log "  + $($u.Title)"
        [void]$coll.Add($u)
    }
    if ($coll.Count -eq 0) { return 'None' }
    Log "Lade $($coll.Count) Update(s) herunter..."
    $dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll; [void]$dl.Download()
    Log 'Installiere...'
    $inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
    $r = $inst.Install()
    Log "Ergebnis: ResultCode=$($r.ResultCode) Neustart noetig=$($r.RebootRequired)"
    $state.UpdatesInstalled = $true
    if ($r.RebootRequired) { 'Reboot' } else { 'Installed' }
}

function Get-Winget {
    for ($i = 0; $i -lt 30; $i++) {
        $p = Get-Command winget.exe -ErrorAction SilentlyContinue
        if ($p) { return $p.Source }
        if ($i -eq 0 -or $i -eq 12) {
            Log 'Registriere App Installer (winget)...'
            try { Add-AppxPackage -RegisterByFamilyName -MainPackage Microsoft.DesktopAppInstaller_8wekyb3d8bbwe -ErrorAction Stop } catch { Log "  $($_.Exception.Message)" 'WARN' }
        }
        if ($i -eq 20) {
            Log 'winget fehlt weiterhin - lade App Installer von aka.ms/getwinget...'
            try {
                $f = "$env:TEMP\AppInstaller.msixbundle"
                Invoke-WebRequest 'https://aka.ms/getwinget' -OutFile $f -UseBasicParsing
                Add-AppxPackage -Path $f -ErrorAction Stop
            } catch { Log "  $($_.Exception.Message)" 'WARN' }
        }
        Start-Sleep 10
    }
    $null
}

function Invoke-Winget {
    param([string]$Winget, [string[]]$Arguments)
    $out = & $Winget @Arguments 2>&1 | ForEach-Object { "$_" } | Where-Object { $_ -match '\w{3,}' -and $_ -notmatch '^\s*[-\\|/]\s*$' }
    [pscustomobject]@{ Code = $LASTEXITCODE; Output = @($out) }
}

# ------------------------------------------------------------ Phasen
while ($true) {
    switch ($state.Phase) {

        'Prep' {
            & powercfg.exe /change standby-timeout-ac 0
            & powercfg.exe /change monitor-timeout-ac 0
            & powercfg.exe /hibernate off
            Log 'Warte auf Internetverbindung...'
            if (Wait-Network) { Log 'Internet OK.' 'OK' } else { Log 'Keine Internetverbindung - Updates/winget werden vermutlich fehlschlagen.' 'WARN' }
            Set-Phase 'Updates'
        }

        'Updates' {
            if (-not $Settings.InstallUpdates) { Log 'Windows Updates deaktiviert.'; Set-Phase 'Software'; break }
            if ($state.UpdateRound -ge $Settings.MaxUpdateRounds) { Log 'Maximale Update-Runden erreicht.' 'WARN'; Set-Phase 'Software'; break }
            try {
                $r = Invoke-UpdateRound
                if ($r -eq 'None') { Log 'Keine weiteren Updates.' 'OK'; Set-Phase 'Software' }
                elseif ($r -eq 'Reboot') { $state.UpdateRound++; Restart-Now }
                else { $state.UpdateRound++; Save-State }
            } catch {
                Log "Windows Update Fehler: $($_.Exception.Message)" 'WARN'
                $state.UpdateRound++; Save-State
                if ($state.UpdateRound -ge $Settings.MaxUpdateRounds) { Set-Phase 'Software' } else { Start-Sleep 30 }
            }
        }

        'Software' {
            $ids = @($Settings.WingetIds | Where-Object { $_ })
            if ($ids.Count) {
                $wg = Get-Winget
                if (-not $wg) { Log 'winget nicht verfuegbar - Software wird uebersprungen.' 'ERROR' }
                else {
                    Log "winget: $wg"
                    Invoke-Winget $wg @('source', 'update', '--disable-interactivity') | Out-Null
                    $failed = @()
                    foreach ($id in $ids) {
                        Log "Installiere $id ..."
                        $base = @('install', '--id', $id, '--exact', '--source', 'winget', '--silent', '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity')
                        $r = Invoke-Winget $wg ($base + @('--scope', 'machine'))
                        if ($r.Code -ne 0) {
                            Log "  machine-scope fehlgeschlagen (Code $($r.Code)) - erneuter Versuch ohne Scope" 'WARN'
                            $r = Invoke-Winget $wg $base
                        }
                        $r.Output | Select-Object -Last 3 | ForEach-Object { Log "    $_" }
                        if ($r.Code -eq 0 -or $r.Code -eq -1978335189 -or $r.Code -eq -1978335135) { Log "  $id OK" 'OK' }
                        else { Log "  $id FEHLER (Code $($r.Code))" 'ERROR'; $failed += $id }
                    }
                    if ($failed.Count) { Log "Fehlgeschlagen: $($failed -join ', ')" 'WARN' }
                }
            } else { Log 'Keine winget-Pakete angegeben.' }
            Set-Phase 'Scripts'
        }

        'Scripts' {
            $dir = "$Root\Scripts"
            if (Test-Path $dir) {
                foreach ($s in (Get-ChildItem $dir -File | Where-Object { $_.Extension -in '.ps1', '.cmd', '.bat' } | Sort-Object Name)) {
                    if ($state.ScriptsDone -contains $s.Name) { continue }
                    $state.ScriptsDone = @($state.ScriptsDone) + $s.Name; Save-State
                    Log "Skript: $($s.Name)"
                    try {
                        if ($s.Extension -eq '.ps1') { $o = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $s.FullName 2>&1 }
                        else { $o = & cmd.exe /c "`"$($s.FullName)`"" 2>&1 }
                        $o | ForEach-Object { Log "    $_" }
                        Log "  ExitCode $LASTEXITCODE"
                    } catch { Log "  $($_.Exception.Message)" 'ERROR' }
                    if (Test-Path "$Root\reboot.flag") { Remove-Item "$Root\reboot.flag" -Force; Restart-Now }
                }
            }
            Set-Phase 'Sysprep'
        }

        'Sysprep' {
            Log 'Bereinige fuer Sysprep...'
            Unregister-ScheduledTask -TaskName $TaskName -Confirm:$false -ErrorAction SilentlyContinue
            $wl = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
            Set-ItemProperty $wl -Name AutoAdminLogon -Value '0'
            Remove-ItemProperty $wl -Name DefaultPassword, AutoLogonCount -ErrorAction SilentlyContinue
            Remove-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\WindowsStore' -Name AutoDownload -ErrorAction SilentlyContinue
            try {
                $bl = Get-BitLockerVolume -MountPoint C: -ErrorAction Stop
                if ($bl.VolumeStatus -ne 'FullyDecrypted') {
                    Log 'BitLocker aktiv - entschluessele...' 'WARN'
                    Disable-BitLocker -MountPoint C: | Out-Null
                    while ((Get-BitLockerVolume -MountPoint C:).VolumeStatus -ne 'FullyDecrypted') { Start-Sleep 10 }
                }
            } catch {}
            if ($state.UpdatesInstalled) {
                Log 'Komponentenbereinigung (DISM StartComponentCleanup)...'
                & dism.exe /Online /Cleanup-Image /StartComponentCleanup /Quiet | Out-Null
            }
            Remove-Item "$Root\Files" -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item "$env:TEMP\*" -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item 'C:\Windows\Temp\*' -Recurse -Force -ErrorAction SilentlyContinue
            Remove-Item 'C:\Windows\SoftwareDistribution\Download\*' -Recurse -Force -ErrorAction SilentlyContinue

            $sp   = "$env:windir\System32\Sysprep"
            $act  = "$sp\Panther\setupact.log"
            $err  = "$sp\Panther\setuperr.log"
            for ($try = 1; $try -le 4; $try++) {
                Log "Sysprep (Versuch $try)..."
                Remove-Item $act, $err -Force -ErrorAction SilentlyContinue
                Start-Process "$sp\sysprep.exe" -ArgumentList '/generalize', '/oobe', '/shutdown', '/quiet', '/mode:vm' -Wait
                Start-Sleep 5
                if (Test-Path "$sp\Sysprep_succeeded.tag") {
                    Log 'Sysprep erfolgreich - VM faehrt herunter.' 'OK'
                    Start-Sleep 600
                    exit
                }
                $pkgs = @(Select-String -Path $act, $err -Pattern 'Package (\S+) was installed for a user, but not provisioned for all users' -ErrorAction SilentlyContinue |
                          ForEach-Object { $_.Matches[0].Groups[1].Value } | Sort-Object -Unique)
                if (-not $pkgs.Count) {
                    Log 'Sysprep fehlgeschlagen (keine bekannte Ursache):' 'ERROR'
                    Get-Content $err -Tail 25 -ErrorAction SilentlyContinue | ForEach-Object { Log "  $_" 'ERROR' }
                    break
                }
                foreach ($pkg in $pkgs) {
                    Log "Entferne Sysprep-blockierendes Appx-Paket: $pkg" 'WARN'
                    try { Remove-AppxPackage -Package $pkg -AllUsers -ErrorAction Stop } catch { Log "  $($_.Exception.Message)" 'WARN' }
                }
            }
            Log 'Template-Setup FEHLGESCHLAGEN - VM wird heruntergefahren (Logs werden vom Host eingesammelt).' 'ERROR'
            Start-Sleep 5
            Stop-Computer -Force
            exit
        }

        default { Log "Unbekannte Phase $($state.Phase)" 'ERROR'; Set-Phase 'Sysprep' }
    }
}
