# Yapbuster bridge - update for Windows.
# Pulls the newest package files (if this folder came from
# git), rebuilds the bridge, and checks it answers.
# Note: 'Continue', not 'Stop' - with 'Stop', Windows PowerShell 5.1
# turns any stderr line from docker into a fatal error.
$ErrorActionPreference = 'Continue'
Set-Location -Path $PSScriptRoot

function Read-EnvValue($name) {
    if (Test-Path '.\.env') {
        foreach ($line in Get-Content '.\.env') {
            if ($line -match "^\s*$name\s*=\s*(.*?)\s*$") { return $Matches[1] }
        }
    }
    return $null
}

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Host 'Docker was not found. Install Docker Desktop, then run update again.'
    exit 1
}
& docker info > $null 2> $null
if ($LASTEXITCODE -ne 0) {
    # Give a just-opened Docker Desktop a few chances to
    # become ready before declaring it not running.
    $dockerReady = $false
    foreach ($attempt in 1..6) {
        Start-Sleep -Seconds 3
        & docker info > $null 2> $null
        if ($LASTEXITCODE -eq 0) { $dockerReady = $true; break }
    }
    if (-not $dockerReady) {
        Write-Host 'Docker is not running. Open Docker Desktop, then run update again.'
        exit 1
    }
}
$script:ComposeV2 = $true
& docker compose version > $null 2> $null
if ($LASTEXITCODE -ne 0) {
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) { $script:ComposeV2 = $false }
    else { Write-Host 'Docker compose was not found. Update Docker Desktop, then run update again.'; exit 1 }
}
function Run-Compose([string[]]$ComposeArgs) {
    if ($script:ComposeV2) { & docker compose @ComposeArgs }
    else { & docker-compose @ComposeArgs }
}

# Get the newest files, if this folder is a git checkout.
if ((Test-Path '.\.git') -and (Get-Command git -ErrorAction SilentlyContinue)) {
    & git pull --quiet 2>$null
}

Run-Compose @('up', '-d', '--build')
if ($LASTEXITCODE -ne 0) {
    Write-Host 'Update failed: Docker could not rebuild the bridge. Run "docker compose logs" for details.'
    exit 1
}

$port = Read-EnvValue 'PORT'
if (-not $port) { $port = '5032' }
$healthy = $false
$deadline = (Get-Date).AddSeconds(90)
while ((Get-Date) -lt $deadline) {
    $body = & curl.exe -s --max-time 3 "http://localhost:$port/health" 2>$null
    if ($body -match '"ok"\s*:\s*true') { $healthy = $true; break }
    Start-Sleep -Seconds 2
}
if ($healthy) {
    Write-Host 'Yapbuster bridge is updated and running.'
} else {
    Write-Host 'The bridge restarted but did not answer its health check. Run "docker compose logs" for details.'
    exit 1
}
