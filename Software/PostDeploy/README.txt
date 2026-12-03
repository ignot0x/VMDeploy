Skripte (*.ps1, *.cmd, *.bat) in diesem Ordner laufen in JEDER neu bereitgestellten VM
bei der ersten Anmeldung (erhoeht, alphabetisch). Log in der VM: C:\ProgramData\VMDeploy\firstlogon.log
Beispiel: 10-Hello.ps1  ->  Set-Content C:\Users\Public\Desktop\hallo.txt "Bereitgestellt am $(Get-Date)"
