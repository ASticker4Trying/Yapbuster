#!/usr/bin/env bash
# Yapbuster bridge - stop for Mac and Linux.
# Stops the bridge. Your settings (.env) and cache (data
# folder) are kept, so setup or a restart brings it back
# exactly as it was.
set -u
cd "$(dirname "$0")"

if ! command -v docker >/dev/null 2>&1; then
    echo 'Docker was not found, so there is nothing to stop.'
    exit 1
fi
if docker compose version >/dev/null 2>&1; then
    COMPOSE='docker compose'
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE='docker-compose'
else
    echo 'Docker compose was not found, so there is nothing to stop.'
    exit 1
fi

if $COMPOSE down; then
    echo 'Yapbuster bridge stopped.'
else
    echo 'Docker reported a problem stopping the bridge. Is Docker running?'
    exit 1
fi
