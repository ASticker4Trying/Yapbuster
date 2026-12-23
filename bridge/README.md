# Yapbuster Bridge

## What this is

Yapbuster is an iPhone app that answers one question for any
movie or show: does it have audio description, where can you
watch it with description, and is there a described version to
download?

The app gets its answers from this bridge: a small program you
run on your own computer. You run your own copy so your
searches stay yours, and so the app works even if somebody
else's computer is off. There is no shared server and no
account with us.

This guide walks you through setting it up, step by step.

## What you need

1. A computer that is switched on when you want to use the
app. A Windows PC, a Mac, a Linux machine, or a Raspberry Pi
all work. It does not need to be powerful.
2. A free TMDB API key. TMDB is the movie and TV database the
bridge uses to identify titles. The key is free; steps are
below.
3. Either Docker (recommended, easiest) or Node.js version 20
or newer.

## Get a free TMDB API key

1. Go to https://www.themoviedb.org and create a free account.
2. Once signed in, go to
https://www.themoviedb.org/settings/api
3. Click the link to request an API key, choose "Developer",
and accept the terms.
4. Fill in the short form. For "Application URL" you can write
that it is for personal use with the Yapbuster app.
5. You will get two keys. Copy the "API Key" (the short one,
32 characters). That is the one you need. The longer "API Read
Access Token" also works if you prefer it.

Keep the key private, like a password.

## The easy way: run the setup script

If Docker is installed (step 1 of the manual setup below
tells you how), one script does everything else for you.
You do not need to create or edit any files, and there is
no password to invent: the script makes the bridge key up
for you and shows it to you at the end.

- Windows: in the package folder, right-click "setup.ps1"
  and choose "Run with PowerShell". If Windows refuses and
  says running scripts is disabled, open PowerShell in the
  package folder instead and run this one line, which allows
  just this one run:

  powershell -ExecutionPolicy Bypass -File .\setup.ps1

- Mac or Linux: open a terminal in the package folder and
  run:

  ./setup.sh

Here is what the script does, in order:

1. Checks Docker is installed and running. If it is not, it
   stops and tells you exactly what to get and how to run
   the script again afterwards.
2. Asks for your TMDB API key. At that moment it opens the
   TMDB key page in your browser (see "Get a free TMDB API
   key" above if you do not have one yet). Paste the key in.
   The key itself is never shown on screen again.
3. Creates the settings file (".env") for you, with a random
   bridge key it generates itself.
4. Starts the bridge with Docker and waits until it answers
   its health check.
5. Prints the result: the bridge addresses (on this
   computer, and on your home Wi-Fi for your phone), the
   bridge key to type into the app, and the next steps.

If you run the script again later, it finds your existing
settings file and leaves it untouched — it just starts or
updates the bridge with the settings you already have.

There are two helper scripts too:

- "update" (update.ps1 / update.sh) fetches the newest
  package files if you got the package with git, rebuilds
  the bridge, and confirms it answers.
- "stop" (stop.ps1 / stop.sh) stops the bridge. Your
  settings and cache are kept.

If you would rather do it by hand, the manual steps are
next. They end in exactly the same place.

## Setup with Docker (by hand)

1. Install Docker.
   - Windows or Mac: install "Docker Desktop" from
     https://www.docker.com/products/docker-desktop and open
     it once so it finishes setting up.
   - Linux: install Docker Engine using the instructions for
     your distribution.
   - Raspberry Pi: Docker Engine works well.
2. Download this bridge package and put the folder somewhere
permanent, for example your Documents folder. Open a terminal
(or Command Prompt / PowerShell on Windows) in that folder.
3. Make your settings file. Copy the file named
".env.example" and name the copy ".env" (just ".env", nothing
before it).
   - Windows File Explorer note: if it insists on a name, name
     it ".env." and Windows will trim the last dot. Or, in the
     terminal, run: copy .env.example .env
   - Mac or Linux terminal: cp .env.example .env
4. Open ".env" in any text editor and fill in two values:
   - BRIDGE_KEY: invent a long random password of your own.
     You will type this same value into the app later.
   - TMDB_KEY: paste the TMDB API key from the steps above.
   Save the file.
5. Start the bridge. In the terminal, in the package folder,
run:

docker compose up -d --build

   The first run downloads and builds things; give it a
   minute.
6. Check it is alive. Open this address in a web browser on
the same computer:

http://localhost:5032/health

   You should see: {"ok":true}
   If you see that, your bridge is running. Leave Docker
   running; the bridge restarts itself if the computer
   reboots, as long as Docker starts.

## Setup without Docker (plain Node.js)

1. Install Node.js version 20 or newer from
https://nodejs.org
2. Put the package folder somewhere permanent and open a
terminal in it.
3. Create ".env" exactly as in step 3 and 4 above.
4. The server reads its settings from the environment, so
load the file first:
   - Mac or Linux: run: export $(cat .env | xargs)
   - Windows PowerShell: run each line of .env by hand like
     this: $env:BRIDGE_KEY="your key" and so on.
5. Start it with: node server.js
6. Check http://localhost:5032/health in a browser, as above.
7. Note: with this method you must start the server again
after a reboot yourself, or set it up as a service with your
system's tools.

## Tell the app where your bridge is

The app needs two things: your bridge's address, and your
bridge key (the one the setup script showed you, or the one
you put in ".env" yourself).

### On the same Wi-Fi (at home)

1. Find your computer's local network address.
   - Windows: open Command Prompt, run: ipconfig
     Look for "IPv4 Address", something like 192.168.1.50
   - Mac: System Settings, Wi-Fi, Details, look for
     "IP Address".
   - Linux: run: hostname -I
2. Your bridge address is that number with :5032 on the end,
for example: http://192.168.1.50:5032

### From anywhere (optional, with Tailscale)

If you want the app to work away from home, Tailscale is the
easy safe way. Install Tailscale (free for personal use) on
the computer running the bridge and on your iPhone, and sign
both into the same Tailscale account. Each device gets a
second address starting with 100. Use that address instead:
for example http://100.90.80.70:5032
Find it in the Tailscale app, or by running "tailscale ip -4"
on the computer. Do not open port 5032 on your home router;
Tailscale makes that unnecessary.

### In the app

1. Open Yapbuster and go to the Settings tab.
2. Type your bridge address (for example
http://192.168.1.50:5032).
3. Type your bridge key: the exact BRIDGE_KEY value from
your .env file.
4. Go to the Search tab and look something up. If you get
results, you are done.

## Web version (Android, desktop, any browser)

The bridge also serves a web version of Yapbuster, so you do
not need the iPhone app to use your bridge. It works in any
modern browser: Chrome on Android, Safari on iPhone, or a
desktop browser. This is the easy way to use Yapbuster on
Android.

1. Open your bridge address in the browser — the same address
you would put in the app, for example
http://192.168.1.50:5032
2. The first time, the page asks for your bridge key: the
BRIDGE_KEY value from your ".env" file. Type it once; the
browser remembers it on that device.

What works in the web version: searching, title pages with
the same three answers (audio description services, Audio
Vault downloads, and your Stremio if you set that up), the
popular-with-description lists, a watchlist, and watched
tracking down to individual episodes.

Your watchlist and watched list in the web version are
stored in that browser, on that device. They do not sync
with the iPhone app or with other browsers.

### Add it to your home screen

So it opens like an app:

- Android Chrome: open the bridge address, open the menu
  (three dots), and choose "Add to Home screen". On some
  phones it is called "Install app".
- iPhone Safari: open the bridge address, tap Share, then
  "Add to Home Screen".

### A sign-in link for your own household

You can put your key in the address, like this:

http://192.168.1.50:5032/#key=YOURKEY

Whoever opens that link in a browser is signed in without
typing the key. Only share that link inside your own
household, on your own home network: anyone who has the
link has your key. The page stores the key and removes it
from the address bar straight away.

### Honest limits of the web version

- It checks your watchlist when you open it. It cannot check
  in the background or send you alerts the way the iPhone
  app can.
- Because the lists live in the browser, clearing the
  browser's site data erases them. The bridge itself and
  its caches are not affected.

## The optional AIOStreams part

If you use Stremio with AIOStreams, the bridge can also tell
you the best stream in your own setup whose name marks it as
audio described. To turn it on, open ".env" and fill in the
three AIOSTREAMS lines (they are commented out with a # at
the start; remove the #). The UUID and token are the two
long values in your AIOStreams manifest address. If
AIOStreams runs somewhere other than this computer, change
AIOSTREAMS_BASE to its address. Then restart the bridge:
docker compose up -d

Without this, that one section of a title's page in the app
will just say it could not check your Stremio. Everything
else works the same.

## Updating

The easy way: run the update script — "update.ps1" on
Windows (right-click, "Run with PowerShell"), or
"./update.sh" on Mac or Linux. It fetches the newest
package files if you got the package with git, rebuilds
the bridge, and confirms it answers.

By hand, if you downloaded the package with git:
1. Open a terminal in the package folder.
2. Run: git pull
3. Run: docker compose up -d --build

If you downloaded a zip instead, download the new zip,
replace the files except your ".env" and the "data" folder,
then run: docker compose up -d --build

## Troubleshooting

The health page does not load.
- Make sure Docker Desktop is running (with Docker), or the
  node server is still running in its terminal (without).
- Make sure you are checking on the same computer the bridge
  runs on, and that nothing else already uses port 5032. If
  something does, change PORT in ".env" to another number,
  for example 5039, restart, and use that number everywhere
  (health page and app address).

The app says the bridge is not working, but the health page
loads on the computer.
- Check the address in the app's Settings: it should be the
  computer's network address (or Tailscale address), not
  "localhost". "localhost" on the phone means the phone
  itself.
- Check the phone and computer are on the same Wi-Fi (or
  both signed into Tailscale).
- Check the computer's firewall is not blocking the port.
  Docker Desktop usually asks once; allow it.

The app says "Bad bridge key" or searches return a 401
error.
- The key in the app must match BRIDGE_KEY in ".env"
  exactly, letter for letter, no spaces at the ends. Fix
  whichever one is wrong; if you change ".env", restart the
  bridge.

Searches fail or say the TMDB key is not configured.
- Check TMDB_KEY in ".env" is the key from your TMDB
  settings page, complete, with no quotes around it.
- Restart the bridge after any ".env" change:
  docker compose down, then docker compose up -d
  (or stop and restart node server.js).

A title says audio description "could not be checked".
- That source (the Audio Description Project or Audio Vault)
  may be down or slow right now. Try again later; the bridge
  never guesses. Results it did get are cached for a day, so
  popular titles answer fast.

## Privacy

Your bridge talks only to three outside services:
themoviedb.org (title information), acb.org (the Audio
Description Project's listings), and audiovault.net
(described downloads). If you turned on AIOStreams, it also
talks to your own AIOStreams. Nothing about your searches is
sent to the app's author or to anyone else, and there is no
analytics or tracking in the bridge. Your TMDB key and bridge
key live only in your ".env" file, on your computer.

## What is in the data folder

The bridge keeps its memory in the "data" folder next to
it: small cache files, so repeat lookups are fast and it is
gentle with the listing sites, and — in the "vault"
subfolder — the Audio Vault downloads you send it from the
app. You can delete the cache files any time; they rebuild
themselves. Deleting the "vault" subfolder deletes your
downloaded library. Do not share your ".env" file with
anyone: it holds your keys.
