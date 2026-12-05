$ErrorActionPreference = 'Stop'
$sourceRoot = $PSScriptRoot
$installer = Join-Path $sourceRoot 'CleanPhotos-Setup.exe'
if (!(Test-Path -LiteralPath $installer -PathType Leaf)) {
  $installer = Join-Path $sourceRoot 'dist\CleanPhotos-Setup.exe'
}

if (!(Test-Path -LiteralPath $installer -PathType Leaf)) {
  & (Join-Path $sourceRoot 'Build-Installer.ps1')
  $installer = Join-Path $sourceRoot 'dist\CleanPhotos-Setup.exe'
}

if (!(Test-Path -LiteralPath $installer -PathType Leaf)) { throw 'Не найден установщик CleanPhotos-Setup.exe.' }
Start-Process -FilePath $installer
