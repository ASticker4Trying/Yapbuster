# Yapbuster bridge — the free cloud version (no computer needed)

This guide sets up your own Yapbuster bridge on Cloudflare's free
tier. You do not need a computer. A phone or tablet with a web
browser is enough, and there is nothing to install.

## What this is

Yapbuster answers one question for any movie or show: does it have
audio description, where can you watch the described version, and
is there a described copy to download?

The app and the web version both get their answers from a small
helper program called the bridge. Most people run the bridge on
their own computer (that is the main Yapbuster guide). This cloud
version runs the same bridge on Cloudflare instead, so it is
always on, even when every device you own is asleep.

It is free. Cloudflare's free plan is far bigger than one person
needs for this: it allows 100,000 requests a day, and a busy day
of checking shows uses a few hundred at most. No card is asked
for.

One thing to know before you start: your bridge's address will be
on the public internet. Anyone who finds the address sees the AD
Scout web page, but they cannot get any answers from it without
your bridge key. So the key matters here: invent a long one, the
way you would for any password, and do not share it outside your
household.

## What you need

1. A free Cloudflare account (step 1 below).
2. A free TMDB API key (step 4 below). TMDB is the movie and TV
   database the bridge uses to identify titles.
3. A bridge key: a long password you invent yourself. You will
   type it into the Yapbuster app later, so keep it somewhere you
   can find it again.

## Step 1: Create a free Cloudflare account

1. Open cloudflare.com and choose Sign Up.
2. Enter your email and a password, and confirm the email if
   Cloudflare sends a confirmation message.
3. If Cloudflare asks you to add a website or pick a plan, you
   can skip it. You only need the account itself.

## Step 2: Put the bridge on Cloudflare

There are two ways. The deploy button is the easy one.

### The easy way: the deploy button

Open this link and sign in to Cloudflare if asked:

<!-- PUBLISH-TIME PLACEHOLDER: replace REPO-URL below with the real
     public repository address when the project is published. -->
https://deploy.workers.cloudflare.com/?url=REPO-URL

Cloudflare copies the Yapbuster project into your own GitHub
account (it will ask you to connect GitHub if you have not), reads
the setup file in the cloud folder, and builds the bridge for
you. When it finishes, it shows you your new Worker's page.

### The manual way: import the project

1. In the Cloudflare dashboard, open Workers and Pages.
2. Choose Create, then Import a repository.
3. Connect your GitHub account if asked, and pick the Yapbuster
   repository. (If you do not have the project on GitHub yet,
   open the deploy button link above instead — it copies the
   project for you first.)
4. When Cloudflare asks for the root directory, enter: cloud
5. Leave the other settings as they are and choose Deploy.
6. When the build finishes, Cloudflare shows your Worker's page.
   Your bridge address looks like this:
   yapbuster-bridge.your-account.workers.dev

Note: with the manual import, the build may complain about the KV
namespace the first time, because the setup file holds a
placeholder. That is expected — step 3 fixes it, and the bridge
also works without KV if you skip step 3.

## Step 3: Give the bridge its memory (KV) — recommended

The bridge remembers answers for about a day, so it does not
have to re-check its sources for every question. That memory
lives in a Cloudflare KV namespace.

1. In the Cloudflare dashboard, open Storage and Databases,
   then KV.
2. Choose Create Namespace. Name it anything, for example
   yapbuster-cache.
3. Open your bridge Worker (Workers and Pages, then its name).
4. Open Settings, then Bindings.
5. Choose Add, then KV Namespace.
6. For the variable name, enter exactly: AD_CACHE
7. Pick the namespace you just created, and save.
8. If Cloudflare asks you to deploy the change, do it.

If you skip this step, the bridge still works. It just re-checks
its sources more often, so some answers take a little longer.

## Step 4: Get a free TMDB API key

1. Open themoviedb.org and choose Join TMDB to make a free
   account. Confirm your email if asked.
2. Sign in, open your profile picture or initials, then
   Settings, then API.
3. Choose to request an API key, pick the Developer option, and
   accept the terms.
4. TMDB shows a short form (application name, address, and so
   on). Fill it in with your own details; for the summary you
   can write that it is for personal use with Yapbuster.
5. TMDB then shows two long values: an API Key and a longer
   Read Access Token. Either one works. Copy one of them — you
   will paste it in the next step.

## Step 5: Add the two secrets to your bridge

1. In the Cloudflare dashboard, open Workers and Pages, then
   your bridge Worker.
2. Open Settings, then Variables and Secrets.
3. Choose Add, then Secret.
4. Name it exactly: TMDB_KEY
   Paste the TMDB value you copied, and save.
5. Choose Add, then Secret again.
6. Name it exactly: BRIDGE_KEY
   Type the long password you invented, and save.
7. If Cloudflare offers a Deploy button after saving, choose it
   so the changes go live.

## Step 6: Open your bridge

1. Open your bridge address in any browser, for example:
   yapbuster-bridge.your-account.workers.dev
2. The Yapbuster web page loads. The first time, it asks for
   your bridge key. Type the BRIDGE_KEY password from step 5.
3. That is it. Search for a show, open it, and Yapbuster tells
   you where the described version lives.

To use the iPhone app instead: in the app, open Settings and
enter your bridge address (the full address, starting with
https://) and the same bridge key.

If the page instead says "setup is not finished" and names a
missing secret, that secret did not save or the last change was
not deployed. Go back to step 5, check the name is spelled
exactly TMDB_KEY or BRIDGE_KEY, save, and deploy.

## Honest unknowns

- Free-tier limits: for one person's use, they are plenty. The
  first time you open the Popular list, the bridge checks many
  shows one by one and can take up to a minute; after that it
  remembers the answers for a day.
- The Audio Description Project and Audio Vault are small
  community-run sites. They answer your bridge from Cloudflare's
  addresses, and it is possible that one day they throttle or
  block datacenter addresses like Cloudflare's. If lookups start
  coming back "unavailable" for everything, that is the likely
  reason — and the fix is the other version of the bridge, which
  runs on your own computer at home (see the main Yapbuster
  guide). Your app, watchlist, and watched list work with either
  version; only the address changes.

## Updating the bridge

If you used the deploy button or a GitHub import, Cloudflare
rebuilds your bridge whenever the Yapbuster project publishes a
new version to the copy in your GitHub account. To pull in the
newest version, open your GitHub copy of the project and choose
Sync Fork if GitHub offers it, and Cloudflare does the rest.

If you imported manually, you can also open Workers and Pages,
open your Worker, and use Deployments to redeploy at any time.

## Changing your bridge key

1. Open your Worker, then Settings, then Variables and Secrets.
2. Edit the BRIDGE_KEY secret and type the new password.
3. Deploy the change if asked.
4. Enter the new key in the Yapbuster app's Settings, and in the
   web version's Settings page in each browser you use. The old
   key stops working as soon as the change is deployed.

## What the bridge talks to

Only the sources it checks on your behalf: TMDB
(api.themoviedb.org), the Audio Description Project
(adp.acb.org), and Audio Vault (audiovault.net). If you filled
in the optional AIOStreams settings, it talks to your own
AIOStreams too. It sends nothing anywhere else, and it keeps no
record of what you search for beyond the day-long answer cache
described in step 3.
