Yapbuster — the complete setup guide
====================================

This guide takes you from nothing to watching described movies
and shows with Yapbuster. It assumes you have never hosted
anything before. Every step is written out in words; nothing
depends on looking at a picture.

Contents
--------

1. What Yapbuster is, and how the pieces fit
2. What you need before you start
3. Get your free TMDB API key
4. Set up the bridge on Windows
5. Set up the bridge on a Mac or Linux computer
6. The cloud bridge (no computer needed) — and what it can't do
7. Write down your bridge address and bridge key
8. Build and install the iPhone app
9. Connect the app to your bridge
10. Audio Vault: sign in inside the app, then download
11. Android and other phones: the web version
12. Watching away from home (Tailscale)
13. Troubleshooting
14. Updating the bridge and the app


1. What Yapbuster is, and how the pieces fit
--------------------------------------------

Yapbuster answers one question for any movie or show: does it
have audio description (a narrator who describes the action
during the gaps in dialogue), and where can you watch or
download it with that description?

It has two pieces:

* The app. This is what you touch: the iPhone app, or the web
  version in a browser. It holds your watchlist, your watched
  list, and your settings.

* The bridge. A small program that does the looking-up. When
  the app wants a verdict on a title, it asks your bridge.
  The bridge checks TMDB (the movie and TV database) for the
  title's identity and episode lists, the Audio Description
  Project for which streaming services carry it with audio
  description, and Audio Vault for downloadable described
  copies. Then it answers the app.

Why a bridge at all? Those sources don't offer the app a
direct way in, and one of them — Audio Vault downloads —
needs a real computer to fetch files and keep them. So the
bridge runs on a computer you own, or free in the cloud. Your
bridge, your keys, your data: nothing about your searches is
sent to the app's author or to anyone else.

Words used in this guide:

* Bridge key: a password the setup invents for you. The app
  must send it with every question, so strangers can't use
  your bridge. You will type it into the app once.
* Bridge address: where your bridge lives, like
  http://192.168.1.50:5032 — a set of numbers, a colon, and
  the port number 5032.


2. What you need before you start
----------------------------------

* A free TMDB API key. Section 3 walks you through getting
  one. It takes about five minutes.
* A free Audio Vault account, from audiovault.net. You only
  need this if you want to download described copies; the
  verdicts work without it. You sign in inside the app
  (section 10), so just have your username and password
  ready.
* A place for the bridge to live. Either:
  - a Windows, Mac, or Linux computer that is switched on
    while you watch (an old laptop or a Raspberry Pi is
    fine). This is the full-feature bridge: it can also
    download Audio Vault files for you. Or:
  - the free cloud bridge on Cloudflare (section 6). No
    computer needed, and it does everything except
    downloading Audio Vault files — there is no disk in
    the cloud to keep them on.
* A way to put the iPhone app on your phone. The app is not
  in the App Store; you build it once with a free online
  service and install the result with a sideloading tool.
  Section 8 covers it. If that sounds like a lot, the web
  version (section 11) needs no install at all and works
  on any phone, including Android.


3. Get your free TMDB API key
-----------------------------

TMDB is the database the bridge uses to identify titles.
Its key is free for personal use.

1. In a browser, go to themoviedb.org and choose Sign Up.
   Create your free account and confirm it from the email
   they send you.
2. Sign in, then open this address:
   https://www.themoviedb.org/settings/api
3. If TMDB asks you to request an API key, accept the
   Developer option and fill in the short form: your name,
   and a sentence like "Personal use: looking up movies
   and shows for my own audio-description app."
4. The page then shows your keys. There are two forms and
   either one works with Yapbuster:
   - the "API Key" — 32 letters and digits, or
   - the "API Read Access Token" — a much longer string.
5. Copy one of them and keep it somewhere safe for the
   next section. Treat it like a password.

Good news: if you use the setup script in section 4 or 5,
it opens this page for you at the right moment and asks you
to paste the key in. You can even do this whole section
during setup. Getting it first just makes setup quicker.


4. Set up the bridge on Windows
-------------------------------

You need Docker Desktop, the free program the bridge runs
inside. If you don't have it: download "Docker Desktop"
from docker.com, install it, open it once from the Start
menu, and wait until it says it is running.

Then:

1. Open the Yapbuster package folder — the one containing
   the "bridge" folder. Open the "bridge" folder itself.
2. Right-click the file "setup.ps1" and choose "Run with
   PowerShell".
   If Windows refuses and says running scripts is
   disabled, open PowerShell in that folder instead (in
   File Explorer, click the address bar, type powershell,
   and press Enter), then run this one line:
   powershell -ExecutionPolicy Bypass -File .\setup.ps1
3. The script checks Docker, then asks for your TMDB key.
   At that moment it opens the TMDB key page in your
   browser. Paste your key (from section 3) into the
   PowerShell window and press Enter. The key is not
   shown on screen again.
4. The script creates its settings file, invents your
   bridge key for you, starts the bridge, and waits until
   the bridge answers its health check. The first start
   can take a minute.
5. At the end it prints three things. Section 7 tells you
   what to do with them — for now, leave the window open
   or copy them somewhere safe:
   - the bridge address on this computer,
   - the bridge address on your home Wi-Fi (this is the
     one your phone needs), and
   - your bridge key.

The bridge keeps running in the background after you close
the window, and starts again when the computer reboots (as
long as Docker starts). To stop it on purpose, run
"stop.ps1" in the same folder.


5. Set up the bridge on a Mac or Linux computer
------------------------------------------------

You need Docker. On a Mac, install "Docker Desktop" from
docker.com, open it once, and wait until it is running. On
Linux, install Docker Engine using the instructions for
your distribution, and start it.

Then:

1. Open a terminal in the "bridge" folder of the Yapbuster
   package.
2. Run: ./setup.sh
3. The script checks Docker, then asks for your TMDB key.
   At that moment it tries to open the TMDB key page in
   your browser. Paste your key (from section 3) and press
   Enter. What you type stays hidden.
4. The script creates its settings file, invents your
   bridge key, starts the bridge, and waits until it
   answers its health check. The first start can take a
   minute.
5. At the end it prints your bridge addresses and your
   bridge key. Section 7 tells you what to do with them.

The bridge keeps running in the background and restarts
with the computer (as long as Docker starts). To stop it
on purpose, run ./stop.sh in the same folder.


6. The cloud bridge (no computer needed) — and what it can't do
---------------------------------------------------------------

Instead of a computer, the bridge can run free on
Cloudflare, a company that hosts small programs. There is
a full guide in the package at bridge/cloud/README.md;
the short version:

1. Create a free Cloudflare account at cloudflare.com.
   No credit card is needed.
2. Put the bridge on Cloudflare, either with the deploy
   button in that guide or by importing the project from
   your own copy of the Yapbuster files.
3. Recommended: give the bridge its memory. In the
   Cloudflare dashboard, create a KV namespace (Storage
   and Databases, then KV) and bind it to the Worker as
   AD_CACHE, following the guide. Without it the bridge
   still works; it just re-checks its sources more often.
4. Get your free TMDB key (section 3).
5. In the Cloudflare dashboard, open your Worker, then
   Settings, then Variables and Secrets. Add two secrets:
   - BRIDGE_KEY — a long password you invent yourself.
     This is the key you will type into the app.
   - TMDB_KEY — your TMDB key.
   Then redeploy the Worker if it doesn't update on its
   own.
6. Open your bridge address — it looks like
   https://yapbuster-bridge.your-account.workers.dev —
   and you should see the Yapbuster web page. If instead
   you see a "setup is not finished" page, it names the
   missing secret; go back to step 5.

What the cloud bridge can't do: download Audio Vault
files. Downloads need a disk to land on and a computer to
fetch them, and a cloud Worker has neither. With a cloud
bridge, the app still tells you exactly what Audio Vault
has for a title — it just can't fetch the files. For
downloads, run the computer bridge from section 4 or 5.
You can even use both: cloud for everyday verdicts, and
the computer bridge when you want to download. Only the
address in the app changes.

One honest warning from experience: the Audio Description
Project and Audio Vault are small community-run sites, and
they may one day throttle requests coming from cloud
addresses. If every lookup starts coming back
"unavailable", that is the likely reason, and the fix is
the computer bridge.


7. Write down your bridge address and bridge key
-------------------------------------------------

However you set the bridge up, you end with two things:

* Your bridge address. For the computer bridge, use the
  "home Wi-Fi" address the setup printed (like
  http://192.168.1.50:5032) — the "on this computer"
  address only works on the computer itself. For the
  cloud bridge, it's your workers.dev address.
* Your bridge key. The setup script invented it and
  printed it at the end; cloud users invented their own
  in step 5 above. It also lives in the bridge folder's
  ".env" file (computer bridge) if you ever lose it.

Save both somewhere you can find them again — a note in
your password manager is ideal. Anyone with both can use
your bridge, so treat the key like a password.


8. Build and install the iPhone app
------------------------------------

The app is open source and not in the App Store, so you
build it once and install the result yourself. The
package's "app" folder contains everything needed,
including a ready-made build recipe for Codemagic, a free
online build service. You do not need a Mac for this
route.

Route 1: Codemagic (no Mac needed)

1. Put the Yapbuster files in a GitHub repository of your
   own: either fork the Yapbuster project on GitHub, or
   create a free GitHub account, make a new repository,
   and upload the package's contents (the "app" folder's
   files must be in the repository — the build recipe,
   codemagic.yaml, sits at the top of that folder).
2. Go to codemagic.io and sign in with your GitHub
   account (free plan is enough).
3. Choose "Add application" and pick your repository.
   Codemagic reads the included codemagic.yaml itself.
4. Start a new build with the workflow named "Build
   Yapbuster IPA (unsigned)". It takes a few minutes.
5. When the build finishes, download the artifact named
   "Yapbuster.ipa" from the build's page.
6. The IPA is unsigned — that is normal. Install it with
   your usual sideloading tool, which signs it for your
   phone: AltStore or SideStore (free, uses your Apple
   account, apps need a refresh every 7 days), a paid
   signing service, or iloader on a computer. Follow your
   tool's own instructions for adding an IPA file.

Route 2: Xcode (if you have a Mac)

1. Install Xcode from the App Store, and XcodeGen (in a
   terminal: brew install xcodegen).
2. In the "app" folder, run: xcodegen generate
3. Open ADScout.xcodeproj in Xcode, plug in your iPhone,
   choose your own development team in the project
   settings, and run it on your phone. (The project and
   scheme keep the internal name ADScout; the app on your
   phone is Yapbuster.)

Whichever route you used: reinstalling a newer Yapbuster
build over the old one keeps your watchlist, watched
list, and settings, as long as it is installed the same
way with the same signing.


9. Connect the app to your bridge
----------------------------------

1. Open Yapbuster and go to the Settings tab.
2. In the "Bridge address" field, type your bridge
   address from section 7 — for example
   http://192.168.1.50:5032, or your cloud address.
3. In the "Bridge key" field, type your bridge key,
   exactly as printed (or as you invented it, for the
   cloud bridge).
4. Tap "Test connection". If it says "Connected — the
   bridge answered", you are done.
5. If it says it couldn't reach the bridge, work through
   section 13 — the usual causes are the computer being
   off or asleep, a mistyped address or key, or the
   phone being on a different network.

A good first check: go to the Search tab and look up a
movie you know. The verdict screen should name the
services that carry it with audio description, and what
Audio Vault has for it.


10. Audio Vault: sign in inside the app, then download
-------------------------------------------------------

Audio Vault (audiovault.net) is a community library of
described movies and shows. Browsing what it has is free
and needs no account; downloading needs a free account,
and the downloads live behind its sign-in.

Downloads need the computer bridge (sections 4 or 5) —
the cloud bridge can't fetch files. Here is the flow:

1. Create your free account at audiovault.net in any
   browser, and keep your username and password handy.
2. In Yapbuster, search for a title and open it. If Audio
   Vault has it, the title page lists the described
   versions (for a show, one per season).
3. Tap a version's download. The first time, the app
   opens its built-in Audio Vault browser and asks you
   to sign in to Audio Vault there. Sign in with your
   account. The download then starts again on its own —
   you don't need to tap anything else.
4. What happens next: the app hands the download to your
   bridge, passing along your sign-in session so the
   bridge can fetch the file. The bridge downloads it
   (seasons arrive as one big ZIP file), unpacks the
   audio, and files it in your Library.
5. Watch progress in the app's Library tab: each download
   is a job, and finished titles appear in the Library,
   grouped by show and season. From there you can play
   an episode on the phone — streamed from your bridge,
   or downloaded to the phone — and delete episodes or
   whole titles to free up space.
6. Sessions expire. If a download job later reports that
   the Vault sent a login page, the sign-in has run out:
   use the job's sign-in-and-try-again option (or start
   any download again) and sign in once more in the
   in-app browser. Your library is untouched.

Your Audio Vault password is never sent to the bridge —
only the session from the in-app browser, and only when
you start a download.


11. Android and other phones: the web version
----------------------------------------------

The bridge also serves a web version of Yapbuster, so
Android phones — and any other browser — can use your
bridge without the iPhone app.

1. On the phone, open Chrome and go to your bridge
   address (section 7). For the computer bridge, the
   phone must be on the same home Wi-Fi, or use your
   Tailscale address (section 12). The cloud bridge's
   address works from anywhere.
2. The first time, the page asks for your bridge key.
   Type it once; the browser remembers it on that phone.
3. TalkBack notes: the web version is built to be read,
   with labelled buttons and headings you can jump
   between. Searching, title verdicts, the
   popular-with-description lists, a watchlist, and
   episode-by-episode watched tracking all work. One
   difference from the app: your web watchlist and
   watched list live in that browser on that phone.
   They don't sync with the iPhone app, and clearing
   the browser's site data erases them.
4. To make it feel like an app: with the page open, open
   Chrome's menu (the three dots) and choose "Add to
   Home screen" (on some phones it says "Install app").
   Yapbuster then gets its own icon and opens full
   screen. (On an iPhone, the same trick works in
   Safari: Share, then "Add to Home Screen".)


12. Watching away from home (Tailscale)
----------------------------------------

At home, your phone reaches the computer bridge over
your Wi-Fi. Away from home it can't — unless you add
Tailscale, a free app that gives your devices a private
address that works from anywhere, without opening your
router to the internet.

1. Install Tailscale (free for personal use) on the
   computer running the bridge, and on your phone.
2. Sign both into the same Tailscale account.
3. Find the computer's Tailscale address: in the
   Tailscale app on the computer, or by running
   "tailscale ip -4" on it. It starts with 100., like
   100.90.80.70.
4. In the Yapbuster app's Settings, change the bridge
   address to that address with :5032 on the end:
   http://100.90.80.70:5032. The bridge key stays the
   same.
5. That's it — the app now works from anywhere your
   phone has internet, as long as the computer is on.

Do not forward port 5032 on your home router instead;
Tailscale makes that unnecessary and much safer.


13. Troubleshooting
--------------------

"The app says it can't reach the bridge" / bridge errors
on every screen. In order of likelihood:
- The computer running the bridge is off, asleep, or
  Docker isn't running. Wake it, open Docker Desktop,
  and give it a minute.
- The address is wrong. Check it character by character
  against section 7 — it needs the http:// at the front
  and :5032 at the end (unless your setup uses a
  different port, or it's your cloud address).
- The key is wrong. It must match the bridge's key
  exactly — no spaces at the ends.
- The phone is on a different network. On home Wi-Fi
  addresses, the phone must be on that same Wi-Fi (not
  mobile data with Wi-Fi assist dropping it, and not a
  guest network). Away from home, use the Tailscale
  address (section 12) or the cloud bridge.
- Then use "Test connection" in Settings to confirm.

A title is missing from Audio Vault, though you're sure
it exists. The bridge's matching is forgiving about
accents, "The", spelled-out numbers, and US/UK editions,
but the Vault is a community library: the copy may be
listed under a different title, may be a text-to-speech
version only, or may genuinely not be there. The app
shows what the bridge found; a "none" answer is
re-checked after ten minutes, so a just-added listing
turns up on its own.

Browse or Home sections (Popular, Newly Described,
Picked for you) are empty or erroring while search
works. Your bridge is older than your app: those
sections need the current bridge. Update it (section
14) and try again. On a cold start they can also take
up to a minute the first time — the bridge is checking
many titles one by one — and are instant after that.

Downloads fail with "the Vault sent a login page". Your
Audio Vault sign-in has expired. Sign in again in the
app's Audio Vault browser (section 10, step 6).

Everything comes back "unavailable" on the cloud
bridge. The listing sites may be throttling cloud
addresses (section 6). The computer bridge is the fix.

The bridge won't start, or setup failed. In the bridge
folder, run "docker compose logs" to read what Docker
says; the usual cause is Docker not running yet, or
another program already using port 5032.


14. Updating the bridge and the app
------------------------------------

Updating the bridge (computer version):
1. In the bridge folder, run the update script —
   Windows: right-click "update.ps1" and "Run with
   PowerShell". Mac or Linux: ./update.sh
2. It fetches the newest package files (if you got the
   package with git), rebuilds the bridge, and confirms
   it answers its health check. Your settings, caches,
   and downloaded library are kept.

Updating the cloud bridge: redeploy the Worker from the
newest files, following the cloud guide
(bridge/cloud/README.md). Your secrets and KV memory
stay as they are.

Updating the app: build the new version the same way as
section 8 and install it over the old one with the same
sideloading tool and signing. Your watchlist, watched
list, and settings carry over.

That's everything. Enjoy the movies — and the talking.
