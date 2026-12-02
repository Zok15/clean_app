@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Uninstall.ps1"
if errorlevel 1 pause
