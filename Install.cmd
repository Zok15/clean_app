@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -File "%~dp0Install.ps1"
if errorlevel 1 (
  echo.
  echo Could not open the installer. Place CleanPhotos-Setup.exe next to Install.cmd,
  echo or install Inno Setup 6 or 7 to build the installer from source.
  pause
  exit /b 1
)
