#!/usr/bin/env bash
# Yapbuster bridge - one-step setup for Mac and Linux.
# Run this once. It checks Docker, creates your settings file
# (.env) with a bridge key it invents for you, starts the
# bridge, and prints the address and key the app needs.
set -u
cd "$(dirname "$0")"

say() { printf '%s\n' "$1"; }

env_value() {
    # Print the value of $1 from .env, or nothing.
    [ -f .env ] || return 0
    sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" .env | head -n 1 | sed 's/[[:space:]]*$//'
}

say ''
say 'Yapbuster bridge setup'
say '====================='
say ''

# --- 1. Docker must be installed and running -------------------------------
if ! command -v docker >/dev/null 2>&1; then
    say 'Docker is not installed on this computer yet.'
    say 'Docker is the free program the bridge runs inside.'
    say 'Get "Docker Desktop" (Mac) from:'
    say '  https://www.docker.com/products/docker-desktop'
    say 'On Linux, install Docker Engine using the instructions'
    say 'for your distribution. Then run this setup script again.'
    exit 1
fi
if ! docker info >/dev/null 2>&1; then
    say 'Docker is installed, but it is not running.'
    say 'Open Docker Desktop (Mac) or start the Docker service'
    say '(Linux), wait until it is running, then run this setup'
    say 'script again.'
    exit 1
fi

# Which compose command does this Docker have?
if docker compose version >/dev/null 2>&1; then
    COMPOSE='docker compose'
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE='docker-compose'
else
    say 'Docker is running, but the "compose" part of Docker'
    say 'was not found. Update Docker to the latest version,'
    say 'then run this setup script again.'
    exit 1
fi

# --- 2. Settings file (.env) ------------------------------------------------
if [ -f .env ]; then
    say 'Found your existing settings file (.env).'
    say 'Leaving it exactly as it is - just starting the bridge'
    say 'with the settings you already have.'
    say ''
else
    say 'First, you need a free TMDB API key. TMDB is the movie'
    say 'and TV database the bridge uses to identify titles.'
    say 'Your web browser is opening the TMDB key page now.'
    say 'Make a free account there, then open the API section,'
    say 'and copy either the "API Key" or the longer "API Read'
    say 'Access Token" - either one works here.'
    say ''
    if [ -z "${ADSCOUT_NO_BROWSER:-}" ]; then
        TMDB_PAGE='https://www.themoviedb.org/settings/api'
        if [ "$(uname)" = 'Darwin' ]; then
            open "$TMDB_PAGE" >/dev/null 2>&1 || true
        elif command -v xdg-open >/dev/null 2>&1; then
            xdg-open "$TMDB_PAGE" >/dev/null 2>&1 || true
        fi
    fi
    if [ -t 0 ]; then
        printf 'Paste your TMDB key here, then press Enter (typing stays hidden): '
        read -r -s TMDB_KEY
        printf '\n'
    else
        printf 'Paste your TMDB key here, then press Enter: '
        read -r TMDB_KEY
    fi
    TMDB_KEY=$(printf '%s' "$TMDB_KEY" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
    if [ -z "$TMDB_KEY" ]; then
        say ''
        say 'No TMDB key was entered, so setup cannot finish.'
        say 'Nothing was changed. Run this setup script again'
        say 'when you have the key.'
        exit 1
    fi

    # Invent the bridge key: 24 letters/digits from the
    # system random source.
    BRIDGE_KEY=$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)
    if [ -z "$BRIDGE_KEY" ] && command -v openssl >/dev/null 2>&1; then
        BRIDGE_KEY=$(openssl rand -base64 48 | LC_ALL=C tr -dc 'A-Za-z0-9' | head -c 24)
    fi
    if [ -z "$BRIDGE_KEY" ]; then
        say 'Could not generate a bridge key on this system.'
        say 'Nothing was changed. Create the .env file by hand'
        say 'instead - the README explains how.'
        exit 1
    fi

    PORT_TO_USE=${PORT:-5032}
    ( umask 077 && printf '%s\n' \
        '# Yapbuster bridge settings. Keep this file private: it holds your keys.' \
        "PORT=$PORT_TO_USE" \
        "BRIDGE_KEY=$BRIDGE_KEY" \
        "TMDB_KEY=$TMDB_KEY" \
        '# Optional AIOStreams lines (see README) can be added below.' \
        > .env )
    say ''
    say 'Settings file created. The bridge key was invented for'
    say 'you - it is printed at the end of this setup.'
    say ''
fi

PORT=$(env_value PORT)
[ -n "$PORT" ] || PORT=5032
BRIDGE_KEY=$(env_value BRIDGE_KEY)

# --- 3. Start the bridge -----------------------------------------------------
say 'Starting the bridge (the first run builds it, which can'
say 'take a minute)...'
if ! $COMPOSE up -d --build; then
    say ''
    say 'Docker could not start the bridge. Scroll up for the'
    say 'error, or run this in the package folder to see more:'
    say "  $COMPOSE logs"
    exit 1
fi

health_body() {
    if command -v curl >/dev/null 2>&1; then
        curl -s --max-time 3 "http://localhost:$PORT/health" 2>/dev/null
    elif command -v wget >/dev/null 2>&1; then
        wget -q -T 3 -O - "http://localhost:$PORT/health" 2>/dev/null
    fi
}

say 'Waiting for the bridge to answer...'
healthy=''
tries=0
while [ $tries -lt 45 ]; do
    if health_body | grep -q '"ok" *: *true'; then healthy=1; break; fi
    tries=$((tries + 1))
    sleep 2
done
if [ -z "$healthy" ]; then
    say ''
    say 'The bridge started but did not answer its health check'
    say 'in time. Run this in the package folder to see why:'
    say "  $COMPOSE logs"
    exit 1
fi

# --- 4. Summary ---------------------------------------------------------------
LAN_IP=''
if [ "$(uname)" = 'Darwin' ]; then
    LAN_IP=$(ipconfig getifaddr en0 2>/dev/null || ipconfig getifaddr en1 2>/dev/null || true)
else
    LAN_IP=$(hostname -I 2>/dev/null | awk '{print $1}')
fi

say ''
say 'Done - your Yapbuster bridge is running.'
say ''
say 'Bridge addresses:'
say "  On this computer:  http://localhost:$PORT"
if [ -n "$LAN_IP" ]; then
    say "  On your home Wi-Fi (for your phone):  http://$LAN_IP:$PORT"
fi
if [ -n "$BRIDGE_KEY" ]; then
    say ''
    say 'Your bridge key (the app will ask for this):'
    say "  $BRIDGE_KEY"
fi
say ''
say 'Next steps:'
say '  1. To try the web version, open the bridge address'
say '     above in a browser and type the bridge key once.'
say '  2. In the Yapbuster iPhone app, open the Settings tab'
say '     and type the same address and the same bridge key.'
say ''
say 'The bridge keeps running in the background, and starts'
say 'again when this computer reboots (as long as Docker'
say 'starts). To stop it, run ./stop.sh'
