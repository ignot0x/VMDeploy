# Beispiel-Skript: laeuft IM TEMPLATE nach den winget-Installationen (alphabetische Reihenfolge).
# Einstellungen fuer alle kuenftigen Benutzer ins Default-Profil schreiben.
reg.exe load HKU\VMDDefault C:\Users\Default\NTUSER.DAT | Out-Null
$k = 'HKU\VMDDefault\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'
reg.exe add $k /v HideFileExt /t REG_DWORD /d 0 /f | Out-Null   # Dateiendungen anzeigen
reg.exe add $k /v Hidden      /t REG_DWORD /d 1 /f | Out-Null   # versteckte Dateien anzeigen
reg.exe add $k /v LaunchTo    /t REG_DWORD /d 1 /f | Out-Null   # Explorer startet in "Dieser PC"
[gc]::Collect()
reg.exe unload HKU\VMDDefault | Out-Null
"Explorer-Defaults gesetzt."
# Tipp: Dateien aus Software\Files liegen im Gast unter C:\Setup\Files (z.B. eigene Installer).
# Braucht ein Skript einen Neustart:  New-Item C:\Setup\reboot.flag
