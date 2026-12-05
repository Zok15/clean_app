param(
  [string]$CompilerPath,
  [string]$Version = '0.1.0'
)

$ErrorActionPreference = 'Stop'
$sourceRoot = $PSScriptRoot
$scriptPath = Join-Path $sourceRoot 'CleanPhotos.iss'
$outputPath = Join-Path $sourceRoot 'dist'

if (!$CompilerPath) {
  $command = Get-Command 'ISCC.exe' -ErrorAction SilentlyContinue
  if ($command) { $CompilerPath = $command.Source }
}

if (!$CompilerPath) {
  $candidates = @(
    (Join-Path $env:ProgramFiles 'Inno Setup 7\ISCC.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 7\ISCC.exe'),
    (Join-Path $env:ProgramFiles 'Inno Setup 6\ISCC.exe'),
    (Join-Path ${env:ProgramFiles(x86)} 'Inno Setup 6\ISCC.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 7\ISCC.exe'),
    (Join-Path $env:LOCALAPPDATA 'Programs\Inno Setup 6\ISCC.exe')
  )
  $CompilerPath = $candidates | Where-Object { Test-Path -LiteralPath $_ -PathType Leaf } | Select-Object -First 1
}

if (!$CompilerPath -or !(Test-Path -LiteralPath $CompilerPath -PathType Leaf)) {
  throw 'Не найден Inno Setup Compiler (ISCC.exe). Установите Inno Setup 7 с https://jrsoftware.org/isdl.php и запустите Build-Installer.ps1 ещё раз.'
}

if (!(Test-Path -LiteralPath $scriptPath -PathType Leaf)) { throw "Не найден файл сценария установщика: $scriptPath" }
New-Item -ItemType Directory -Path $outputPath -Force | Out-Null
$previousLocation = Get-Location
try {
  Set-Location -LiteralPath $sourceRoot
  & $CompilerPath "/O$outputPath" "/DMyAppVersion=$Version" $scriptPath
} finally {
  Set-Location -LiteralPath $previousLocation
}
if ($LASTEXITCODE -ne 0) { throw "Компиляция установщика завершилась с кодом $LASTEXITCODE." }

$installer = Join-Path $outputPath 'CleanPhotos-Setup.exe'
if (!(Test-Path -LiteralPath $installer -PathType Leaf)) { throw "ISCC завершился, но файл не найден: $installer" }
Write-Host "Установщик создан: $installer"
