# VMDeploy

**Windows-Test-VMs auf Hyper-V in Minuten bereitstellen: fertig eingerichtet, mit deiner Software, per Klick.**

*Deploy ready-to-use Windows test VMs on Hyper-V in minutes, with a small GUI. Built from your own ISO, no Windows setup wizard. (UI in German.)*

- Template einmal aus einer Windows-ISO bauen, vollautomatisch: Updates, Software über winget, eigene Skripte, Sysprep
- Danach neue VMs in **1–3 Minuten bis zum Desktop**: Linked Clone, Secure Boot und vTPM (Windows-11-tauglich), lokaler Admin, Auto-Login
- Checkpoint *Frisch eingerichtet* direkt nach dem Bereitstellen, ein Klick setzt die VM zurück
- Mehrere VMs auf einmal, VM-Liste mit IP, Verbinden, Start/Stopp, Checkpoints, Löschen

## Voraussetzungen
- Windows 10/11 Pro/Enterprise oder Windows Server mit **Hyper-V** (inkl. Hyper-V-PowerShell-Modul)
- Administratorrechte
- Eine Windows-ISO (x64), z.B. von [microsoft.com/software-download](https://www.microsoft.com/software-download/windows11)
- Für Updates/winget im Template: Internet über einen virtuellen Switch (z.B. *Default Switch*)

## Installation & Start
1. Unter [Releases](../../releases) die neueste `VMDeploy-x.y.z.zip` herunterladen und entpacken (z.B. nach `C:\Tools\VMDeploy`).
2. **`VMDeploy.exe`** starten und die Admin-Abfrage bestätigen.

Die alte PowerShell/WPF-Oberfläche gibt es weiterhin: `Start-VMDeploy.cmd` starten.

> Hinweis: Die EXE ist nicht signiert. Windows SmartScreen kann beim ersten Start warnen (*Weitere Informationen → Trotzdem ausführen*).
> Die EXE ist eine native Rust-App ([GPUI](https://www.gpui.rs/)). Den Quellcode findest du in [`app/`](app/), die Hyper-V-Logik bleibt in PowerShell (`VMDeploy.psm1`).

## Bedienung
### 1. Template bauen (einmalig, ca. 30–90 Minuten)
Seite **Templates** → ISO wählen (über **ISO-Ordner** einen Ordner auswählen, er wird als Standard gemerkt) → Edition (z.B. *Windows 11 Pro*) → Software prüfen → **Template erstellen**.

Was passiert:
1. `install.wim`/`install.esd` wird direkt auf eine neue VHDX geschrieben (GPT/UEFI, bootfähig).
2. Eine Build-VM startet und überspringt die Einrichtung (OOBE). Danach installiert sie Windows Updates (optional), die winget-Pakete und die Skripte aus `Software\Scripts`.
3. Sysprep (`/generalize /oobe /mode:vm`) läuft, die VM fährt herunter.
4. Die VHDX wird bereinigt und schreibgeschützt als Template abgelegt, die Build-VM entfernt.

Der Build läuft als eigener Prozess und überlebt das Schliessen des GUIs. Den Fortschritt im Gast zeigen die Phasen auf der Template-Karte und das Aktivitäts-Log, mit **Konsole** siehst du die Build-VM.

### 2. VMs bereitstellen (1–3 Minuten)
Seite **Virtuelle Maschinen** → rechts Template, Name, Anzahl, CPU, RAM, Netzwerk, Benutzer und Passwort → **VM bereitstellen**.

## Anpassen
| Datei/Ordner | Zweck |
|---|---|
| `config.json` | Standardwerte: Datenordner, ISO-Ordner, CPU/RAM, Benutzer/Passwort, Sprache, Tastatur, Zeitzone |
| `config.local.json` | **Deine** Werte, überschreiben `config.json` (nicht im Repo, siehe unten) |
| `Software\winget.txt` | Softwareliste fürs Template (auch im GUI bearbeitbar). IDs mit `winget search <Name>` oder auf [winstall.app](https://winstall.app) finden |
| `Software\Scripts\*.ps1` | Läuft im Template nach winget (Einstellungen, eigene Installer). Braucht ein Skript einen Neustart: `New-Item C:\Setup\reboot.flag` |
| `Software\Files\` | Eigene Installer usw. Landen im Gast unter `C:\Setup\Files` |
| `Software\PostDeploy\*.ps1` | Läuft in **jeder neuen VM** bei der ersten Anmeldung |

Beispiel `config.local.json`:
```json
{
  "IsoFolder": "\\\\nas\\ISOs\\Windows",
  "DataRoot": "D:\\Hyper-V\\VMDeploy",
  "Deploy": { "UserName": "admin", "Password": "MeinTestPasswort1!", "MemoryGB": 4 },
  "Locale": { "InputLocale": "0407:00000407", "SystemLocale": "de-DE", "UserLocale": "de-DE" }
}
```
Die Standard-Locale ist **de-CH** (Tastatur Schweizerdeutsch, Zeitzone Mitteleuropa). Für Deutschland siehe das Beispiel oben, für US-Englisch `0409:00000409` / `en-US`.

## Sicherheit
VMDeploy ist für **Test-VMs** gedacht. Die Passwörter stehen im Klartext in der Konfiguration und während der Einrichtung in der Unattend-Datei (wird danach gelöscht). Bei aktiviertem Auto-Login steht das Passwort in der Registry der VM. Ändere die Standardpasswörter in `config.local.json`, wenn die VMs in einem erreichbaren Netz hängen.

## Logs & Fehlersuche
- Aktivitäts-Log unten in der App, zusätzlich `<DataRoot>\Logs\`
- Template: `<DataRoot>\Templates\<Name>\build.log`, `guest-setup.log`, `sysprep-setuperr.log`
  Schlägt ein Build fehl, bleibt die Build-VM zur Analyse bestehen. **Löschen** im GUI räumt alles auf.
- In der VM: `C:\ProgramData\VMDeploy\*.log`
- ISOs auf Netzlaufwerken: Admin-Prozesse sehen keine Laufwerksbuchstaben wie `I:`, verwende den UNC-Pfad (`\\server\share`). Lässt sich die ISO nicht übers Netz mounten, wird sie automatisch nach `<DataRoot>\IsoCache` kopiert.

## Aufbau
| Datei | Inhalt |
|---|---|
| `app\` | Rust/GPUI-App (`VMDeploy.exe`) |
| `Backend.ps1` | Brücke zwischen App und Modul (JSON über stdin/stdout) |
| `VMDeploy.ps1` | Alte WPF-GUI (Fallback) |
| `VMDeploy.psm1` | Logik: ISO lesen, Template bauen, Unattend erzeugen, VMs erstellen/löschen |
| `Invoke-VMDTemplateBuild.ps1` | Startet einen Template-Build als eigenen Prozess |
| `Guest\TemplateSetup.ps1` | Läuft im Gast während des Builds (Updates, winget, Skripte, Sysprep) |
| `build\Build.ps1` | Baut `VMDeploy.exe` und das Release-ZIP |

Die Funktionen lassen sich auch ohne GUI nutzen:
```powershell
Import-Module .\VMDeploy.psm1
New-VMDVirtualMachine -TemplateName Win11-Pro -VMName Test-42 -UserName Tester -Password 'Test123!' -SwitchName 'Default Switch'
```

## Selbst bauen
Voraussetzungen: [Rust](https://rustup.rs) (MSVC-Toolchain) und die Visual Studio Build Tools mit C++.
```powershell
.\build\Build.ps1            # VMDeploy.exe im Repo-Stamm
.\build\Build.ps1 -Release   # zusätzlich dist\VMDeploy-<Version>.zip
```
Zum Entwickeln ohne Admin-Rechte: `$env:VMDEPLOY_NO_ELEVATE = '1'` (Hyper-V-Abfragen schlagen dann fehl, die Oberfläche läuft). `VMDEPLOY_ROOT` zeigt auf den Skriptordner, falls die EXE woanders liegt.

## Lizenz
MIT
