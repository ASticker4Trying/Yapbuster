# Yapbuster

**Does this movie or show have audio description — and where can I watch it with AD?**

Yapbuster answers that question in one place. Think of it as hiring the narrator who talks during movies — on purpose, professionally, and only in your ear. Search any movie or TV show and you get a single verdict screen:

- **Streaming services** that carry it with audio description, from the Audio Description Project (maintained by the American Council of the Blind)
- **Audio Vault** download links, per season for shows, when a described copy exists there
- **Send it to your bridge** — with the bridge running on your own computer, a described copy can be downloaded there and kept in your in-app Library, ready to play or stream back to your phone
- **The best AD-tagged release** your own Stremio setup (AIOStreams) can find, when you connect one
- **Popular with audio description** and **Newly described** lists — what's most-watched with AD right now, and what gained description most recently
- **Browse by category** — every genre, two ways: all titles from TMDB, or only the ones confirmed to have audio description
- **More like this** on every title page, plus **Picked for you** and **New episodes** on the Home screen
- A **watchlist** that keeps an eye on titles for you, plus a **watched list** with a per-episode tracker for shows
- A **Best way to watch** ranking — tell Yapbuster which streaming services you have, and title pages put yours first, ahead of free services, Audio Vault, and Stremio
- **Regional availability** — pick a region (US, UK, Japan, Germany, Canada, Australia) and see where a title can be watched there, from TMDB. Availability only: TMDB can't confirm audio description in a region, so the AD verdict itself always comes from the US listings
- **New-season alerts** for shows you are partway through, and a **Recently viewed** history that keeps the last 20 verdicts on the phone, readable even when your bridge is off

Yapbuster was designed VoiceOver-first by a blind user, for blind users. Every screen is built to be read, not looked at.

## How it works

Yapbuster is two pieces:

1. **The app** — a native iOS app (the `app` folder) and a web version that runs in any browser.
2. **A small bridge server you run yourself** — it does the looking-up (TMDB for titles and episode lists, the Audio Description Project for AD listings, Audio Vault for described downloads) and answers the app. Your bridge, your keys, your data. Nothing is sent to the developer or anyone else.

You need a bridge because the AD sources don't offer an API the app can use directly. Running one is easier than it sounds — there are three ways, pick yours:

### Option A: Run the bridge on a computer you own (full features)

For a Windows, Mac, or Linux machine (a Raspberry Pi works too). One setup script does nearly everything: it checks Docker, creates your settings, invents your bridge key, and starts the bridge. This is the only option that can download Audio Vault files for you, because downloads have to land on a real computer's disk. Guide: [bridge/README.md](bridge/README.md)

### Option B: Run the bridge free in the cloud (no computer needed)

A Cloudflare Workers version of the bridge lives in [bridge/cloud](bridge/cloud/README.md). Free tier, no credit card, and the whole setup can be done from a phone browser. Search, verdicts, Browse, recommendations, Popular and Newly Described all work there. The one thing the cloud bridge cannot do is download Audio Vault files — there is no disk to keep them on — so the app will still tell you what the Vault has, but the download buttons belong to Option A.

### Option C: Use a bridge someone you trust already runs

The app only needs a bridge address and its key. If a friend, a blindness organization, or a community group runs a bridge and shares its key with you, just enter both in the app's Settings — or open their web version and type the key once. You don't need to run anything.

## Getting started

The full walkthrough — getting your free TMDB key, setting up the bridge, building the app with Codemagic's free tier, connecting everything, and using Yapbuster on Android — is in [TUTORIAL.md](TUTORIAL.md). No step assumes you have hosted anything before.

The short version: run a bridge (above), build the unsigned IPA from the `app` folder with the included Codemagic workflow and install it with your usual sideloading tool (AltStore, SideStore, iloader, or a signing service), then open Settings in the app and enter your bridge address and key.

The web version needs no install at all: open your bridge's address in any browser and enter your key once. On Android, "Add to Home Screen" in Chrome makes it feel like an app.

## Privacy

Your watchlist, your watched history, and your searches live on your own devices and your own bridge. The bridge talks only to TMDB, the Audio Description Project, and Audio Vault (plus your own AIOStreams, if you connect one). There are no accounts, no analytics, and no tracking in the app, the web version, or the bridge.

## Data sources and thanks

- [TMDB](https://www.themoviedb.org) — titles, seasons, episodes, popularity. This product uses the TMDB API but is not endorsed or certified by TMDB.
- [The Audio Description Project](https://adp.acb.org) — the AD listings, an American Council of the Blind project.
- [Audio Vault](https://audiovault.net) — described downloads.
- Optional: your own [AIOStreams](https://github.com/Viren070/AIOStreams) instance, for the "best release in your Stremio" check.

## License

Yapbuster is open source under the MIT License. Use it, fork it, improve it, share it.
