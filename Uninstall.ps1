$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName PresentationFramework
$answer = [System.Windows.MessageBox]::Show('Удалить Clean Photos и его ярлыки? Фотографии и отчёты не затрагиваются.','Удаление Clean Photos',[System.Windows.MessageBoxButton]::YesNo,[System.Windows.MessageBoxImage]::Question)
if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { exit }

$installRoot = Join-Path $env:LOCALAPPDATA 'Programs\CleanPhotos'
$startMenu = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'
Remove-Item -LiteralPath (Join-Path $startMenu 'Clean Photos.lnk') -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $startMenu 'Uninstall Clean Photos.lnk') -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $installRoot -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'CleanPhotos\PreviewCache') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'CleanPhotos\VisionRuntime') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'CleanPhotos\VisionModels') -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'CleanPhotos\Settings.json') -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'CleanPhotos\CacheIndex.json') -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath (Join-Path $env:LOCALAPPDATA 'CleanPhotos\FolderScopes.json') -Force -ErrorAction SilentlyContinue
[System.Windows.MessageBox]::Show('Приложение удалено. Фотографии не затронуты.','Clean Photos',[System.Windows.MessageBoxButton]::OK,[System.Windows.MessageBoxImage]::Information) | Out-Null
