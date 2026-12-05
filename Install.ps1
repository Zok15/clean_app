$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$source = $PSScriptRoot
$installRoot = Join-Path $env:LOCALAPPDATA 'Programs\CleanPhotos'
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
$startLink = Join-Path $startMenu 'Clean Photos.lnk'
$uninstallLink = Join-Path $startMenu 'Uninstall Clean Photos.lnk'

New-Item -ItemType Directory -Force -Path $installRoot,$startMenu | Out-Null
foreach ($fileName in @('CleanPhotos.ps1','CleanPhotos.ico','VisionWorker.py','ClassicSeriesWorker.py','VisionSetup.ps1','Uninstall.ps1','README.md','THIRD_PARTY_NOTICES.md','LICENSE')) {
  $filePath = Join-Path $source $fileName
  if (Test-Path -LiteralPath $filePath -PathType Leaf) { Copy-Item -LiteralPath $filePath -Destination $installRoot -Force }
}

$shell = New-Object -ComObject WScript.Shell
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$appPath = Join-Path $installRoot 'CleanPhotos.ps1'
$shortcut = $shell.CreateShortcut($startLink)
$shortcut.TargetPath = $powershell
$shortcut.Arguments = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + $appPath + '"'
$shortcut.WorkingDirectory = $installRoot
$shortcut.Description = 'Анализ и очистка фотографий'
$shortcut.IconLocation = (Join-Path $installRoot 'CleanPhotos.ico') + ',0'
$shortcut.Save()

$remove = $shell.CreateShortcut($uninstallLink)
$remove.TargetPath = $powershell
$remove.Arguments = '-NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "' + (Join-Path $installRoot 'Uninstall.ps1') + '"'
$remove.WorkingDirectory = $installRoot
$remove.Description = 'Удалить Clean Photos'
$remove.IconLocation = $powershell + ',0'
$remove.Save()

[System.Windows.MessageBox]::Show("Установка завершена.`nПриложение появится в меню «Пуск» как Clean Photos.",'Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null
