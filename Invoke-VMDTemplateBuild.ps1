# Startet einen Template-Build als eigenen (versteckten) Prozess - laeuft weiter, auch wenn das GUI geschlossen wird.
param([Parameter(Mandatory)][string]$ParamFile)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'VMDeploy.psm1') -Force
$p = Get-Content $ParamFile -Raw -Encoding UTF8 | ConvertFrom-Json
Remove-Item $ParamFile -Force -ErrorAction SilentlyContinue
$folder = Join-Path (Get-VMDPath Templates) $p.Name
New-Item -ItemType Directory -Path $folder -Force | Out-Null
Set-VMDLogFile (Join-Path $folder 'build.log')
try {
    New-VMDTemplate -Name $p.Name -IsoPath $p.IsoPath -ImageIndex $p.ImageIndex -EditionName $p.EditionName -Language $p.Language `
        -WingetIds @($p.WingetIds) -InstallUpdates ([bool]$p.InstallUpdates) -SwitchName $p.SwitchName
} catch {
    Write-VMDLog $_.ScriptStackTrace 'ERROR'
    exit 1
}
