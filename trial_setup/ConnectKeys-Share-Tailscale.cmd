@echo off
setlocal
echo Starting ConnectKeys Tailscale Share Manager...
powershell -NoProfile -Command "$c = [System.IO.File]::ReadAllText('%~f0'); $m = '###POWERSHELL_START###'; $i = $c.LastIndexOf($m); $ps = $c.Substring($i + $m.Length); [System.IO.File]::WriteAllText('%TEMP%\ck_share_tailscale.ps1', $ps, (New-Object System.Text.UTF8Encoding($true)))"
powershell -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\ck_share_tailscale.ps1"
echo.
pause
goto :eof
###POWERSHELL_START###
$ErrorActionPreference = "Stop"
$env:WSL_UTF8 = "1"

function Write-Step($msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Write-Ok($msg) { Write-Host "[OK] $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }

function Write-Utf8NoBomLf([string]$Path, [string]$Text) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, ($Text -replace "`r`n", "`n"), $enc)
}

Write-Step "1. Checking WSL Ubuntu, Docker & ConnectKeys staging install"
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$wslDistros = (wsl -l -q 2>$null | Out-String) -replace "`0", ""
$ErrorActionPreference = $prevEap

$hasUbuntu = $false
foreach ($line in ($wslDistros -split "`r?`n")) {
    if ($line.Trim() -eq "Ubuntu") { $hasUbuntu = $true; break }
}
if (-not $hasUbuntu) {
    throw "WSL Ubuntu is not installed yet. Run ConnectKeys-Staging-Setup.cmd first."
}

$hasKeepAlive = Get-CimInstance Win32_Process -Filter "Name='wsl.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*sleep*infinity*" -and $_.CommandLine -like "*Ubuntu*" }
if (-not $hasKeepAlive) {
    Start-Process -FilePath "wsl.exe" -ArgumentList "-d","Ubuntu","-u","root","--","sleep","infinity" -WindowStyle Hidden
    Start-Sleep -Seconds 2
    Write-Ok "Started background WSL keepalive."
}

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- test -f /opt/ck-app/docker-compose.yml
$hasApp = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = $prevEap
if (-not $hasApp) {
    throw "/opt/ck-app not found in WSL. Run ConnectKeys-Staging-Setup.cmd first."
}

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- docker info *> $null
$dockerUp = ($LASTEXITCODE -eq 0)
if (-not $dockerUp) {
    wsl -d Ubuntu -u root -- service docker start *> $null
    for ($i = 1; $i -le 20; $i++) {
        wsl -d Ubuntu -u root -- docker info *> $null
        if ($LASTEXITCODE -eq 0) { $dockerUp = $true; break }
        Start-Sleep -Seconds 1
    }
}
$ErrorActionPreference = $prevEap
if (-not $dockerUp) { throw "Docker Engine is not running inside WSL Ubuntu." }
Write-Ok "Docker and /opt/ck-app are ready."

Write-Host ""
Write-Host "What would you like to do?" -ForegroundColor Cyan
Write-Host "  [1] Enable / Start Tailscale HTTPS sharing (for remote client testing)"
Write-Host "  [2] Revert back to local-only mode (http://localhost:3000) & stop Tailscale share"
Write-Host "  [3] Check current Tailscale share status"
$action = Read-Host "Enter 1, 2, or 3 [default: 1]"
if ([string]::IsNullOrWhiteSpace($action)) { $action = "1" }

if ($action -eq "3") {
    Write-Step "Current Tailscale Status"
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    wsl -d Ubuntu -u root -- tailscale status
    wsl -d Ubuntu -u root -- tailscale serve status
    $ErrorActionPreference = $prevEap
    exit 0
}

if ($action -eq "2") {
    Write-Step "Reverting to local-only mode (http://localhost:3000)"
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    wsl -d Ubuntu -u root -- tailscale funnel reset *> $null
    wsl -d Ubuntu -u root -- tailscale serve reset *> $null
    $ErrorActionPreference = $prevEap
    Write-Ok "Disabled Tailscale Serve/Funnel exposure."

    $wslApp = "/opt/ck-app"
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    wsl -d Ubuntu -u root -- bash -c "command -v caddy >/dev/null 2>&1 && caddy stop >/dev/null 2>&1 || true; pkill -x caddy >/dev/null 2>&1 || true; cd '$wslApp' && docker rm -f ck-app-proxy-1 >/dev/null 2>&1 || true"
    $ErrorActionPreference = $prevEap

    if (-not (Test-Path "C:\ck-app\docker-compose.staging-fast.yml")) {
        $fastOverride = @"
services:
  backend:
    volumes: !reset []
    command: ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
  frontend:
    build:
      context: ./frontend
      target: prod
      args:
        NEXT_PUBLIC_API_BASE_URL: `${NEXT_PUBLIC_API_BASE_URL:-http://localhost:`${BACKEND_PORT:-8000}}
    volumes: !reset []
    command: ["node", "server.js"]
"@
        Write-Utf8NoBomLf "C:\ck-app\docker-compose.staging-fast.yml" $fastOverride
    }
    wsl -d Ubuntu -u root -- cp /mnt/c/ck-app/docker-compose.staging-fast.yml /opt/ck-app/docker-compose.staging-fast.yml
    wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml up -d --build"
    if ($LASTEXITCODE -ne 0) { throw "Failed to restore local staging stack." }

    Write-Host "Waiting for http://localhost:3000..."
    for ($i = 1; $i -le 24; $i++) {
        try {
            $r = Invoke-WebRequest -Uri "http://localhost:3000" -UseBasicParsing -TimeoutSec 5
            if ($r.StatusCode -eq 200) { break }
        } catch { }
        Start-Sleep -Seconds 3
    }
    Write-Ok "Reverted! ConnectKeys is back on http://localhost:3000 (local-only, all data kept)."
    $openLocal = Read-Host "Open http://localhost:3000 now? (Y/n)"
    if ($openLocal -eq "" -or $openLocal -match '^[Yy]') { Start-Process "http://localhost:3000" }
    exit 0
}

# --- Action 1: Enable Tailscale Share ---
Write-Step "2. Checking Tailscale inside WSL Ubuntu"
$prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- bash -c "command -v tailscale >/dev/null 2>&1"
$hasTs = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = $prevEap

if (-not $hasTs) {
    Write-Host "Installing Tailscale inside WSL Ubuntu (one-time)..."
    wsl -d Ubuntu -u root -- bash -c "curl -fsSL https://tailscale.com/install.sh | sh"
    if ($LASTEXITCODE -ne 0) { throw "Failed to install Tailscale inside WSL Ubuntu." }
    Write-Ok "Tailscale installed."
}

$prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- bash -c "tailscale status >/dev/null 2>&1 || systemctl start tailscaled >/dev/null 2>&1 || service tailscaled start >/dev/null 2>&1 || true"
$statusJson = wsl -d Ubuntu -u root -- tailscale status --json 2>$null | Out-String
$ErrorActionPreference = $prevEap

$tsState = ""
$tsDns = ""
try {
    $parsed = $statusJson | ConvertFrom-Json
    $tsState = $parsed.BackendState
    if ($parsed.Self -and $parsed.Self.DNSName) {
        $tsDns = ($parsed.Self.DNSName).TrimEnd('.')
    }
} catch { }

if ($tsState -ne "Running" -or [string]::IsNullOrWhiteSpace($tsDns)) {
    Write-Host ""
    Write-Host "Tailscale is not logged in yet on this WSL instance." -ForegroundColor Yellow
    Write-Host "How do you want to connect Tailscale?"
    Write-Host "  [1] Paste the 'Add Linux server' command or auth-key from Tailscale admin console"
    Write-Host "  [2] Interactive login (opens a login URL in your browser)"
    $loginOpt = Read-Host "Enter 1 or 2 [default: 1]"
    if ($loginOpt -eq "2") {
        wsl -d Ubuntu -u root -- tailscale up
    } else {
        Write-Host ""
        Write-Host "Paste the full install script OR just the tskey-auth-... token from Tailscale:" -ForegroundColor Cyan
        $rawInput = (Read-Host "Paste here").Trim()
        if ($rawInput -match '(tskey-[A-Za-z0-9_-]+)') {
            $authKey = $matches[1]
            wsl -d Ubuntu -u root -- tailscale up --auth-key="$authKey"
        } else {
            throw "Could not find a tskey-... auth key in what you pasted. Re-run and choose [2] for browser login or paste the command containing tskey-..."
        }
    }
    $statusJson = wsl -d Ubuntu -u root -- tailscale status --json | Out-String
    $parsed = $statusJson | ConvertFrom-Json
    $tsState = $parsed.BackendState
    $tsDns = ($parsed.Self.DNSName).TrimEnd('.')
    if ($tsState -ne "Running" -or [string]::IsNullOrWhiteSpace($tsDns)) {
        throw "Tailscale did not reach Running state (state=$tsState)."
    }
}

$tsUrl = "https://$tsDns"
Write-Ok "Tailscale connected! Machine HTTPS domain: $tsUrl"

Write-Step "3. Choosing sharing visibility"
Write-Host "  [1] Tailscale Funnel - Public HTTPS URL ($tsUrl). Client needs NO Tailscale."
Write-Host "  [2] Tailscale Serve  - Private HTTPS URL ($tsUrl). Only devices in your Tailscale network."
$vis = Read-Host "Enter 1 or 2 [default: 1]"
if ([string]::IsNullOrWhiteSpace($vis)) { $vis = "1" }

Write-Step "4. Configuring single-origin proxy & rebuilding frontend for $tsUrl"
$prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- bash -c "command -v caddy >/dev/null 2>&1"
$hasCaddy = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = $prevEap
if (-not $hasCaddy) {
    Write-Host "Installing lightweight Caddy proxy inside WSL Ubuntu (via apt, no Docker Hub needed)..."
    wsl -d Ubuntu -u root -- bash -c "DEBIAN_FRONTEND=noninteractive apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq caddy && (systemctl disable --now caddy >/dev/null 2>&1 || service caddy stop >/dev/null 2>&1 || true)"
    if ($LASTEXITCODE -ne 0) { throw "Failed to install caddy in WSL Ubuntu." }
    Write-Ok "Caddy installed in WSL."
}

$caddyTs = @"
{
	auto_https off
}

:8080 {
	@api path /api/v1/*
	handle @api {
		reverse_proxy 127.0.0.1:8000
	}

	@store {
		path /ck-documents/*
		method GET HEAD
	}
	handle @store {
		reverse_proxy 127.0.0.1:9000
	}

	handle {
		reverse_proxy 127.0.0.1:3000
	}
}
"@
Write-Utf8NoBomLf "C:\ck-app\Caddyfile.tailscale" $caddyTs

$composeTs = @"
services:
  backend:
    volumes: !reset []
    command: ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
    environment:
      CORS_ORIGINS: $tsUrl
      STORAGE_PUBLIC_ENDPOINT: $tsUrl
  frontend:
    build:
      context: ./frontend
      target: prod
      args:
        NEXT_PUBLIC_API_SAME_ORIGIN: "1"
    environment:
      NEXT_PUBLIC_API_BASE_URL: ""
    volumes: !reset []
    command: ["node", "server.js"]
"@
Write-Utf8NoBomLf "C:\ck-app\docker-compose.tailscale.yml" $composeTs

wsl -d Ubuntu -u root -- cp /mnt/c/ck-app/Caddyfile.tailscale /opt/ck-app/Caddyfile.tailscale
wsl -d Ubuntu -u root -- cp /mnt/c/ck-app/docker-compose.tailscale.yml /opt/ck-app/docker-compose.tailscale.yml

wsl -d Ubuntu -u root -- bash -c "cd /opt/ck-app && docker compose -p ck-app -f docker-compose.yml -f docker-compose.tailscale.yml up -d --build --force-recreate"
if ($LASTEXITCODE -ne 0) { throw "Failed to start single-origin stack for Tailscale." }

wsl -d Ubuntu -u root -- bash -c "caddy stop >/dev/null 2>&1 || true; pkill -x caddy >/dev/null 2>&1 || true; caddy start --config /opt/ck-app/Caddyfile.tailscale"
if ($LASTEXITCODE -ne 0) { throw "Failed to start Caddy proxy on port 8080." }
Write-Ok "Caddy single-origin proxy running on port 8080."

Write-Host "Waiting for local proxy (http://localhost:8080) to answer..."
$proxyReady = $false
for ($i = 1; $i -le 30; $i++) {
    try {
        $r = Invoke-WebRequest -Uri "http://localhost:8080" -UseBasicParsing -TimeoutSec 5
        if ($r.StatusCode -eq 200) { $proxyReady = $true; break }
    } catch { }
    Start-Sleep -Seconds 3
}
if (-not $proxyReady) { Write-Warn "Proxy took longer than expected; continuing to Tailscale routing." }
else { Write-Ok "Single-origin proxy is responding on localhost:8080." }

Write-Step "5. Enabling Tailscale HTTPS route"
$prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- tailscale funnel reset *> $null
wsl -d Ubuntu -u root -- tailscale serve reset *> $null
$ErrorActionPreference = $prevEap

if ($vis -eq "2") {
    wsl -d Ubuntu -u root -- tailscale serve --bg 8080
    if ($LASTEXITCODE -ne 0) { throw "tailscale serve failed." }
    Write-Ok "Private Tailscale Serve is active."
} else {
    Write-Host "If Tailscale prompts with a 'To enable, visit: https://login.tailscale.com/...' URL below, open it in your browser and click Enable." -ForegroundColor Yellow
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    wsl -d Ubuntu -u root -- tailscale funnel --bg 8080
    $funnelExit = $LASTEXITCODE
    $ErrorActionPreference = $prevEap
    if ($funnelExit -ne 0) { throw "tailscale funnel failed." }
    Write-Ok "Public Tailscale Funnel is active."
}

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " ConnectKeys is now LIVE & SHAREABLE at:" -ForegroundColor Green
Write-Host "   $tsUrl" -ForegroundColor Green
Write-Host "" -ForegroundColor Green
Write-Host " To stop sharing & revert back to http://localhost:3000:" -ForegroundColor Green
Write-Host "   Run ConnectKeys-Share-Tailscale.cmd again -> choose [2]" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
$open = Read-Host "Open $tsUrl in your browser to test now? (Y/n)"
if ($open -eq "" -or $open -match '^[Yy]') {
    Start-Process $tsUrl
}
