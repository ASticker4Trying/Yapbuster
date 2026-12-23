# Yapbuster bridge - stop for Windows.
# Stops the bridge. Your settings (.env) and cache (data
# folder) are kept, so setup or a restart brings it back
# exactly as it was.
# Note: 'Continue', not 'Stop' - with 'Stop', Windows PowerShell 5.1
# turns any stderr line from docker into a fatal error.
$ErrorActionPreference = 'Continue'
Set-Location -Path $PSScriptRoot

if (-not (Get-Command docker -ErrorAction SilentlyContinue)) {
    Write-Host 'Docker was not found, so there is nothing to stop.'
    exit 1
}
$useV2 = $true
& docker compose version > $null 2> $null
if ($LASTEXITCODE -ne 0) {
    if (Get-Command docker-compose -ErrorAction SilentlyContinue) { $useV2 = $false }
    else { Write-Host 'Docker compose was not found, so there is nothing to stop.'; exit 1 }
}
if ($useV2) { & docker compose down } else { & docker-compose down }
if ($LASTEXITCODE -eq 0) {
    Write-Host 'Yapbuster bridge stopped.'
} else {
    Write-Host 'Docker reported a problem stopping the bridge. Is Docker Desktop running?'
    exit 1
}
