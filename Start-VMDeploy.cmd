@echo off
rem Startet das VMDeploy-GUI (fordert Administratorrechte an).
powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0VMDeploy.ps1"
