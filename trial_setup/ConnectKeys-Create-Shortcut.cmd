@echo off
setlocal
set "CK_SELF=%~f0"
powershell -NoProfile -ExecutionPolicy Bypass -Command "$c = [IO.File]::ReadAllText($env:CK_SELF); $m = '###POWERSHELL_START###'; Invoke-Expression $c.Substring($c.LastIndexOf($m) + $m.Length)"
echo.
pause
goto :eof
###POWERSHELL_START###
$launcher = @'
# ConnectKeys launcher: starts WSL, Docker and the app. Opens the browser unless -Background is used.
param([switch]$Background)
$ErrorActionPreference = "Continue"
$env:WSL_UTF8 = "1"
$url = "http://localhost:3000"
$compose = "docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml"

function Test-AppReady {
    try {
        $be = Invoke-WebRequest -Uri "http://localhost:8000/health" -UseBasicParsing -TimeoutSec 5
        $fe = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 10
        return ($be.StatusCode -eq 200 -and $fe.StatusCode -eq 200)
    } catch { return $false }
}

function Stop-WithMessage($msg) {
    if ($Background) { exit 1 }
    Write-Host ""
    Write-Host $msg -ForegroundColor Yellow
    Write-Host "Please take a screenshot of this window and send it to support."
    Read-Host "Press Enter to close"
    exit 1
}

Write-Host "Starting ConnectKeys. This can take a minute or two..." -ForegroundColor Cyan

# Keep WSL running in the background, otherwise the app stops when this window closes
$keepAlive = Get-CimInstance Win32_Process -Filter "Name='wsl.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*sleep*infinity*" -and $_.CommandLine -like "*Ubuntu*" }
if (-not $keepAlive) {
    Start-Process -FilePath "wsl.exe" -ArgumentList "-d","Ubuntu","-u","root","--","sleep","infinity" -WindowStyle Hidden
    Start-Sleep -Seconds 2
}

# Already running: open it straight away
if (Test-AppReady) {
    if (-not $Background) { Start-Process $url }
    exit 0
}

# Only one start at a time (a click may arrive while the sign-in start is still running)
$lock = New-Object System.Threading.Mutex($false, "ConnectKeys-Start")
try { $null = $lock.WaitOne() } catch [System.Threading.AbandonedMutexException] { }

$dockerUp = $false
for ($i = 1; $i -le 30; $i++) {
    wsl -d Ubuntu -u root -- docker info *> $null
    if ($LASTEXITCODE -eq 0) { $dockerUp = $true; break }
    if ($i -eq 1 -or $i % 10 -eq 0) { wsl -d Ubuntu -u root -- service docker start *> $null }
    Start-Sleep -Seconds 2
}
if (-not $dockerUp) { Stop-WithMessage "Docker did not start." }

# --no-build: use what setup already built, so nothing is downloaded or rebuilt
wsl -d Ubuntu -u root -- bash -c "cd /opt/ck-app && $compose up -d --no-build"
if ($LASTEXITCODE -ne 0) { Stop-WithMessage "The application containers did not start." }
$lock.ReleaseMutex()

Write-Host "Waiting for the application to respond..."
for ($i = 1; $i -le 60; $i++) {
    if (Test-AppReady) {
        if (-not $Background) { Start-Process $url }
        exit 0
    }
    Start-Sleep -Seconds 3
}
Stop-WithMessage "The application did not respond in time."
'@

$dir = Join-Path $env:LOCALAPPDATA "ConnectKeys"
New-Item -ItemType Directory -Path $dir -Force | Out-Null
$script = Join-Path $dir "ConnectKeys-Start.ps1"
Set-Content -Path $script -Value $launcher -Encoding UTF8

$shell = New-Object -ComObject WScript.Shell
function New-AppShortcut($folder, $extra, $windowStyle) {
    $lnk = $shell.CreateShortcut((Join-Path $folder "ConnectKeys.lnk"))
    $lnk.TargetPath = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
    $lnk.Arguments = "-NoProfile -ExecutionPolicy Bypass $extra -File `"$script`""
    if ($extra) { $lnk.Arguments += " -Background" }
    $lnk.WorkingDirectory = $dir
    $lnk.IconLocation = "$env:SystemRoot\System32\shell32.dll,13"
    $lnk.WindowStyle = $windowStyle
    $lnk.Save()
}

# Desktop icon: opens the app
New-AppShortcut ([Environment]::GetFolderPath("Desktop")) "" 1
# Sign-in: gets the app ready in the background, without opening the browser
New-AppShortcut ([Environment]::GetFolderPath("Startup")) "-WindowStyle Hidden" 7

Write-Host "Done: 'ConnectKeys' shortcut created on the Desktop." -ForegroundColor Green
Write-Host "To pin it: right-click the icon > Show more options > Pin to taskbar."
