# SPDX-License-Identifier: GPL-3.0-only
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
$runtimeRoot = $args[0]
$pythonCommand = Get-Command python.exe -ErrorAction SilentlyContinue
if ($pythonCommand) { $basePython = $pythonCommand.Source }
else {
  $launcher = Get-Command py.exe -ErrorAction SilentlyContinue
  if (!$launcher) { throw 'Python 3.11 or newer is required.' }
  & $launcher.Source -3 -m venv $runtimeRoot
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python environment.' }
  $basePython = $null
}
if ($basePython) {
  & $basePython -m venv $runtimeRoot
  if ($LASTEXITCODE -ne 0) { throw 'Could not create the Python environment.' }
}
$venvPython = Join-Path $runtimeRoot 'Scripts\python.exe'
& $venvPython -m pip install --upgrade pip
if ($LASTEXITCODE -ne 0) { throw 'Could not update pip.' }
& $venvPython -m pip install 'numpy>=1.26' 'opencv-python-headless>=4.10'
if ($LASTEXITCODE -ne 0) { throw 'Could not install OpenCV and NumPy.' }
