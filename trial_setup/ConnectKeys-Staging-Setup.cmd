@echo off
setlocal
echo Starting ConnectKeys Staging Setup...
powershell -NoProfile -Command "$c = [System.IO.File]::ReadAllText('%~f0'); $m = '###POWERSHELL_START###'; $i = $c.LastIndexOf($m); $ps = $c.Substring($i + $m.Length); [System.IO.File]::WriteAllText('%TEMP%\ck_staging_setup.ps1', $ps, (New-Object System.Text.UTF8Encoding($true)))"
powershell -STA -NoProfile -ExecutionPolicy Bypass -File "%TEMP%\ck_staging_setup.ps1" -LaunchDir "%~dp0." -CmdPath "%~f0" -InputPath "%~1"
echo.
pause
goto :eof
###POWERSHELL_START###
param([string]$LaunchDir = "", [string]$CmdPath = "", [string]$InputPath = "")

$ErrorActionPreference = "Stop"
$env:WSL_UTF8 = "1"
$script:DebugLogPath = Join-Path $env:TEMP ("ck-staging-debug-" + (Get-Date -Format "yyyyMMdd-HHmmss") + ".log")
try { Start-Transcript -Path $script:DebugLogPath -Force | Out-Null } catch { }

function Write-Step($msg) { Write-Host "`n=== $msg ===" -ForegroundColor Cyan }
function Write-Ok($msg) { Write-Host "[OK] $msg" -ForegroundColor Green }
function Write-Warn($msg) { Write-Host "[WARN] $msg" -ForegroundColor Yellow }
function Write-Dbg($msg) { Write-Host "[DEBUG] $msg" -ForegroundColor DarkGray }

Write-Dbg "Debug log started: $script:DebugLogPath"
Write-Dbg "LaunchDir=$LaunchDir | CmdPath=$CmdPath | InputPath=$InputPath | User=$env:USERNAME | OS=$((Get-CimInstance Win32_OperatingSystem).Caption)"

function Test-IsAdmin {
    $id = [Security.Principal.WindowsIdentity]::GetCurrent()
    $p = New-Object Security.Principal.WindowsPrincipal($id)
    return $p.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Write-Utf8NoBomLf([string]$Path, [string]$Text) {
    $enc = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllText($Path, ($Text -replace "`r`n", "`n"), $enc)
}

function Resolve-RepoRoot([string]$Dir) {
    if ([string]::IsNullOrWhiteSpace($Dir)) { return $null }
    $d = $Dir.Trim().Trim('"').TrimEnd('\')
    if (-not (Test-Path $d)) { return $null }
    if (Test-Path (Join-Path $d "docker-compose.yml")) { return $d }
    foreach ($sub1 in (Get-ChildItem -Path $d -Directory -ErrorAction SilentlyContinue)) {
        if (Test-Path (Join-Path $sub1.FullName "docker-compose.yml")) { return $sub1.FullName }
        foreach ($sub2 in (Get-ChildItem -Path $sub1.FullName -Directory -ErrorAction SilentlyContinue)) {
            if (Test-Path (Join-Path $sub2.FullName "docker-compose.yml")) { return $sub2.FullName }
        }
    }
    return $null
}

$script:TempExtractDir = $null

function Expand-RepoZip([string]$ZipPath) {
    $z = $ZipPath.Trim().Trim('"')
    if (-not (Test-Path $z)) { throw "Zip file not found: $z" }
    $out = Join-Path $env:TEMP ("ck_unzip_" + (Get-Date -Format "yyyyMMddHHmmss"))
    New-Item -ItemType Directory -Force -Path $out | Out-Null
    $script:TempExtractDir = $out
    Write-Host "Extracting $z ..." -ForegroundColor Cyan
    if (Get-Command tar.exe -ErrorAction SilentlyContinue) {
        tar.exe -xf $z -C $out
        if ($LASTEXITCODE -ne 0) {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [System.IO.Compression.ZipFile]::ExtractToDirectory($z, $out)
        }
    } else {
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($z, $out)
    }
    $root = Resolve-RepoRoot $out
    if (-not $root) { throw "Could not find docker-compose.yml inside $z" }
    Write-Ok "Extracted repository."
    return $root
}

function Select-ZipFile {
    $dl = Join-Path $env:UserProfile "Downloads"
    $zips = @()
    if (Test-Path $dl) {
        $zips = @(Get-ChildItem -Path $dl -Filter "*.zip" -File -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 5)
    }
    if ($zips.Count -gt 0) {
        Write-Host ""
        Write-Host "Recent .zip files in Downloads:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $zips.Count; $i++) {
            Write-Host ("  [{0}] {1}  ({2})" -f ($i + 1), $zips[$i].Name, $zips[$i].LastWriteTime.ToString("yyyy-MM-dd HH:mm"))
        }
        Write-Host "  [B] Browse with Windows file picker"
        Write-Host "  [P] Paste a custom .zip path"
        $sel = Read-Host "Choose 1-$($zips.Count), B, or P [default: 1]"
        if ([string]::IsNullOrWhiteSpace($sel)) { $sel = "1" }
        if ($sel -match '^\d+$') {
            $idx = [int]$sel - 1
            if ($idx -ge 0 -and $idx -lt $zips.Count) { return $zips[$idx].FullName }
        }
        if ($sel -match '^[Pp]$') {
            return (Read-Host "Paste the full path to the .zip file")
        }
    }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Write-Host "Opening .zip file picker..." -ForegroundColor Cyan
        $dlg = New-Object System.Windows.Forms.OpenFileDialog
        $dlg.Title = "Select the downloaded ConnectKeys .zip file"
        $dlg.Filter = "ZIP archives (*.zip)|*.zip|All files (*.*)|*.*"
        if (Test-Path $dl) { $dlg.InitialDirectory = $dl }
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.FileName }
        return $null
    } catch { }
    return (Read-Host "Paste the full path to the .zip file")
}

function Select-Folder {
    $dl = Join-Path $env:UserProfile "Downloads"
    $dirs = @()
    if (Test-Path $dl) {
        $dirs = @(Get-ChildItem -Path $dl -Directory -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 5)
    }
    if ($dirs.Count -gt 0) {
        Write-Host ""
        Write-Host "Recent folders in Downloads:" -ForegroundColor Cyan
        for ($i = 0; $i -lt $dirs.Count; $i++) {
            Write-Host ("  [{0}] {1}  ({2})" -f ($i + 1), $dirs[$i].Name, $dirs[$i].LastWriteTime.ToString("yyyy-MM-dd HH:mm"))
        }
        Write-Host "  [B] Browse with Windows folder picker"
        Write-Host "  [P] Paste a custom folder path"
        $sel = Read-Host "Choose 1-$($dirs.Count), B, or P [default: 1]"
        if ([string]::IsNullOrWhiteSpace($sel)) { $sel = "1" }
        if ($sel -match '^\d+$') {
            $idx = [int]$sel - 1
            if ($idx -ge 0 -and $idx -lt $dirs.Count) { return $dirs[$idx].FullName }
        }
        if ($sel -match '^[Pp]$') {
            return (Read-Host "Paste the unzipped ConnectKeys folder path")
        }
    }
    try {
        Add-Type -AssemblyName System.Windows.Forms
        Write-Host "Opening folder picker..." -ForegroundColor Cyan
        $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
        $dlg.Description = "Select the unzipped ConnectKeys repository folder"
        if (Test-Path $dl) { $dlg.SelectedPath = $dl }
        if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dlg.SelectedPath }
        return $null
    } catch { }
    return (Read-Host "Paste the unzipped ConnectKeys folder path")
}

function Select-SourceInteractive {
    Write-Host ""
    Write-Host "How do you want to provide the ConnectKeys code?"
    Write-Host "  [1] Select a .zip file (auto-extracts for you)"
    Write-Host "  [2] Select an already-unzipped folder"
    $pickMode = Read-Host "Enter 1 or 2 [default: 1]"
    if ($pickMode -eq "2") {
        $f = Select-Folder
        if (-not [string]::IsNullOrWhiteSpace($f)) { return (Resolve-RepoRoot $f) }
        return $null
    } else {
        $z = Select-ZipFile
        if (-not [string]::IsNullOrWhiteSpace($z)) { return (Expand-RepoZip $z) }
        return $null
    }
}

Write-Step "1. Locating ConnectKeys repository"
$targetDir = "C:\ck-app"
$existingInstall = Test-Path "$targetDir\docker-compose.yml"

$srcRepo = $null
if (-not [string]::IsNullOrWhiteSpace($InputPath)) {
    $ip = $InputPath.Trim().Trim('"')
    if ($ip -match '\.zip$' -and (Test-Path $ip)) {
        $srcRepo = Expand-RepoZip $ip
    } elseif (Test-Path $ip) {
        $srcRepo = Resolve-RepoRoot $ip
    }
}

if (-not $srcRepo -and -not [string]::IsNullOrWhiteSpace($LaunchDir)) {
    $candidate = Resolve-RepoRoot $LaunchDir
    if ($candidate) {
        $srcRepo = $candidate
    } else {
        $localZips = @(Get-ChildItem -Path $LaunchDir -Filter "*.zip" -File -ErrorAction SilentlyContinue)
        if ($localZips.Count -eq 1) {
            $useLocalZip = Read-Host "Found '$($localZips[0].Name)' next to this script. Extract and use it? (Y/n)"
            if ($useLocalZip -eq "" -or $useLocalZip -match '^[Yy]') {
                $srcRepo = Expand-RepoZip $localZips[0].FullName
            }
        }
    }
}

if (-not $srcRepo) {
    if ($existingInstall) {
        Write-Host ""
        Write-Host "Existing staging installation detected at $targetDir" -ForegroundColor Green
        Write-Host "  [1] Start / manage existing $targetDir"
        Write-Host "  [2] Update from a newly downloaded .zip or unzipped folder"
        $mode = Read-Host "Enter 1 or 2 [default: 1]"
        if ($mode -eq "2") {
            $srcRepo = Select-SourceInteractive
        } else {
            $srcRepo = $targetDir
        }
    } else {
        $srcRepo = Select-SourceInteractive
    }
}

if (-not $srcRepo) { throw "Could not find docker-compose.yml in the selected folder." }
Write-Ok "Using repo: $srcRepo"

$normSrc = ([System.IO.Path]::GetFullPath($srcRepo)).TrimEnd('\')
if ($normSrc -ine $targetDir) {
    Write-Step "2. Copying files into $targetDir"
    $hadBackendEnv = Test-Path "$targetDir\backend\.env"
    $hadFrontendEnv = Test-Path "$targetDir\frontend\.env.local"
    if ($hadBackendEnv) { Copy-Item "$targetDir\backend\.env" "$env:TEMP\ck_backend.env.bak" -Force }
    if ($hadFrontendEnv) { Copy-Item "$targetDir\frontend\.env.local" "$env:TEMP\ck_frontend.env.local.bak" -Force }

    if (-not (Test-Path $targetDir)) { New-Item -ItemType Directory -Path $targetDir | Out-Null }
    robocopy $normSrc $targetDir /E /XD node_modules .next .venv __pycache__ ck-pilot-bundle /NFL /NDL /NJH /NJS /NC /NS | Out-Null
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed with exit code $LASTEXITCODE" }

    if ($hadBackendEnv) { Copy-Item "$env:TEMP\ck_backend.env.bak" "$targetDir\backend\.env" -Force }
    if ($hadFrontendEnv) { Copy-Item "$env:TEMP\ck_frontend.env.local.bak" "$targetDir\frontend\.env.local" -Force }
    if ($script:TempExtractDir -and (Test-Path $script:TempExtractDir)) {
        Remove-Item -Recurse -Force $script:TempExtractDir -ErrorAction SilentlyContinue
    }
    Write-Ok "Files staged into $targetDir (existing .env files preserved if present)."
}

Write-Step "3. Sizing WSL memory based on host RAM"
$osInfo = Get-CimInstance Win32_OperatingSystem
$totalRamGB = [math]::Round($osInfo.TotalVisibleMemorySize / 1MB, 1)
if ($totalRamGB -le 8.5) {
    $wslMem = "3GB"; $wslSwap = "1GB"
} elseif ($totalRamGB -le 12.5) {
    $wslMem = "5GB"; $wslSwap = "2GB"
} elseif ($totalRamGB -le 20.5) {
    $wslMem = "8GB"; $wslSwap = "2GB"
} else {
    $wslMem = "10GB"; $wslSwap = "2GB"
}

$wslCfgPath = Join-Path $env:UserProfile ".wslconfig"
$wslCfgUpdated = $false
$shouldWriteWslCfg = $false
if (-not (Test-Path $wslCfgPath)) {
    $shouldWriteWslCfg = $true
} else {
    $curCfg = Get-Content $wslCfgPath -Raw
    if ($curCfg -match '# ck-staging-managed' -and $curCfg -notmatch "memory=$wslMem") {
        $shouldWriteWslCfg = $true
    }
}
if ($shouldWriteWslCfg) {
    $cfgText = "# ck-staging-managed`n[wsl2]`nmemory=$wslMem`nswap=$wslSwap`n"
    Write-Utf8NoBomLf $wslCfgPath $cfgText
    $wslCfgUpdated = $true
    Write-Ok "Host RAM: ${totalRamGB} GB -> configured WSL limit: $wslMem (swap $wslSwap) in $wslCfgPath."
} else {
    Write-Ok "Host RAM: ${totalRamGB} GB -> keeping existing $wslCfgPath."
}

Write-Step "4. Checking WSL2 Ubuntu & CLI-only Docker Engine"
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$wslDistros = (wsl -l -q 2>$null | Out-String) -replace "`0", ""
$ErrorActionPreference = $prevEap

$hasUbuntu = $false
foreach ($line in ($wslDistros -split "`r?`n")) {
    if ($line.Trim() -eq "Ubuntu") { $hasUbuntu = $true; break }
}

if (-not $hasUbuntu) {
    Write-Warn "WSL Ubuntu is not installed yet."
    if (-not (Test-IsAdmin)) {
        Write-Host ""
        Write-Host "Administrator permission is required once to install WSL Ubuntu." -ForegroundColor Yellow
        if (-not [string]::IsNullOrWhiteSpace($CmdPath) -and (Test-Path $CmdPath)) {
            Write-Host "Opening Administrator prompt (click 'Yes' on Windows UAC)... this window will close." -ForegroundColor Cyan
            Start-Process -FilePath "cmd.exe" -ArgumentList "/c", "`"$CmdPath`"" -Verb RunAs
            exit 0
        }
        Write-Host "Please right-click this .cmd file -> 'Run as administrator', then run it again." -ForegroundColor Red
        exit 1
    }

    Write-Host "Installing WSL Ubuntu (one-time)..."
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    wsl --install -d Ubuntu --no-launch
    $wslInstallExit = $LASTEXITCODE
    $wslCheck = (wsl -l -q 2>$null | Out-String) -replace "`0", ""
    $ErrorActionPreference = $prevEap

    $ubuntuReady = $false
    foreach ($line in ($wslCheck -split "`r?`n")) {
        if ($line.Trim() -eq "Ubuntu") { $ubuntuReady = $true; break }
    }

    if (-not $ubuntuReady -or $wslInstallExit -ne 0) {
        Write-Host ""
        Write-Host "============================================================" -ForegroundColor Yellow
        Write-Host " NEXT STEP REQUIRED (WSL Install):" -ForegroundColor Yellow
        Write-Host " 1. If Windows asked to restart your PC, reboot now." -ForegroundColor Yellow
        Write-Host " 2. If a separate Ubuntu window opened, finish its prompt." -ForegroundColor Yellow
        Write-Host " 3. Then close this window and double-click" -ForegroundColor Yellow
        Write-Host "    ConnectKeys-Staging-Setup.cmd again to start Docker & the app." -ForegroundColor Yellow
        Write-Host "============================================================" -ForegroundColor Yellow
        exit 0
    }
    Write-Ok "WSL Ubuntu installed. Continuing automatically to Docker setup..."
}
Write-Ok "WSL Ubuntu is present."

# Apply newly written .wslconfig only if keepalive isn't already running containers
$hasKeepAlive = Get-CimInstance Win32_Process -Filter "Name='wsl.exe'" -ErrorAction SilentlyContinue |
    Where-Object { $_.CommandLine -like "*sleep*infinity*" -and $_.CommandLine -like "*Ubuntu*" }

if ($wslCfgUpdated -and -not $hasKeepAlive) {
    wsl --shutdown 2>$null
    Start-Sleep -Seconds 2
}

if (-not $hasKeepAlive) {
    Start-Process -FilePath "wsl.exe" -ArgumentList "-d","Ubuntu","-u","root","--","sleep","infinity" -WindowStyle Hidden
    Start-Sleep -Seconds 2
    Write-Ok "Started background WSL keepalive so containers stay running."
} else {
    Write-Ok "Background WSL keepalive already running."
}

$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- bash -c "command -v docker >/dev/null 2>&1"
$hasDocker = ($LASTEXITCODE -eq 0)
$ErrorActionPreference = $prevEap

if (-not $hasDocker) {
    Write-Host "Installing Docker Engine CLI inside WSL Ubuntu (one-time)..."
    wsl -d Ubuntu -u root -- bash -c "curl -fsSL https://get.docker.com | sh"
    if ($LASTEXITCODE -ne 0) { throw "Failed to install Docker inside WSL Ubuntu." }
    Write-Ok "Docker Engine CLI installed."
}

Write-Host "Configuring IPv4-only Docker networking in WSL (prevents IPv6 unreachable errors)..."
$ipv4Script = @'
set -e
sysctl -w net.ipv6.conf.all.disable_ipv6=1 net.ipv6.conf.default.disable_ipv6=1 net.ipv6.conf.lo.disable_ipv6=1 >/dev/null 2>&1 || true
if ! grep -q '^precedence ::ffff:0:0/96  100' /etc/gai.conf 2>/dev/null; then
  echo 'precedence ::ffff:0:0/96  100' >> /etc/gai.conf
fi
need_restart=0
if ! grep -q 'all.disable_ipv6=1' /etc/sysctl.d/99-ck-ipv4.conf 2>/dev/null; then
  printf 'net.ipv6.conf.all.disable_ipv6=1\nnet.ipv6.conf.default.disable_ipv6=1\nnet.ipv6.conf.lo.disable_ipv6=1\n' > /etc/sysctl.d/99-ck-ipv4.conf
  need_restart=1
fi
# Force Go's dockerd & containerd to use glibc getaddrinfo (respects disable_ipv6 + gai.conf instead of pure-Go AAAA queries)
for svc in docker containerd; do
  dir="/etc/systemd/system/${svc}.service.d"
  mkdir -p "$dir"
  if ! grep -q 'GODEBUG=netdns=cgo' "$dir/ck-ipv4.conf" 2>/dev/null; then
    printf '[Service]\nEnvironment="GODEBUG=netdns=cgo"\n' > "$dir/ck-ipv4.conf"
    need_restart=1
  fi
done
if [ -f /etc/default/docker ] && ! grep -q 'GODEBUG=netdns=cgo' /etc/default/docker 2>/dev/null; then
  echo 'export GODEBUG=netdns=cgo' >> /etc/default/docker
  need_restart=1
fi
if [ "$need_restart" -eq 1 ]; then
  systemctl daemon-reload >/dev/null 2>&1 || true
  systemctl restart containerd docker >/dev/null 2>&1 || service docker restart >/dev/null 2>&1 || true
fi
'@ -replace "`r`n", "`n"
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
$ipv4Script | wsl -d Ubuntu -u root -- bash -c "tr -d '\r' | bash -s"
$ErrorActionPreference = $prevEap

Write-Step "4b. WSL Network & Docker Debug Diagnostics"
$diagScript = @'
echo "--- WSL Kernel & IPv6 state ---"
uname -a
sysctl net.ipv6.conf.all.disable_ipv6 net.ipv6.conf.default.disable_ipv6 net.ipv6.conf.lo.disable_ipv6 2>&1 || true
echo "--- /etc/sysctl.d/99-ck-ipv4.conf ---"
cat /etc/sysctl.d/99-ck-ipv4.conf 2>&1 || true
echo "--- /etc/gai.conf precedence ---"
grep precedence /etc/gai.conf 2>&1 || true
echo "--- /etc/resolv.conf ---"
cat /etc/resolv.conf 2>&1 || true
echo "--- IPv4 routes & IPv6 addresses ---"
ip -4 route 2>&1 || true
ip -6 addr 2>&1 || true
echo "--- Connectivity probe to Docker Hub ---"
curl -sS -o /dev/null -w "auth default:     http=%{http_code} remote_ip=%{remote_ip} time=%{time_total}s err=%{errormsg}\n" --max-time 8 https://auth.docker.io/v2/ 2>&1 || true
curl -4 -sS -o /dev/null -w "auth ipv4:        http=%{http_code} remote_ip=%{remote_ip} time=%{time_total}s err=%{errormsg}\n" --max-time 8 https://auth.docker.io/v2/ 2>&1 || true
curl -sS -o /dev/null -w "registry default: http=%{http_code} remote_ip=%{remote_ip} time=%{time_total}s err=%{errormsg}\n" --max-time 8 https://registry-1.docker.io/v2/ 2>&1 || true
curl -4 -sS -o /dev/null -w "registry ipv4:    http=%{http_code} remote_ip=%{remote_ip} time=%{time_total}s err=%{errormsg}\n" --max-time 8 https://registry-1.docker.io/v2/ 2>&1 || true
echo "--- Docker daemon status & env ---"
systemctl show docker --property=Environment 2>&1 || true
docker version 2>&1 || true
'@ -replace "`r`n", "`n"
$prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
$diagScript | wsl -d Ubuntu -u root -- bash -c "tr -d '\r' | bash -s"
$ErrorActionPreference = $prevEap

Write-Host "Ensuring Docker Engine is running inside WSL..."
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
if (-not $dockerUp) {
    Write-Host ""
    Write-Host "============================================================" -ForegroundColor Yellow
    Write-Host " Docker installed, but WSL needs a quick restart to start it." -ForegroundColor Yellow
    Write-Host " Close this window and double-click ConnectKeys-Staging-Setup.cmd again." -ForegroundColor Yellow
    Write-Host "============================================================" -ForegroundColor Yellow
    wsl --shutdown 2>$null
    exit 1
}
Write-Ok "Docker Engine is running inside WSL."

Write-Step "5. Preparing environment files"
$beEnv = "$targetDir\backend\.env"
$feEnv = "$targetDir\frontend\.env.local"
if (-not (Test-Path $beEnv)) {
    $beContent = Get-Content "$targetDir\backend\.env.example" -Raw
    $bytes = New-Object byte[] 32
    [System.Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $randKey = ([System.BitConverter]::ToString($bytes) -replace '-', '').ToLowerInvariant()
    $beContent = $beContent -replace 'SECRET_KEY=change-me-to-a-long-random-string-in-production', "SECRET_KEY=$randKey"
    Write-Utf8NoBomLf $beEnv $beContent
    Write-Ok "Created backend\.env with generated SECRET_KEY."
} else {
    Write-Ok "Keeping existing backend\.env."
}

if (-not (Test-Path $feEnv)) {
    $feContent = Get-Content "$targetDir\frontend\.env.local.example" -Raw
    Write-Utf8NoBomLf $feEnv $feContent
    Write-Ok "Created frontend\.env.local."
} else {
    Write-Ok "Keeping existing frontend\.env.local."
}

Write-Step "6. Syncing to fast WSL Linux disk (/opt/ck-app) & starting pre-compiled mode"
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
Write-Utf8NoBomLf "$targetDir\docker-compose.staging-fast.yml" $fastOverride

# Stop running containers (keep volumes) BEFORE replacing /opt/ck-app so bind mounts never hold deleted inodes
$wslApp = "/opt/ck-app"
$prevEap = $ErrorActionPreference
$ErrorActionPreference = "Continue"
wsl -d Ubuntu -u root -- bash -c "if [ -f '$wslApp/docker-compose.yml' ]; then cd '$wslApp' && docker compose -p ck-app down >/dev/null 2>&1 || true; fi"
$ErrorActionPreference = $prevEap

# Mirror C:\ck-app into /opt/ck-app inside WSL ext4 (avoids slow /mnt/c 9P I/O)
wsl -d Ubuntu -u root -- bash -c "set -e; mkdir -p /opt/ck-app; find /opt/ck-app -mindepth 1 -delete; tar --exclude=node_modules --exclude=.next --exclude=.venv --exclude=__pycache__ --exclude=ck-pilot-bundle -C /mnt/c/ck-app -cf - . | tar -C /opt/ck-app -xf -"
if ($LASTEXITCODE -ne 0) { throw "Failed to sync files into /opt/ck-app inside WSL." }

# Keep project name 'ck-app' so existing Postgres/MinIO data volumes are preserved
# Pre-pull Dockerfile base images with retries (a single failed Docker Hub request aborts the whole build)
$pullScript = @'
cd /opt/ck-app || exit 0
images=$(awk 'toupper($1)=="FROM" { i=2; while ($i ~ /^--/) i++; if ($i ~ /[:@]/ && $i !~ /\$/) print $i }' backend/Dockerfile frontend/Dockerfile | tr -d '\r' | sort -u)
for img in $images; do
  for n in 1 2 3 4 5; do
    docker pull "$img" </dev/null && break
    echo "Pull of $img failed (attempt $n of 5)."
    [ "$n" -lt 5 ] && sleep $((n * 3))
  done
done
'@ -replace "`r`n", "`n"
Write-Host "Downloading base images..."
$prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
$pullScript | wsl -d Ubuntu -u root -- bash -c "tr -d '\r' | bash -s"
$ErrorActionPreference = $prevEap

Write-Dbg "Running: docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml up -d --build --force-recreate"
for ($attempt = 1; $attempt -le 3; $attempt++) {
    wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml up -d --build --force-recreate"
    if ($LASTEXITCODE -eq 0 -or $attempt -eq 3) { break }
    Write-Warn "docker compose up failed (attempt $attempt of 3). Retrying in 10s..."
    Start-Sleep -Seconds 10
}
if ($LASTEXITCODE -ne 0) {
    Write-Warn "docker compose up failed (exit $LASTEXITCODE). Collecting debug diagnostics..."
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && echo '--- compose ps ---' && docker compose -p ck-app ps -a && echo '--- compose logs ---' && docker compose -p ck-app logs --tail 40 && echo '--- dockerd & containerd logs ---' && (journalctl -u containerd -u docker -n 50 --no-pager 2>/dev/null || tail -n 40 /var/log/docker.log 2>/dev/null || true)"
    $ErrorActionPreference = $prevEap
    try { Stop-Transcript | Out-Null } catch { }
    if (Test-Path $targetDir) { Copy-Item $script:DebugLogPath (Join-Path $targetDir "staging-debug-latest.log") -Force -ErrorAction SilentlyContinue }
    Write-Host "Full debug log saved at: $script:DebugLogPath" -ForegroundColor Yellow
    if (Test-Path "$targetDir\staging-debug-latest.log") { Write-Host "Also copied to: $targetDir\staging-debug-latest.log" -ForegroundColor Yellow }
    throw "docker compose up failed."
}

Write-Host "Waiting for backend (8000) and frontend (3000) to respond..."
$beReady = $false
$feReady = $false
for ($i = 1; $i -le 36; $i++) {
    if (-not $beReady) {
        try {
            $r1 = Invoke-WebRequest -Uri "http://localhost:8000/health" -UseBasicParsing -TimeoutSec 5
            if ($r1.StatusCode -eq 200) { $beReady = $true; Write-Ok "Backend is ready (http://localhost:8000)." }
        } catch { }
    }
    if (-not $feReady) {
        try {
            $r2 = Invoke-WebRequest -Uri "http://localhost:3000" -UseBasicParsing -TimeoutSec 10
            if ($r2.StatusCode -eq 200) { $feReady = $true; Write-Ok "Frontend is ready (http://localhost:3000)." }
        } catch { }
    }
    if ($beReady -and $feReady) { break }
    Write-Host "  still starting... ($($i * 5)s) [backend=$beReady, frontend=$feReady]"
    Start-Sleep -Seconds 5
}
if (-not ($beReady -and $feReady)) {
    Write-Warn "One or more services did not pass HTTP check within 180s. Dumping container status & logs:"
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app ps -a && docker compose -p ck-app logs --tail 30 backend frontend"
    $ErrorActionPreference = $prevEap
}

# Wait loop above; seeding below

Write-Step "7. Seeding reference data"
wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml exec -T backend python -m app.seeds"
if ($LASTEXITCODE -ne 0) { throw "Reference data seed (app.seeds) failed." }

$defaultChoice = if ($existingInstall) { "3" } else { "1" }
Write-Host ""
Write-Host "Choose data setup:"
Write-Host "  [1] Load preloaded Dunder Mifflin demo data (accounts + sample documents)"
Write-Host "  [2] Start fresh and create 1 Admin account"
Write-Host "  [3] Skip (keep existing database as-is - recommended for updates/restarts)"
$choice = Read-Host "Enter 1, 2, or 3 [default: $defaultChoice]"
if ([string]::IsNullOrWhiteSpace($choice)) { $choice = $defaultChoice }

if ($choice -eq "1") {
    wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml exec -T -e ALLOW_DEMO_SEED=true backend python -m app.demo_seed"
    if ($LASTEXITCODE -ne 0) { Write-Warn "Demo seed exited with code $LASTEXITCODE." }
} elseif ($choice -eq "2") {
    $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
    $userCountRaw = wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml exec -T postgres psql -U ck_user -d ck_platform -tAc 'SELECT count(*) FROM users;'" 2>$null
    $ErrorActionPreference = $prevEap
    $userCount = 0
    [void][int]::TryParse(($userCountRaw | Out-String).Trim(), [ref]$userCount)

    if ($userCount -gt 0) {
        Write-Warn "Database currently has $userCount existing user(s)."
        $resetDb = Read-Host "Wipe existing DB & files to start completely empty? (y/N)"
        if ($resetDb -match '^[Yy]') {
            Write-Host "Resetting database and storage volumes..."
            wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml down -v"
            wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml up -d"
            for ($w = 1; $w -le 24; $w++) {
                try {
                    $r = Invoke-WebRequest -Uri "http://localhost:8000/health" -UseBasicParsing -TimeoutSec 5
                    if ($r.StatusCode -eq 200) { break }
                } catch { }
                Start-Sleep -Seconds 3
            }
            wsl -d Ubuntu -u root -- bash -c "cd '$wslApp' && docker compose -p ck-app -f docker-compose.yml -f docker-compose.staging-fast.yml exec -T backend python -m app.seeds"
            Write-Ok "Database reset to clean slate."
        }
    }

    Write-Host ""
    Write-Host "Create Super Admin account (password must be at least 12 characters, not a common word):" -ForegroundColor Cyan
    $adminCreated = $false
    while (-not $adminCreated) {
        $adminEmail = (Read-Host "Admin email (e.g. admin@company.com)").Trim()
        $adminName = (Read-Host "Admin full name").Trim()
        $secPwd = Read-Host -AsSecureString "Admin password (min 12 chars)"
        $bstr = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($secPwd)
        $adminPwd = [Runtime.InteropServices.Marshal]::PtrToStringAuto($bstr)
        [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)

        if ([string]::IsNullOrWhiteSpace($adminEmail) -or [string]::IsNullOrWhiteSpace($adminName) -or $adminPwd.Length -lt 12) {
            Write-Warn "Email, full name, and a password of at least 12 characters are required. Try again."
            continue
        }

        $payloadJson = @{
            INITIAL_ADMIN_EMAIL    = $adminEmail
            INITIAL_ADMIN_NAME     = $adminName
            INITIAL_ADMIN_PASSWORD = $adminPwd
        } | ConvertTo-Json -Compress
        $payloadB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($payloadJson))
        $pyStdin = "import os, json, base64, app.bootstrap_admin as b`nd = json.loads(base64.b64decode('$payloadB64'))`nos.environ.update(d)`nb.main()"

        $prevEap = $ErrorActionPreference; $ErrorActionPreference = "Continue"
        $pyStdin | wsl -d Ubuntu -u root -- docker compose -p ck-app --project-directory $wslApp -f "$wslApp/docker-compose.yml" -f "$wslApp/docker-compose.staging-fast.yml" exec -T backend python -
        $bootExit = $LASTEXITCODE
        $ErrorActionPreference = $prevEap

        if ($bootExit -eq 0) {
            $adminCreated = $true
            Write-Ok "Admin account ready."
        } else {
            $retry = Read-Host "Failed to create admin (see error above). Try again? (Y/n)"
            if ($retry -ne "" -and $retry -notmatch '^[Yy]') { break }
        }
    }
} else {
    Write-Ok "Kept existing database."
}

Write-Host ""
Write-Host "============================================================" -ForegroundColor Green
Write-Host " ConnectKeys Staging (Fast Mode) is LIVE at: http://localhost:3000" -ForegroundColor Green
Write-Host " (Backend API: http://localhost:8000/docs)" -ForegroundColor Green
Write-Host "============================================================" -ForegroundColor Green
try { Stop-Transcript | Out-Null } catch { }
if (Test-Path $targetDir) {
    Copy-Item $script:DebugLogPath (Join-Path $targetDir "staging-debug-latest.log") -Force -ErrorAction SilentlyContinue
    Write-Dbg "Debug log saved to: $targetDir\staging-debug-latest.log"
} else {
    Write-Dbg "Debug log saved to: $script:DebugLogPath"
}
$open = Read-Host "Open http://localhost:3000 in browser now? (Y/n)"
if ($open -eq "" -or $open -match '^[Yy]') {
    Start-Process "http://localhost:3000"
}