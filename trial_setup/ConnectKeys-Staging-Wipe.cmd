@echo off
setlocal
echo ConnectKeys Staging Clean Wipe
powershell -NoProfile -Command "$c = [System.IO.File]::ReadAllText('%~f0'); $m = '###POWERSHELL_START###'; $i = $c.LastIndexOf($m); $ps = $c.Substring($i + $m.Length); [System.IO.File]::WriteAllText('%TEMP%\ck_staging_wipe.ps1', $ps, (New-Object System.Text.UTF8Encoding($true)))"
powershell -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\ck_staging_wipe.ps1"
echo.
pause
goto :eof
###POWERSHELL_START###
$ErrorActionPreference = "Continue"
$env:WSL_UTF8 = "1"

Write-Host ""
Write-Host "WARNING: This will completely remove:" -ForegroundColor Red
Write-Host "  1. WSL Ubuntu (including Docker, all containers, images, and database)"
Write-Host "  2. C:\ck-app"
Write-Host ""
$confirm = (Read-Host "Type WIPE (or Y) to confirm").Trim().ToUpperInvariant()
if ($confirm -notin @("WIPE", "Y", "YES")) {
    Write-Host "Cancelled (you entered '$confirm')." -ForegroundColor Yellow
    exit 0
}

Write-Host "Stopping background WSL processes..."
Get-CimInstance Win32_Process -Filter "Name='wsl.exe'" -ErrorAction SilentlyContinue | ForEach-Object {
    Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue
}

Write-Host "Stopping and unregistering WSL Ubuntu..."
wsl --terminate Ubuntu 2>$null
$wslDistros = (wsl -l -q 2>$null | Out-String) -replace "`0", ""
$hasUbuntu = $false
foreach ($line in ($wslDistros -split "`r?`n")) {
    if ($line.Trim() -eq "Ubuntu") { $hasUbuntu = $true; break }
}
if ($hasUbuntu) {
    wsl --unregister Ubuntu
} else {
    Write-Host "WSL Ubuntu is already absent."
}

if (Test-Path "C:\ck-app") {
    Write-Host "Removing C:\ck-app..."
    Remove-Item -Recurse -Force "C:\ck-app"
}

$wslCfg = Join-Path $env:UserProfile ".wslconfig"
if ((Test-Path $wslCfg) -and ((Get-Content $wslCfg -Raw) -match '# ck-staging-managed')) {
    Remove-Item -Force $wslCfg -ErrorAction SilentlyContinue
}

Write-Host "Done. Staging environment completely removed." -ForegroundColor Green
