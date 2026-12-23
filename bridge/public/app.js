'use strict';
/* Yapbuster web UI. Vanilla JS, no build step. Talks to the
   bridge on the same origin; the bridge key lives in
   localStorage and goes out as the X-Bridge-Key header.
   Watchlist and watched state live in localStorage too —
   this browser, this device only. */

const KEY_STORAGE = 'yapbuster.bridgeKey';
const STATE_STORAGE = 'yapbuster.state.v1';

const main = document.getElementById('main');
const announcer = document.getElementById('announcer');

let viewToken = 0; // drops stale async renders after navigation
let checkingWatchlist = false;

// ---------- small helpers ----------
function esc(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) => ({
    '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;',
  }[c]));
}
function announce(msg) {
  announcer.textContent = '';
  setTimeout(() => { announcer.textContent = msg; }, 60);
}
function focusH1() {
  const h = main.querySelector('h1');
  if (h) {
    h.setAttribute('tabindex', '-1');
    h.focus({ preventScroll: true });
  }
  window.scrollTo(0, 0);
}
function setNav(name) {
  document.querySelectorAll('nav a[data-nav]').forEach((a) => {
    if (a.dataset.nav === name) a.setAttribute('aria-current', 'page');
    else a.removeAttribute('aria-current');
  });
}
function titleKey(type, tmdbId) { return type + ':' + tmdbId; }
function fmtDate(iso) {
  const d = new Date(iso);
  return Number.isNaN(d.getTime()) ? '' : d.toLocaleDateString(undefined, { year: 'numeric', month: 'long', day: 'numeric' });
}
function todayIso() { return new Date().toISOString(); }

// ---------- bridge key ----------
function getKey() {
  try { return localStorage.getItem(KEY_STORAGE) || ''; } catch { return ''; }
}
function setStoredKey(k) {
  try { localStorage.setItem(KEY_STORAGE, k); } catch { /* private mode etc. */ }
}
function clearStoredKey() {
  try { localStorage.removeItem(KEY_STORAGE); } catch { /* ignore */ }
}

// ---------- persistent state ----------
function defaultState() {
  return { watchlist: {}, watched: {}, hits: [], lastCheckAll: 0 };
}
function loadState() {
  try {
    const raw = localStorage.getItem(STATE_STORAGE);
    if (!raw) return defaultState();
    const s = JSON.parse(raw);
    if (!s || typeof s !== 'object') return defaultState();
    return {
      watchlist: s.watchlist && typeof s.watchlist === 'object' ? s.watchlist : {},
      watched: s.watched && typeof s.watched === 'object' ? s.watched : {},
      hits: Array.isArray(s.hits) ? s.hits : [],
      lastCheckAll: typeof s.lastCheckAll === 'number' ? s.lastCheckAll : 0,
    };
  } catch { return defaultState(); }
}
function saveState() {
  try { localStorage.setItem(STATE_STORAGE, JSON.stringify(state)); } catch { /* ignore */ }
}
let state = loadState();

// ---------- API ----------
async function api(pathQ) {
  let r;
  try {
    r = await fetch(pathQ, { headers: { 'X-Bridge-Key': getKey() } });
  } catch {
    throw new Error('Could not reach the bridge. Check that it is running and that this device is on the same network.');
  }
  if (r.status === 401) {
    const e = new Error('The bridge did not accept the saved bridge key.');
    e.code = 401;
    throw e;
  }
  let j = null;
  try { j = await r.json(); } catch { /* non-JSON */ }
  if (!r.ok) throw new Error((j && j.error) || ('Bridge returned ' + r.status));
  return j;
}
function errorHtml(e) {
  let extra = '';
  if (e && e.code === 401) {
    extra = ' <a href="#/settings">Check the key in Settings</a>, or enter it again below.';
  }
  return '<p class="error" role="alert">' + esc(e.message || 'Something went wrong.') + extra + '</p>';
}

// ---------- verdict text ----------
function adpLine(v) {
  if (!v || !v.adp) return 'Audio description: could not be checked.';
  if (v.adp.status === 'found') return 'Audio description on: ' + (v.adp.services || []).join(', ') + '.';
  if (v.adp.status === 'none') return 'No audio description found in the Audio Description Project listings.';
  return 'Audio description: could not be checked.';
}
function vaultLine(v) {
  if (!v || !v.vault) return 'Audio Vault: could not be checked.';
  if (v.vault.status === 'found') return 'Audio Vault: ' + (v.vault.versions || []).length + ' described version(s).';
  if (v.vault.status === 'none') return 'Audio Vault: no described version.';
  return 'Audio Vault: could not be checked.';
}
function verdictSummary(v) { return adpLine(v) + ' ' + vaultLine(v); }

// ---------- watchlist diffing (same idea as the iOS app) ----------
function diffVerdicts(oldV, newV) {
  const hits = [];
  if (!newV) return hits;
  const oldAdp = oldV && oldV.adp ? oldV.adp : null;
  const newAdp = newV.adp || null;
  if (newAdp && newAdp.status === 'found') {
    if (!oldAdp || oldAdp.status !== 'found') {
      hits.push('Audio description is now available on ' + (newAdp.services || []).join(', ') + '.');
    } else {
      const added = (newAdp.services || []).filter((s) => !(oldAdp.services || []).includes(s));
      if (added.length) hits.push('Audio description added on ' + added.join(', ') + '.');
    }
  }
  const oldVault = oldV && oldV.vault ? oldV.vault : null;
  const newVault = newV.vault || null;
  if (newVault && newVault.status === 'found') {
    if (!oldVault || oldVault.status !== 'found') {
      hits.push('A described version is now on Audio Vault.');
    } else if ((newVault.versions || []).length > (oldVault.versions || []).length) {
      const n = newVault.versions.length - oldVault.versions.length;
      hits.push(n + ' new described version' + (n === 1 ? '' : 's') + ' on Audio Vault.');
    }
  }
  const oldSt = oldV && oldV.stremio ? oldV.stremio : null;
  const newSt = newV.stremio || null;
  if (newSt && newSt.status === 'found' && (!oldSt || oldSt.status !== 'found')) {
    hits.push('An AD-tagged stream has appeared in your Stremio: ' + (newSt.bestName || 'unnamed release') + '.');
  }
  return hits;
}

async function refreshWatchlist() {
  if (checkingWatchlist) return 0;
  const keys = Object.keys(state.watchlist);
  if (!keys.length || !getKey()) return 0;
  checkingWatchlist = true;
  let added = 0;
  try {
    for (const k of keys) {
      const entry = state.watchlist[k];
      if (!entry) continue;
      let fresh = null;
      try {
        fresh = await api('/adscout/title?tmdbId=' + entry.tmdbId + '&type=' + entry.type);
      } catch { continue; } // leave the stored verdict alone on failure
      const changes = diffVerdicts(entry.verdict, fresh);
      for (const text of changes) {
        state.hits.push({
          id: k + '|' + Date.now() + '|' + Math.random().toString(36).slice(2, 7),
          entryKey: k, title: entry.title, text, at: Date.now(),
        });
        added++;
      }
      entry.verdict = fresh;
      entry.lastChecked = Date.now();
    }
    state.lastCheckAll = Date.now();
    saveState();
  } finally {
    checkingWatchlist = false;
  }
  return added;
}

// ---------- watched helpers ----------
function ensureWatchedShow(ref) {
  const k = titleKey(ref.type, ref.tmdbId);
  if (!state.watched[k]) {
    state.watched[k] = {
      tmdbId: ref.tmdbId, type: ref.type, title: ref.title, year: ref.year ?? null,
      seasons: {},
    };
  }
  return state.watched[k];
}
function seasonState(entry, n) {
  if (!entry || !entry.seasons) return null;
  return entry.seasons[String(n)] || null;
}
function watchedEpisodeCount(ss) {
  if (!ss) return 0;
  return Object.keys(ss.episodes || {}).length;
}
function isSeasonComplete(ss) {
  if (!ss) return false;
  if (ss.markedComplete) return true;
  const total = ss.episodeCount || 0;
  return total > 0 && watchedEpisodeCount(ss) >= total;
}
function seasonProgressText(entry, n) {
  const ss = seasonState(entry, n);
  if (!ss) return 'Not started.';
  if (ss.markedComplete) return 'Season watched.';
  const c = watchedEpisodeCount(ss);
  const total = ss.episodeCount || 0;
  if (total > 0) {
    if (c >= total) return 'Season watched (' + total + ' of ' + total + ' episodes).';
    return c + ' of ' + total + ' episodes watched.';
  }
  return c + (c === 1 ? ' episode' : ' episodes') + ' watched.';
}
function dropFromWatchlist(k) {
  if (state.watchlist[k]) delete state.watchlist[k];
  state.hits = state.hits.filter((h) => h.entryKey !== k);
}
function pruneShowEntry(k) {
  const e = state.watched[k];
  if (e && e.type === 'tv' && Object.keys(e.seasons || {}).length === 0) delete state.watched[k];
}

// ---------- router ----------
function parseHash() {
  const h = location.hash || '#/';
  if (h.startsWith('#key=')) return { name: 'keylink', value: decodeURIComponent(h.slice(5)) };
  if (!h.startsWith('#/')) return null; // e.g. the skip link's #main
  const parts = h.slice(2).split('/').filter((p) => p !== '');
  if (parts.length === 0) return { name: 'home' };
  if (parts[0] === 'search') return { name: 'search' };
  if (parts[0] === 'title' && parts.length === 3 && (parts[1] === 'movie' || parts[1] === 'tv')) {
    const id = parseInt(parts[2], 10);
    if (Number.isFinite(id)) return { name: 'title', type: parts[1], tmdbId: id };
  }
  if (parts[0] === 'watchlist') return { name: 'watchlist' };
  if (parts[0] === 'watched') return { name: 'watched' };
  if (parts[0] === 'settings') return { name: 'settings' };
  return { name: 'home' };
}

function render() {
  const route = parseHash();
  if (!route) return;
  if (route.name === 'keylink') {
    if (route.value) setStoredKey(route.value);
    history.replaceState(null, '', '#/');
    announce('Bridge key saved from the link.');
    render();
    return;
  }
  viewToken++;
  if (!getKey()) { renderKeyForm(); return; }
  if (route.name === 'home') renderHome();
  else if (route.name === 'search') renderSearch();
  else if (route.name === 'title') renderTitle(route.type, route.tmdbId);
  else if (route.name === 'watchlist') renderWatchlist();
  else if (route.name === 'watched') renderWatched();
  else if (route.name === 'settings') renderSettings();
  else renderHome();
}

// ---------- key form (first run, or after the key is removed) ----------
function renderKeyForm() {
  setNav('');
  document.title = 'Welcome · Yapbuster';
  main.innerHTML =
    '<h1>Welcome to Yapbuster</h1>' +
    '<p>This page talks to your own Yapbuster bridge. To use it, ' +
    'enter your bridge key once: the BRIDGE_KEY value from the ' +
    'bridge\u2019s .env file. The key is stored in this browser ' +
    'only, on this device.</p>' +
    '<form id="key-form">' +
    '<div class="field">' +
    '<label for="key-input">Bridge key</label>' +
    '<input type="password" id="key-input" name="key" autocomplete="off" required>' +
    '<p class="hint">Not sure what this is? Whoever set up the bridge ' +
    'chose the key when they created the .env file.</p>' +
    '</div>' +
    '<button type="submit" class="primary">Save key and start</button>' +
    '</form>';
  focusH1();
  announce('Welcome to Yapbuster. Enter your bridge key to start.');
}

// ---------- home ----------
let popularCache = null; // per page-load, { movies, shows }

async function renderHome() {
  setNav('home');
  document.title = 'Home · Yapbuster';
  const token = viewToken;
  const watchCount = Object.keys(state.watchlist).length;
  main.innerHTML =
    '<h1>Yapbuster</h1>' +
    '<p>Find out whether a movie or show has audio description, ' +
    'where to watch it with description, and whether a described ' +
    'version can be downloaded.</p>' +
    '<p><a href="#/search">Search for a title</a></p>' +
    '<div id="home-hits"></div>' +
    '<section aria-labelledby="pop-h"><h2 id="pop-h">Popular with audio description</h2>' +
    '<div id="home-popular"><p>Loading the popular lists\u2026</p></div></section>' +
    '<section aria-labelledby="lists-h"><h2 id="lists-h">Your lists</h2>' +
    '<ul class="plain">' +
    '<li><a href="#/watchlist">Watchlist</a> (' + watchCount + ')</li>' +
    '<li><a href="#/watched">Watched</a> (' + Object.keys(state.watched).length + ')</li>' +
    '</ul></section>';
  focusH1();
  drawHomeHits();
  announce('Yapbuster home.');

  // Watchlist check on open (throttled to once per 10 minutes),
  // then show any new hits.
  const stale = Date.now() - (state.lastCheckAll || 0) > 10 * 60e3;
  if (watchCount && stale) {
    const before = state.hits.length;
    refreshWatchlist().then(() => {
      if (token !== viewToken) return;
      drawHomeHits();
      if (state.hits.length > before) {
        announce('Your watchlist has ' + (state.hits.length - before) + ' new update(s).');
      }
    });
  }

  try {
    if (!popularCache) popularCache = await api('/adscout/popular');
    if (token !== viewToken) return;
    const el = document.getElementById('home-popular');
    if (el) el.innerHTML = popularHtml(popularCache);
    const total = (popularCache.movies || []).length + (popularCache.shows || []).length;
    if (total) announce('Popular with audio description loaded: ' + total + ' titles.');
  } catch (e) {
    if (token !== viewToken) return;
    const el = document.getElementById('home-popular');
    if (el) el.innerHTML = errorHtml(e);
  }
}

function drawHomeHits() {
  const el = document.getElementById('home-hits');
  if (!el) return;
  if (!state.hits.length) { el.innerHTML = ''; return; }
  el.innerHTML =
    '<section aria-labelledby="hits-h"><h2 id="hits-h">New for your watchlist</h2>' +
    '<ul class="cards">' +
    state.hits.map((h) =>
      '<li><span class="item-title">' + esc(h.title) + '</span><br>' + esc(h.text) +
      ' <button type="button" class="quiet" data-action="dismiss-hit" data-id="' + esc(h.id) + '">Dismiss</button></li>'
    ).join('') +
    '</ul></section>';
}

function popularHtml(pop) {
  const list = (items, type, label) => {
    if (!items || !items.length) return '<h3>' + label + '</h3><p>Nothing to show right now.</p>';
    return '<h3>' + label + '</h3><ul class="cards">' + items.map((it) =>
      '<li><a class="item-title" href="#/title/' + type + '/' + it.tmdbId + '">' +
      esc(it.title) + (it.year ? ' (' + it.year + ')' : '') + '</a><br>' +
      '<span class="item-meta">AD on: ' + esc((it.services || []).join(', ')) + '</span></li>'
    ).join('') + '</ul>';
  };
  return list(pop.movies, 'movie', 'Movies') + list(pop.shows, 'tv', 'Shows');
}

// ---------- search ----------
let searchUi = { q: '', results: null, error: null };

function renderSearch() {
  setNav('search');
  document.title = 'Search · Yapbuster';
  let resultsHtml = '';
  if (searchUi.error) resultsHtml = errorHtml(searchUi.error);
  else if (searchUi.results !== null) {
    if (!searchUi.results.length) {
      resultsHtml = '<h2 id="results-h" tabindex="-1">Results</h2><p>No titles matched \u201C' + esc(searchUi.q) + '\u201D.</p>';
    } else {
      resultsHtml = '<h2 id="results-h" tabindex="-1">Results</h2><ul class="cards">' +
        searchUi.results.map((r) =>
          '<li><a class="item-title" href="#/title/' + r.type + '/' + r.tmdbId + '">' +
          esc(r.title) + (r.year ? ' (' + r.year + ')' : '') + '</a> ' +
          '<span class="item-meta">' + (r.type === 'tv' ? 'TV series' : 'Movie') + '</span>' +
          (r.overview ? '<br><span class="item-meta">' + esc(r.overview) + '</span>' : '') +
          '</li>'
        ).join('') + '</ul>';
    }
  }
  main.innerHTML =
    '<h1>Search</h1>' +
    '<form id="search-form" role="search">' +
    '<div class="field">' +
    '<label for="search-input">Movie or show title</label>' +
    '<input type="search" id="search-input" name="q" value="' + esc(searchUi.q) + '" required>' +
    '</div>' +
    '<button type="submit" class="primary">Search</button>' +
    '</form>' +
    '<div id="search-results">' + resultsHtml + '</div>';
  focusH1();
  announce('Search.');
}

// ---------- title page ----------
let titleCtx = null; // { type, tmdbId, verdict, episodes: {n: [...]}, expanded: Set }

async function renderTitle(type, tmdbId) {
  setNav('');
  document.title = 'Loading · Yapbuster';
  const token = viewToken;
  main.innerHTML = '<h1>Loading\u2026</h1><p>Asking your bridge.</p>';
  focusH1();
  let v;
  try {
    v = await api('/adscout/title?tmdbId=' + tmdbId + '&type=' + type);
  } catch (e) {
    if (token !== viewToken) return;
    document.title = 'Problem · Yapbuster';
    main.innerHTML = '<h1>Could not load that title</h1>' + errorHtml(e) +
      '<p><a href="#/search">Back to search</a></p>';
    focusH1();
    return;
  }
  if (token !== viewToken) return;
  titleCtx = { type, tmdbId, verdict: v, episodes: {}, expanded: new Set() };
  // Opening a title counts as seeing its news: refresh the
  // watchlist baseline and clear its hits.
  const k = titleKey(type, tmdbId);
  if (state.watchlist[k]) {
    state.watchlist[k].verdict = v;
    state.watchlist[k].lastChecked = Date.now();
    state.hits = state.hits.filter((h) => h.entryKey !== k);
    saveState();
  }
  drawTitle();
  announce(v.title + '. ' + adpLine(v));
}

function drawTitle() {
  const v = titleCtx.verdict;
  const type = titleCtx.type;
  const k = titleKey(type, titleCtx.tmdbId);
  document.title = v.title + ' · Yapbuster';
  const inWatch = Boolean(state.watchlist[k]);
  const watchedEntry = state.watched[k] || null;

  let html = '<h1>' + esc(v.title) + (v.year ? ' (' + v.year + ')' : '') + '</h1>';
  html += '<p class="item-meta">' + (type === 'tv' ? 'TV series' : 'Movie') +
    (v.showStatus ? ' \u00B7 Status: ' + esc(v.showStatus) : '') + '</p>';
  if (v.overview) html += '<p>' + esc(v.overview) + '</p>';

  html += '<div class="item-actions">' +
    '<button type="button" data-action="toggle-watchlist" aria-pressed="' + (inWatch ? 'true' : 'false') + '">' +
    (inWatch ? 'On your watchlist (tap to remove)' : 'Add to watchlist') + '</button>';
  if (type === 'movie') {
    html += '<button type="button" data-action="toggle-watched-movie" aria-pressed="' + (watchedEntry ? 'true' : 'false') + '">' +
      (watchedEntry ? 'Watched' + (watchedEntry.watchedDate ? ' on ' + fmtDate(watchedEntry.watchedDate) : '') + ' (tap to undo)' : 'Mark as watched') +
      '</button>';
  }
  html += '</div>';

  // Audio description verdict
  html += '<section aria-labelledby="ad-h"><h2 id="ad-h">Audio description</h2>';
  if (v.adp.status === 'found') {
    html += '<p class="status-found">Available with audio description on:</p><ul class="plain">' +
      (v.adp.services || []).map((s) => '<li>' + esc(s) + '</li>').join('') + '</ul>';
  } else if (v.adp.status === 'none') {
    html += '<p>The Audio Description Project does not list audio description for this title.</p>';
  } else {
    html += '<p>Could not check the Audio Description Project right now. Try again later; the bridge never guesses.</p>';
  }
  html += '</section>';

  // Audio Vault verdict
  html += '<section aria-labelledby="vault-h"><h2 id="vault-h">Audio Vault downloads</h2>';
  if (v.vault.status === 'found') {
    html += '<ul class="plain">' + (v.vault.versions || []).map((ver) =>
      '<li><a href="' + esc(ver.url) + '" target="_blank" rel="noopener">' +
      'Download: ' + esc(ver.label) + '</a></li>').join('') + '</ul>';
  } else if (v.vault.status === 'none') {
    html += '<p>No described version of this title on Audio Vault.</p>';
  } else {
    html += '<p>Could not check Audio Vault right now.</p>';
  }
  html += '</section>';

  // Stremio verdict
  html += '<section aria-labelledby="stremio-h"><h2 id="stremio-h">Your Stremio</h2>';
  if (v.stremio.status === 'found') {
    html += '<p class="status-found">Best AD-tagged release: ' + esc(v.stremio.bestName || '') + '</p>' +
      '<p class="hint">A release name only suggests it has audio description; ' +
      'nothing can listen to the stream to be sure before you play it.</p>';
  } else if (v.stremio.status === 'none') {
    html += '<p>No stream with an AD-tagged name was found in your Stremio setup for this title.</p>';
  } else {
    html += '<p>Could not check your Stremio. This part only works when the ' +
      'optional AIOStreams settings are filled in on the bridge.</p>';
  }
  html += '</section>';

  // Seasons + episodes (shows)
  if (type === 'tv' && v.seasons) {
    html += '<section aria-labelledby="seasons-h"><h2 id="seasons-h">Episodes you have watched</h2>';
    for (let n = 1; n <= v.seasons; n++) html += seasonHtml(n);
    html += '</section>';
  }

  main.innerHTML = html;
  focusH1();
}

function seasonHtml(n) {
  const v = titleCtx.verdict;
  const k = titleKey('tv', titleCtx.tmdbId);
  const entry = state.watched[k] || null;
  const ss = seasonState(entry, n);
  const expanded = titleCtx.expanded.has(n);
  const eps = titleCtx.episodes[n] || null;
  let html = '<section class="season" id="season-' + n + '" aria-labelledby="season-h-' + n + '">';
  html += '<h3 id="season-h-' + n + '">Season ' + n + '</h3>';
  html += '<p class="progress-line" id="season-status-' + n + '">' + esc(seasonProgressText(entry, n)) + '</p>';
  html += '<div class="item-actions">' +
    '<button type="button" data-action="mark-season" data-season="' + n + '">Mark whole season watched</button>' +
    '<button type="button" class="quiet" data-action="clear-season" data-season="' + n + '">Clear season</button>' +
    '<button type="button" class="quiet" data-action="toggle-episodes" data-season="' + n + '" aria-expanded="' + (expanded ? 'true' : 'false') + '">' +
    (expanded ? 'Hide episodes' : 'Show episodes') + '</button>' +
    '</div>';
  if (expanded) {
    if (!eps) {
      html += '<p>Loading episodes\u2026</p>';
    } else if (!eps.length) {
      html += '<p>No episode list is available for this season.</p>';
    } else {
      html += '<ul class="episodes">' + eps.map((ep) => {
        const checked = ss && (ss.markedComplete || (ss.episodes && ss.episodes[String(ep.episode)]));
        const meta = [];
        if (ep.airDate) meta.push(fmtDate(ep.airDate));
        if (ep.runtime) meta.push(ep.runtime + ' min');
        return '<li><label>' +
          '<input type="checkbox" class="ep-check" data-season="' + n + '" data-episode="' + ep.episode + '"' + (checked ? ' checked' : '') + '>' +
          '<span>Episode ' + ep.episode + ': ' + esc(ep.name || 'Untitled') +
          (meta.length ? '<br><span class="ep-meta">' + esc(meta.join(' \u00B7 ')) + '</span>' : '') +
          '</span></label></li>';
      }).join('') + '</ul>';
    }
  }
  html += '</section>';
  return html;
}

function refreshSeasonBlock(n, focusAction) {
  const old = document.getElementById('season-' + n);
  if (!old || !titleCtx) return;
  const tmp = document.createElement('div');
  tmp.innerHTML = seasonHtml(n);
  const fresh = tmp.firstElementChild;
  old.replaceWith(fresh);
  if (focusAction) {
    const btn = fresh.querySelector('[data-action="' + focusAction + '"]');
    if (btn) btn.focus();
  }
}

async function toggleEpisodes(n) {
  if (titleCtx.expanded.has(n)) {
    titleCtx.expanded.delete(n);
    refreshSeasonBlock(n, 'toggle-episodes');
    return;
  }
  titleCtx.expanded.add(n);
  refreshSeasonBlock(n, 'toggle-episodes');
  if (!titleCtx.episodes[n]) {
    try {
      const data = await api('/adscout/season?tmdbId=' + titleCtx.tmdbId + '&season=' + n);
      titleCtx.episodes[n] = data.episodes || [];
      // Remember the episode count for progress text.
      const k = titleKey('tv', titleCtx.tmdbId);
      const entry = state.watched[k];
      if (entry && entry.seasons[String(n)]) {
        entry.seasons[String(n)].episodeCount = titleCtx.episodes[n].length;
        saveState();
      }
    } catch {
      titleCtx.episodes[n] = [];
    }
    if (titleCtx.expanded.has(n)) refreshSeasonBlock(n, null);
  }
}

function onEpisodeToggle(input) {
  const n = parseInt(input.dataset.season, 10);
  const ep = String(parseInt(input.dataset.episode, 10));
  const v = titleCtx.verdict;
  const ref = { tmdbId: titleCtx.tmdbId, type: 'tv', title: v.title, year: v.year };
  const entry = ensureWatchedShow(ref);
  if (!entry.seasons[String(n)]) {
    entry.seasons[String(n)] = { episodes: {}, markedComplete: false, episodeCount: (titleCtx.episodes[n] || []).length || null };
  }
  const ss = entry.seasons[String(n)];
  if (input.checked) {
    ss.episodes[ep] = true;
    dropFromWatchlist(titleKey('tv', titleCtx.tmdbId));
    announce('Episode ' + ep + ' of season ' + n + ' marked as watched.');
  } else {
    if (ss.markedComplete) {
      // Expand the whole-season mark into individual episodes,
      // so un-ticking one keeps the rest watched.
      ss.markedComplete = false;
      for (const e of titleCtx.episodes[n] || []) ss.episodes[String(e.episode)] = true;
    }
    delete ss.episodes[ep];
    announce('Episode ' + ep + ' of season ' + n + ' marked as not watched.');
  }
  if (!ss.markedComplete && Object.keys(ss.episodes).length === 0 && !ss.episodeCount) {
    delete entry.seasons[String(n)];
  }
  pruneShowEntry(titleKey('tv', titleCtx.tmdbId));
  saveState();
  const statusEl = document.getElementById('season-status-' + n);
  if (statusEl) statusEl.textContent = seasonProgressText(state.watched[titleKey('tv', titleCtx.tmdbId)] || null, n);
}

// ---------- watchlist ----------
function renderWatchlist() {
  setNav('watchlist');
  document.title = 'Watchlist · Yapbuster';
  const keys = Object.keys(state.watchlist);
  let html = '<h1>Watchlist</h1>';
  if (!keys.length) {
    html += '<p>Nothing on your watchlist yet. Open a title and choose \u201CAdd to watchlist\u201D.</p>';
  } else {
    html += '<p><button type="button" class="primary" data-action="check-all">Check all now</button></p>';
    html += '<ul class="cards">' + keys.map((k) => {
      const e = state.watchlist[k];
      return '<li><a class="item-title" href="#/title/' + e.type + '/' + e.tmdbId + '">' +
        esc(e.title) + (e.year ? ' (' + e.year + ')' : '') + '</a>' +
        '<br><span class="item-meta">' + esc(verdictSummary(e.verdict)) + '</span>' +
        '<br><span class="item-meta">Last checked: ' + (e.lastChecked ? fmtDate(new Date(e.lastChecked).toISOString()) : 'not yet') + '</span>' +
        '<div class="item-actions">' +
        '<button type="button" class="quiet" data-action="check-entry" data-key="' + esc(k) + '">Check now</button>' +
        '<button type="button" class="quiet" data-action="remove-watchlist" data-key="' + esc(k) + '">Remove</button>' +
        '</div></li>';
    }).join('') + '</ul>';
  }
  main.innerHTML = html;
  focusH1();
  announce('Watchlist. ' + keys.length + (keys.length === 1 ? ' title.' : ' titles.'));
}

// ---------- watched ----------
function renderWatched() {
  setNav('watched');
  document.title = 'Watched · Yapbuster';
  const entries = Object.values(state.watched);
  const movies = entries.filter((e) => e.type === 'movie');
  const shows = entries.filter((e) => e.type === 'tv');
  let html = '<h1>Watched</h1>';
  if (!entries.length) {
    html += '<p>Nothing marked as watched yet. Open a title and mark it, or tick episodes on a show\u2019s page.</p>';
  }
  if (movies.length) {
    html += '<h2>Movies</h2><ul class="cards">' + movies.map((e) => {
      const k = titleKey(e.type, e.tmdbId);
      return '<li><a class="item-title" href="#/title/movie/' + e.tmdbId + '">' +
        esc(e.title) + (e.year ? ' (' + e.year + ')' : '') + '</a>' +
        (e.watchedDate ? '<br><span class="item-meta">Watched on ' + fmtDate(e.watchedDate) + '</span>' : '') +
        '<div class="item-actions"><button type="button" class="quiet" data-action="remove-watched" data-key="' + esc(k) + '">Remove from watched</button></div></li>';
    }).join('') + '</ul>';
  }
  if (shows.length) {
    html += '<h2>Shows</h2><ul class="cards">' + shows.map((e) => {
      const k = titleKey(e.type, e.tmdbId);
      const seasonNums = Object.keys(e.seasons || {}).map(Number).sort((a, b) => a - b);
      const lines = seasonNums.map((n) => 'Season ' + n + ': ' + seasonProgressText(e, n)).join('<br>');
      return '<li><a class="item-title" href="#/title/tv/' + e.tmdbId + '">' +
        esc(e.title) + (e.year ? ' (' + e.year + ')' : '') + '</a>' +
        (lines ? '<br><span class="item-meta">' + lines + '</span>' : '') +
        '<div class="item-actions"><button type="button" class="quiet" data-action="remove-watched" data-key="' + esc(k) + '">Remove from watched</button></div></li>';
    }).join('') + '</ul>';
  }
  main.innerHTML = html;
  focusH1();
  announce('Watched. ' + entries.length + (entries.length === 1 ? ' title.' : ' titles.'));
}

// ---------- settings ----------
function renderSettings() {
  setNav('settings');
  document.title = 'Settings · Yapbuster';
  main.innerHTML =
    '<h1>Settings</h1>' +
    '<form id="settings-form">' +
    '<div class="field">' +
    '<label for="settings-key">Bridge key</label>' +
    '<input type="password" id="settings-key" name="key" autocomplete="off" value="' + esc(getKey()) + '">' +
    '<p class="hint">This must match BRIDGE_KEY in the bridge\u2019s .env file, ' +
    'letter for letter.</p>' +
    '</div>' +
    '<button type="submit" class="primary">Save key</button>' +
    '</form>' +
    '<h2>Bridge address</h2>' +
    '<p>There is no address to set here: this page is served by your bridge, ' +
    'so it always talks to the bridge you opened it from (' + esc(location.origin) + '). ' +
    'If you move the bridge, just open the new address.</p>' +
    '<h2>Your data in this browser</h2>' +
    '<p>Your watchlist and watched list are stored in this browser only. ' +
    'Removing the key also erases those lists from this browser; the bridge ' +
    'itself and its caches are not touched.</p>' +
    '<p><button type="button" class="quiet" data-action="forget-all">Remove key and erase lists in this browser</button></p>';
  focusH1();
  announce('Settings.');
}

// ---------- actions ----------
async function onAction(action, el) {
  const k = el.dataset.key || '';
  if (action === 'dismiss-hit') {
    state.hits = state.hits.filter((h) => h.id !== el.dataset.id);
    saveState();
    drawHomeHits();
    announce('Update dismissed.');
    return;
  }
  if (action === 'remove-watchlist') {
    const entry = state.watchlist[k];
    delete state.watchlist[k];
    state.hits = state.hits.filter((h) => h.entryKey !== k);
    saveState();
    renderWatchlist();
    announce((entry ? entry.title : 'Title') + ' removed from your watchlist.');
    return;
  }
  if (action === 'remove-watched') {
    const entry = state.watched[k];
    delete state.watched[k];
    saveState();
    renderWatched();
    announce((entry ? entry.title : 'Title') + ' removed from watched.');
    return;
  }
  if (action === 'check-entry') {
    const entry = state.watchlist[k];
    if (!entry) return;
    el.disabled = true;
    el.textContent = 'Checking\u2026';
    try {
      const fresh = await api('/adscout/title?tmdbId=' + entry.tmdbId + '&type=' + entry.type);
      const changes = diffVerdicts(entry.verdict, fresh);
      entry.verdict = fresh;
      entry.lastChecked = Date.now();
      saveState();
      renderWatchlist();
      announce(changes.length ? entry.title + ': ' + changes.join(' ') : entry.title + ': no changes.');
    } catch (e) {
      announce('Could not check ' + entry.title + '. ' + e.message);
      el.disabled = false;
      el.textContent = 'Check now';
    }
    return;
  }
  if (action === 'check-all') {
    el.disabled = true;
    el.textContent = 'Checking\u2026';
    const before = state.hits.length;
    await refreshWatchlist();
    renderWatchlist();
    const n = state.hits.length - before;
    announce(n > 0 ? 'Check complete. ' + n + ' new update(s) on your watchlist.' : 'Check complete. No changes.');
    return;
  }
  if (action === 'forget-all') {
    if (!window.confirm('Remove the bridge key and erase the watchlist and watched lists stored in this browser?')) return;
    clearStoredKey();
    try { localStorage.removeItem(STATE_STORAGE); } catch { /* ignore */ }
    state = defaultState();
    render();
    announce('Key removed and lists erased in this browser.');
    return;
  }
  // Title-page actions need titleCtx.
  if (!titleCtx) return;
  const v = titleCtx.verdict;
  const tk = titleKey(titleCtx.type, titleCtx.tmdbId);
  if (action === 'toggle-watchlist') {
    if (state.watchlist[tk]) {
      delete state.watchlist[tk];
      state.hits = state.hits.filter((h) => h.entryKey !== tk);
      announce(v.title + ' removed from your watchlist.');
    } else {
      state.watchlist[tk] = {
        tmdbId: titleCtx.tmdbId, type: titleCtx.type, title: v.title, year: v.year ?? null,
        verdict: v, lastChecked: Date.now(),
      };
      announce(v.title + ' added to your watchlist.');
    }
    saveState();
    drawTitle();
    return;
  }
  if (action === 'toggle-watched-movie') {
    if (state.watched[tk]) {
      delete state.watched[tk];
      announce(v.title + ' is no longer marked as watched.');
    } else {
      state.watched[tk] = {
        tmdbId: titleCtx.tmdbId, type: 'movie', title: v.title, year: v.year ?? null,
        watchedDate: todayIso(),
      };
      dropFromWatchlist(tk);
      announce(v.title + ' marked as watched.');
    }
    saveState();
    drawTitle();
    return;
  }
  if (action === 'mark-season' || action === 'clear-season') {
    const n = parseInt(el.dataset.season, 10);
    const ref = { tmdbId: titleCtx.tmdbId, type: 'tv', title: v.title, year: v.year };
    if (action === 'mark-season') {
      const entry = ensureWatchedShow(ref);
      const prev = entry.seasons[String(n)] || {};
      entry.seasons[String(n)] = {
        episodes: prev.episodes || {},
        markedComplete: true,
        episodeCount: prev.episodeCount || (titleCtx.episodes[n] ? titleCtx.episodes[n].length : null),
      };
      dropFromWatchlist(tk);
      announce('Season ' + n + ' of ' + v.title + ' marked as watched.');
    } else {
      const entry = state.watched[tk];
      if (entry && entry.seasons) delete entry.seasons[String(n)];
      pruneShowEntry(tk);
      announce('Season ' + n + ' of ' + v.title + ' cleared.');
    }
    saveState();
    refreshSeasonBlock(n, action);
    return;
  }
  if (action === 'toggle-episodes') {
    toggleEpisodes(parseInt(el.dataset.season, 10));
    return;
  }
}

// ---------- event wiring ----------
main.addEventListener('click', (ev) => {
  const el = ev.target.closest('[data-action]');
  if (!el) return;
  onAction(el.dataset.action, el);
});
main.addEventListener('change', (ev) => {
  if (ev.target.classList && ev.target.classList.contains('ep-check') && titleCtx) {
    onEpisodeToggle(ev.target);
  }
});
main.addEventListener('submit', async (ev) => {
  ev.preventDefault();
  const form = ev.target;
  if (form.id === 'key-form') {
    const val = (form.elements.key.value || '').trim();
    if (!val) return;
    setStoredKey(val);
    announce('Bridge key saved.');
    if (!location.hash || location.hash === '#main') location.hash = '#/';
    render();
    return;
  }
  if (form.id === 'settings-form') {
    const val = (form.elements.key.value || '').trim();
    if (!val) { announce('The key cannot be empty.'); return; }
    setStoredKey(val);
    saveState();
    announce('Bridge key saved.');
    return;
  }
  if (form.id === 'search-form') {
    const q = (form.elements.q.value || '').trim();
    if (!q) return;
    searchUi.q = q;
    searchUi.results = null;
    searchUi.error = null;
    const box = document.getElementById('search-results');
    if (box) box.innerHTML = '<p>Searching\u2026</p>';
    announce('Searching for ' + q + '.');
    try {
      const data = await api('/adscout/search?q=' + encodeURIComponent(q));
      searchUi.results = data.results || [];
      announce(searchUi.results.length + (searchUi.results.length === 1 ? ' result' : ' results') + ' found for ' + q + '.');
    } catch (e) {
      searchUi.error = e;
      announce('Search failed. ' + e.message);
    }
    renderSearch();
    const h = document.getElementById('results-h');
    if (h) h.focus();
    return;
  }
});

window.addEventListener('hashchange', render);
render();
