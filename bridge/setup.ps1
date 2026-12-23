# Yapbuster bridge - one-step setup for Windows.
# Run this once. It checks Docker, creates your settings file
# (.env) with a bridge key it invents for you, starts the
# bridge, and prints the address and key the app needs.
# Note: 'Continue', not 'Stop' - with 'Stop', Windows PowerShell 5.1
# turns any stderr line from docker into a fatal error.
$ErrorActionPreference = 'Continue'
Set-Location -Path $PSScriptRoot

function Say($msg) { Write-Host $msg }

function Read-EnvValue($name) {
    if (Test-Path '.\.env') {
        foreach ($line in Get-Content '.\.env') {
            if ($line -match "^\s*$name\s*=\s*(.*?)\s*$") { return $Matches[1] }
        }
    }
    return $null
}

Say ''
Say 'Yapbuster bridge setup'
Say '====================='
Say ''

# --- 1. Docker must be installed and running -------------------------------
if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Say 'Docker is not installed on this computer yet.'
    Say 'Docker is the free program the bridge runs inside.'
    Say 'Get "Docker Desktop" from:'
    Say '  https://www.docker.com/products/docker-desktop'
    Say 'Install it, open it once so it finishes setting up,'
    Say 'then run this setup script again.'
    exit 1
}
& docker info > $null 2> $null
if ($LASTEXITCODE -ne 0) {
    # Docker Desktop can take a little while to become ready
    # after it is opened - give it a few chances before
    # declaring it not running.
    Say 'Waiting for Docker to be ready...'
    $dockerReady = $false
    foreach ($attempt in 1..6) {
        Start-Sleep -Seconds 3
        & docker info > $null 2> $null
        if ($LASTEXITCODE -eq 0) { $dockerReady = $true; break }
    }
    if (-not $dockerReady) {
        Say 'Docker is installed, but it is not running.'
        Say 'Open "Docker Desktop" from your Start menu, wait until'
        Say 'it says it is running, then run this setup script again.'
        exit 1
    }
}

# Which compose command does this Docker have?
$script:ComposeV2 = $true
& docker compose version > $null 2> $null
if ($LASTEXITCODE -ne 0) {
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) {
        $script:ComposeV2 = $false
    } else {
        Say 'Docker is running, but the "compose" part of Docker'
        Say 'was not found. Update Docker Desktop to the latest'
        Say 'version, then run this setup script again.'
        exit 1
    }
}
function Run-Compose([string[]]$ComposeArgs) {
    if ($script:ComposeV2) { & docker compose @ComposeArgs }
    else { & docker-compose @ComposeArgs }
}

# --- 2. Settings file (.env) ------------------------------------------------
if (Test-Path '.\.env') {
    Say 'Found your existing settings file (.env).'
    Say 'Leaving it exactly as it is - just starting the bridge'
    Say 'with the settings you already have.'
    Say ''
} else {
    Say 'First, you need a free TMDB API key. TMDB is the movie'
    Say 'and TV database the bridge uses to identify titles.'
    Say 'Your web browser is opening the TMDB key page now.'
    Say 'Make a free account there, then open the API section,'
    Say 'and copy either the "API Key" or the longer "API Read'
    Say 'Access Token" - either one works here.'
    Say ''
    if (-not $env:ADSCOUT_NO_BROWSER) {
        try { Start-Process 'https://www.themoviedb.org/settings/api' } catch { }
    }
    $tmdbKey = Read-Host 'Paste your TMDB key here, then press Enter'
    if ($null -ne $tmdbKey) { $tmdbKey = $tmdbKey.Trim() }
    if (-not $tmdbKey) {
        Say ''
        Say 'No TMDB key was entered, so setup cannot finish.'
        Say 'Nothing was changed. Run this setup script again'
        Say 'when you have the key.'
        exit 1
    }

    # Invent the bridge key: 24 letters/digits from a proper
    # random source (rejection sampling, no modulo bias).
    $alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789'.ToCharArray()
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $buffer = New-Object byte[] 64
    $picked = New-Object System.Collections.Generic.List[char]
    while ($picked.Count -lt 24) {
        $rng.GetBytes($buffer)
        foreach ($b in $buffer) {
            if ($b -lt 248) {
                $picked.Add($alphabet[$b % 62])
                if ($picked.Count -ge 24) { break }
            }
        }
    }
    $rng.Dispose()
    $bridgeKey = -join $picked

    $port = '5032'
    if ($env:PORT) { $port = $env:PORT }
    $lines = @(
        '# Yapbuster bridge settings. Keep this file private: it holds your keys.',
        "PORT=$port",
        "BRIDGE_KEY=$bridgeKey",
        "TMDB_KEY=$tmdbKey",
        '# Optional AIOStreams lines (see README) can be added below.'
    )
    $envPath = Join-Path $PSScriptRoot '.env'
    [System.IO.File]::WriteAllText($envPath, ($lines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    Say ''
    Say 'Settings file created. The bridge key was invented for'
    Say 'you - it is printed at the end of this setup.'
    Say ''
}

$port = Read-EnvValue 'PORT'
if (-not $port) { $port = '5032' }
$bridgeKey = Read-EnvValue 'BRIDGE_KEY'

# --- 3. Start the bridge -----------------------------------------------------
Say 'Starting the bridge (the first run builds it, which can'
Say 'take a minute)...'
Run-Compose @('up', '-d', '--build')
if ($LASTEXITCODE -ne 0) {
    Say ''
    Say 'Docker could not start the bridge. Scroll up for the'
    Say 'error, or run this in the package folder to see more:'
    Say '  docker compose logs'
    exit 1
}

Say 'Waiting for the bridge to answer...'
$healthy = $false
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
    $body = & curl.exe -s --max-time 3 "http://localhost:$port/health" 2>$null
    if ($body -match '"ok"\s*:\s*true') { $healthy = $true; break }
    Start-Sleep -Seconds 2
}
if (-not $healthy) {
    Say ''
    Say 'The bridge started but did not answer its health check'
    Say 'in time. Run this in the package folder to see why:'
    Say '  docker compose logs'
    exit 1
}

# --- 4. Summary ---------------------------------------------------------------
$lanIp = $null
try {
    # Skip virtual adapters (WSL, Hyper-V, Docker, VPNs) and
    # prefer the usual home Wi-Fi range, 192.168.x.x.
    $candidates = Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
        Where-Object {
            $_.IPAddress -match '^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.)' -and
            $_.InterfaceAlias -notmatch 'vEthernet|WSL|Hyper-V|VirtualBox|VMware|Tailscale|Docker|Loopback'
        } |
        Sort-Object @{ Expression = {
            if ($_.IPAddress -like '192.168.*') { 0 }
            elseif ($_.IPAddress -like '10.*') { 1 }
            else { 2 }
        } }
    $lanIp = ($candidates | Select-Object -First 1).IPAddress
} catch { }

Say ''
Say 'Done - your Yapbuster bridge is running.'
Say ''
Say 'Bridge addresses:'
Say "  On this computer:  http://localhost:$port"
if ($lanIp) {
    Say "  On your home Wi-Fi (for your phone):  http://${lanIp}:$port"
}
if ($bridgeKey) {
    Say ''
    Say 'Your bridge key (the app will ask for this):'
    Say "  $bridgeKey"
}
Say ''
Say 'Next steps:'
Say '  1. To try the web version, open the bridge address'
Say '     above in a browser and type the bridge key once.'
Say '  2. In the Yapbuster iPhone app, open the Settings tab'
Say '     and type the same address and the same bridge key.'
Say ''
Say 'The bridge keeps running in the background, and starts'
Say 'again when this computer reboots (as long as Docker'
Say 'starts). To stop it, run stop.ps1.'
