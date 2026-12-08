# FanSymphony v1.1.0 — Windows installer (PowerShell).
# Run:  powershell -ExecutionPolicy Bypass -File scripts\install_windows.ps1
$ErrorActionPreference = "Stop"

$RepoDir = Split-Path -Parent $PSScriptRoot
$VenvDir = Join-Path $RepoDir ".venv"

Write-Host "==> FanSymphony installer (Windows)"

$py = Get-Command py -ErrorAction SilentlyContinue
if (-not $py) { $py = Get-Command python -ErrorAction SilentlyContinue }
if (-not $py) { Write-Error "Python 3.10+ not found. Install from python.org first."; exit 1 }

Write-Host "==> Creating venv at $VenvDir"
& $py.Source -m venv $VenvDir
$pip = Join-Path $VenvDir "Scripts\pip.exe"
$fansymphony = Join-Path $VenvDir "Scripts\fansymphony.exe"

& $pip install --upgrade pip | Out-Null
& $pip install $RepoDir

Write-Host "==> Doctor check"
& $fansymphony doctor

Write-Host "==> Done. Run:"
Write-Host "    $fansymphony serve   # open http://127.0.0.1:19110 and install the PWA"
Write-Host "    $fansymphony discover"