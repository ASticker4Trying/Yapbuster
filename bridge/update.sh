#!/usr/bin/env bash
# Yapbuster bridge - update for Mac and Linux.
# Pulls the newest package files (if this folder came from
# git), rebuilds the bridge, and checks it answers.
set -u
cd "$(dirname "$0")"

env_value() {
    [ -f .env ] || return 0
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" .env | head -n 1 | sed 's/[[:space:]]*$//'
}

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
    echo 'Docker was not found or is not running. Start Docker, then run update again.'
    exit 1
fi
if docker compose version >/dev/null 2>&1; then
    COMPOSE='docker compose'
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE='docker-compose'
else
    echo 'Docker compose was not found. Update Docker, then run update again.'
    exit 1
fi

# Get the newest files, if this folder is a git checkout.
if [ -d .git ] && command -v git >/dev/null 2>&1; then
    git pull --quiet 2>/dev/null || true
fi

if ! $COMPOSE up -d --build; then
    echo "Update failed: Docker could not rebuild the bridge. Run \"$COMPOSE logs\" for details."
    exit 1
fi

PORT=$(env_value PORT)
[ -n "$PORT" ] || PORT=5032
healthy=''
tries=0
while [ $tries -lt 45 ]; do
    body=''
    if command -v curl >/dev/null 2>&1; then
        body=$(curl -s --max-time 3 "http://localhost:$PORT/health" 2>/dev/null || true)
    elif command -v wget >/dev/null 2>&1; then
        body=$(wget -q -T 3 -O - "http://localhost:$PORT/health" 2>/dev/null || true)
    fi
    case "$body" in
        *'"ok"'*true*) healthy=1; break ;;
    esac
    tries=$((tries + 1))
    sleep 2
done
if [ -n "$healthy" ]; then
    echo 'Yapbuster bridge is updated and running.'
else
    echo "The bridge restarted but did not answer its health check. Run \"$COMPOSE logs\" for details."
    exit 1
fi
