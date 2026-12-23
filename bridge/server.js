// Yapbuster bridge: the data service behind the Yapbuster app.
// Answers, for any movie or show: does it have audio description,
// where, and what's the best way to watch it?
// - TMDB: title identity, search, episode lists, popularity.
// - Audio Description Project (acb.org/adp): which services carry AD.
// - Audio Vault (audiovault.net): downloadable described versions.
// - Optional AIOStreams: best AD-tagged stream in your own Stremio
//   setup (only when AIOSTREAMS_UUID + AIOSTREAMS_TOKEN are set).
// Zero dependencies (node:http only). Config is all environment:
//   PORT              listen port (default 5032)
//   BRIDGE_KEY        required: the key the app must send
//   TMDB_KEY          required: your free TMDB API key (v3 or v4)
//   AIOSTREAMS_UUID   optional: your AIOStreams config UUID
//   AIOSTREAMS_TOKEN  optional: your AIOStreams manifest token
//   AIOSTREAMS_BASE   optional: where AIOStreams lives
//   VAULT_DIR         optional: where downloaded Audio Vault
//                     files live (default: a "vault" folder
//                     inside the data folder)
//                     (default https://localhost:3000)
// Every source degrades to status "unavailable" on any failure —
// never a fabricated answer.
const http = require('node:http');
const fs = require('node:fs');
const path = require('node:path');
const zlib = require('node:zlib');
const { Readable } = require('node:stream');
const { pipeline: streamPipeline } = require('node:stream/promises');

const PORT = process.env.PORT || 5032;
const BRIDGE_KEY = process.env.BRIDGE_KEY || '';
const DATA_DIR = path.join(__dirname, 'data');

if (!BRIDGE_KEY) {
  console.error('ERROR: BRIDGE_KEY is not set. Set it in your .env file (any long random password) and start again.');
  process.exit(1);
}
if (!process.env.TMDB_KEY) {
  console.error('ERROR: TMDB_KEY is not set. Get a free key at https://www.themoviedb.org/settings/api, put it in your .env file, and start again.');
  process.exit(1);
}

function sendJson(res, status, obj) {
  const body = JSON.stringify(obj);
  res.writeHead(status, { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(body) });
  res.end(body);
}

const MIME = {
  flac: 'audio/flac', mp3: 'audio/mpeg', m4a: 'audio/mp4', ogg: 'audio/ogg',
  opus: 'audio/opus', wav: 'audio/wav', aac: 'audio/aac', alac: 'audio/mp4', aiff: 'audio/aiff',
};
function extOf(name) {
  const m = /\.([A-Za-z0-9]+)$/.exec(name || '');
  return m ? m[1].toLowerCase() : '';
}
function readBody(req) {
  return new Promise((resolve, reject) => {
    let data = '';
    req.on('data', (c) => { data += c; if (data.length > 1e6) req.destroy(); });
    req.on('end', () => { try { resolve(data ? JSON.parse(data) : {}); } catch (e) { reject(e); } });
    req.on('error', reject);
  });
}

// ---------- TMDB ----------
let tmdbKeyCache; // undefined = not loaded yet, null = unavailable
function tmdbKey() {
  if (tmdbKeyCache !== undefined) return tmdbKeyCache;
  const raw = (process.env.TMDB_KEY || '').trim();
  const hex = (raw.match(/\b[0-9a-f]{32}\b/i) || [])[0];
  const jwt = (raw.match(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/) || [])[0];
  tmdbKeyCache = hex ? { v3: hex } : jwt ? { v4: jwt } : null;
  return tmdbKeyCache;
}
async function tmdbFetch(pathQ, params) {
  const k = tmdbKey();
  if (!k) throw new Error('TMDB key not configured');
  const u = new URL('https://api.themoviedb.org/3' + pathQ);
  for (const [a, b] of Object.entries(params || {})) u.searchParams.set(a, b);
  const headers = {};
  if (k.v3) u.searchParams.set('api_key', k.v3); else headers.Authorization = 'Bearer ' + k.v4;
  const r = await fetch(u, { headers, signal: AbortSignal.timeout(15000) });
  if (!r.ok) throw new Error('TMDB returned ' + r.status);
  return r.json();
}

// ---------- AIOStreams (optional) ----------
const AIOSTREAMS_BASE = (process.env.AIOSTREAMS_BASE || 'https://localhost:3000').replace(/\/$/, '');
function aioCreds() {
  const uuid = (process.env.AIOSTREAMS_UUID || '').trim();
  const token = (process.env.AIOSTREAMS_TOKEN || '').trim();
  return uuid && token ? { uuid, token } : null;
}

// ---------- shared helpers ----------
const SCOUT_UA = { 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Safari/537.36' };
function decodeEntities(s) {
  return String(s || '')
    .replace(/&#0?39;|&apos;/g, "'").replace(/&quot;/g, '"').replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&#(\d+);/g, (_, n) => String.fromCharCode(+n));
}
function stripTags(s) { return decodeEntities(String(s || '').replace(/<[^>]*>/g, ' ')).replace(/\s+/g, ' ').trim(); }
function normTitle(s) {
  return decodeEntities(String(s || '')).toLowerCase()
    // Fold accents (Amélie -> amelie) so a vault listing
    // without them still matches the TMDB spelling.
    .normalize('NFD').replace(/[\u0300-\u036f]/g, '')
    .replace(/&/g, ' and ')
    .replace(/[^a-z0-9]+/g, ' ')
    .replace(/\s+/g, ' ').trim();
}
async function fetchText(url, ms) {
  const r = await fetch(url, { headers: SCOUT_UA, signal: AbortSignal.timeout(ms || 25000) });
  if (!r.ok) throw new Error('HTTP ' + r.status + ' for ' + new URL(url).hostname);
  return r.text();
}

// ---------- ADP ----------
// Per-title lookups against the Audio Description Project
// directory search, parsed and cached (memory + JSON file) for
// ~24 h. Matching is by IMDb id first, then normalized title +
// type + year.
const ADP_CACHE_FILE = path.join(DATA_DIR, 'adp-cache.json');
const ADP_TTL_MS = 24 * 3600e3;
let adpCache = null;
async function loadAdpCache() {
  if (adpCache) return adpCache;
  try {
    const parsed = JSON.parse(await fs.promises.readFile(ADP_CACHE_FILE, 'utf8'));
    adpCache = parsed && parsed.entries ? parsed : { entries: {} };
  } catch { adpCache = { entries: {} }; }
  return adpCache;
}
async function saveAdpCache() {
  try {
    await fs.promises.mkdir(DATA_DIR, { recursive: true });
    await fs.promises.writeFile(ADP_CACHE_FILE, JSON.stringify(adpCache));
  } catch { /* cache is best-effort */ }
}
function parseAdpPage(html) {
  const blocks = String(html).split('<h3>Title ');
  const out = [];
  for (let i = 1; i < blocks.length; i++) {
    const b = blocks[i];
    const title = stripTags(b.slice(0, b.indexOf('</h3>'))).replace(/\s+More Info$/i, '').trim();
    if (!title) continue;
    const yearM = /views-field-field-release-year[\s\S]*?field-content[^>]*>\s*(\d{4})/.exec(b);
    const typeM = /views-field-type[\s\S]*?field-content[^>]*>\s*(Movie|Series)/.exec(b);
    const imdbM = /imdb\.com\/title\/(tt\d+)/.exec(b);
    let providers = [];
    const nIdx = b.indexOf('views-field-nothing');
    if (nIdx >= 0) {
      let seg = b.slice(nIdx, nIdx + 4000);
      const imdbIdx = seg.indexOf('views-field-field-imdb-reference');
      if (imdbIdx >= 0) seg = seg.slice(0, imdbIdx);
      providers = [...seg.matchAll(/<a\s[^>]*>([\s\S]*?)<\/a>/g)]
        .map((m) => stripTags(m[1]).replace(/\s*\d+$/, '').trim())
        .filter((t) => t && !/more info/i.test(t) && !/^imdb$/i.test(t));
      providers = [...new Set(providers)];
    }
    out.push({ title, year: yearM ? +yearM[1] : null, type: typeM ? typeM[1] : null, providers, imdbId: imdbM ? imdbM[1] : null });
  }
  return out;
}
async function adpLookup({ title, originalTitle, type, year, imdbId }) {
  const cache = await loadAdpCache();
  const key = imdbId || (normTitle(title) + '|' + type + '|' + (year || ''));
  const hit = cache.entries[key];
  if (hit && Date.now() - hit.at < ADP_TTL_MS) return hit.result;
  const queries = [...new Set([title, originalTitle, String(title || '').split(':')[0].trim()].filter(Boolean))];
  let fetchedOk = false;
  let result = { status: 'none', services: [] };
  outer:
  for (const q of queries) {
    for (let page = 0; page < 3; page++) {
      let html;
      try {
        html = await fetchText('https://adp.acb.org/adp-search?title=' + encodeURIComponent(q) +
          '&type_1=All&language_filter=All' + (page ? '&page=' + page : ''), 25000);
        fetchedOk = true;
      } catch { break; }
      const blocks = parseAdpPage(html);
      for (const b of blocks) {
        const imdbHit = imdbId && b.imdbId === imdbId;
        const titleHit = !imdbHit &&
          (normTitle(b.title) === normTitle(title) || (originalTitle && normTitle(b.title) === normTitle(originalTitle))) &&
          (!b.type || (type === 'tv' ? b.type === 'Series' : b.type === 'Movie')) &&
          (!year || !b.year || Math.abs(year - b.year) <= 1);
        if (imdbHit || titleHit) { result = { status: 'found', services: b.providers }; break outer; }
      }
      if (!/adp-search[^"]*page=\d+/.test(html) && !html.includes('pager')) break;
    }
  }
  if (!fetchedOk) return { status: 'unavailable', services: [] };
  if (result.status === 'found' || fetchedOk) {
    cache.entries[key] = { at: Date.now(), result };
    saveAdpCache();
  }
  return result;
}

// ---------- Audio Vault ----------
// The site's own search (per movie/show listing); rows are one
// downloadable version each. "Found" verdicts are cached ~1 h
// in memory; "none" verdicts only 10 minutes, so a transient
// miss heals on its own.
const VAULT_TTL_MS = 3600e3;
const vaultCache = new Map();
function parseVaultRows(html) {
  const out = [];
  const re = /<tr>\s*<td>\s*(\d+)\s*<\/td>\s*<td>([\s\S]*?)<\/td>\s*<td>[\s\S]*?href="(https:\/\/audiovault\.net\/download\/\d+)"/g;
  let m;
  while ((m = re.exec(html))) out.push({ id: m[1], name: stripTags(m[2]), url: m[3] });
  return out;
}
function splitVaultName(name) {
  const tags = [...String(name).matchAll(/\[([^\]]+)\]/g)].map((x) => x[1].trim());
  const seasonM = /Season\s+(\d+)/i.exec(name);
  const yearM = /\((\d{4})\)/.exec(name);
  const clean = String(name)
    .replace(/\s*\[[^\]]*\]/g, '')
    .replace(/\s*\(\d{4}\)/g, '')
    .replace(/\s*-\s+Season\s+\d+.*$/i, '')
    .replace(/\s+/g, ' ').trim();
  return { clean, year: yearM ? +yearM[1] : null, tags, season: seasonM ? +seasonM[1] : null };
}
// --- Vault matching (universal pass, 2026-12-21): the
// vault's search and its title spellings disagree with
// TMDB in several ways at once — "&" breaks its search,
// listings drop accents and leading "The"s, spell out
// numbers, add words like "Complete Series", and list
// the same show under two countries' Season 1 years.
// The lookup therefore searches a cascade of terms and
// matches in tiers instead of demanding one exact
// string: exact canonical title, same words any order,
// then a subset match gated on a close year.
const VAULT_NUMWORDS = { zero: 0, one: 1, two: 2, three: 3, four: 4, five: 5, six: 6, seven: 7, eight: 8, nine: 9, ten: 10, eleven: 11, twelve: 12, thirteen: 13, fourteen: 14, fifteen: 15, sixteen: 16, seventeen: 17, eighteen: 18, nineteen: 19, twenty: 20, thirty: 30, forty: 40, fifty: 50, sixty: 60, seventy: 70, eighty: 80, ninety: 90 };
function vaultTokens(s) {
  const toks = normTitle(s).split(' ').filter(Boolean)
    .map((w) => (w in VAULT_NUMWORDS ? String(VAULT_NUMWORDS[w]) : w));
  if (toks.length > 1 && ['the', 'a', 'an'].includes(toks[0])) toks.shift();
  return toks;
}
function vaultTitleMatch(rowToks, titleToks, rowYear, year) {
  // The vault glues a country onto remakes and imports
  // ("The Office US", "The Office UK"); TMDB keeps the
  // plain title. Drop a trailing country token from the
  // row's side when the title doesn't end with it too.
  const COUNTRY = ['us', 'uk', 'au', 'ca', 'nz', 'usa'];
  if (rowToks.length > 1 && COUNTRY.includes(rowToks[rowToks.length - 1])
      && titleToks[titleToks.length - 1] !== rowToks[rowToks.length - 1]) {
    rowToks = rowToks.slice(0, -1);
  }
  if (rowToks.join(' ') === titleToks.join(' ')) return true;
  const rowSet = new Set(rowToks);
  const titleSet = new Set(titleToks);
  if (rowSet.size === titleSet.size && [...rowSet].every((w) => titleSet.has(w))) return true;
  // Subset tier: one side's words all appear in the
  // other (vault added or dropped a word or two). Only
  // with at least two words on the short side and a
  // close year on both — a one-word title stays exact.
  const [small, big] = rowSet.size <= titleSet.size ? [rowSet, titleSet] : [titleSet, rowSet];
  if (small.size >= 2 && rowYear && year && Math.abs(rowYear - year) <= 1
      && [...small].every((w) => big.has(w))) return true;
  return false;
}

async function vaultLookup({ title, type, year }) {
  const key = normTitle(title) + '|' + type + '|' + (year || '');
  const hit = vaultCache.get(key);
  if (hit && Date.now() - hit.at < (hit.ttl || VAULT_TTL_MS)) return hit.result;
  const kinds = type === 'tv' ? ['shows', 'movies'] : ['movies', 'shows'];
  let fetchedOk = false;
  let versions = [];
  // 2.0: both kinds are fetched up front in parallel; the
  // pick logic below still walks them in the original
  // preference order.
  const fetchedKinds = {};
  // Search cascade: the folded full title first ("&"
  // breaks the vault's search, "and" doesn't), then the
  // part before the colon, then — only if nothing at
  // all came back — the title's longest distinctive
  // word, which shrugs off any other punctuation the
  // vault's search might choke on.
  const searchTitle = title.replace(/&/g, 'and');
  const fetchKinds = async (term) => {
    await Promise.all(kinds.map(async (kind) => {
      try {
        const rows = parseVaultRows(await fetchText('https://audiovault.net/' + kind + '?search=' + encodeURIComponent(term), 25000));
        fetchedOk = true;
        const seen = new Set((fetchedKinds[kind] || []).map((r) => r.url));
        fetchedKinds[kind] = [...(fetchedKinds[kind] || []), ...rows.filter((r) => !seen.has(r.url))];
      } catch { /* kind stays unset */ }
    }));
  };
  await fetchKinds(searchTitle);
  if (searchTitle.includes(':')) {
    await fetchKinds(searchTitle.split(':')[0].trim());
  }
  const rowCount = () => Object.values(fetchedKinds).reduce((n, r) => n + r.length, 0);
  if (fetchedOk && rowCount() === 0) {
    const words = searchTitle.split(/[^A-Za-z0-9']+/).filter((w) => w.length >= 5
      && !['about', 'after', 'again', 'their', 'there', 'these', 'those', 'where', 'which', 'while', 'would'].includes(w.toLowerCase()));
    if (words.length) {
      await fetchKinds(words.sort((a, b) => b.length - a.length)[0]);
    }
  }
  const titleToks = vaultTokens(title);
  const pickVersions = () => {
  for (const kind of kinds) {
    const rows = fetchedKinds[kind];
    if (!rows) continue;
    const matched = rows
      .map((r) => ({ ...r, ...splitVaultName(r.name) }))
      .filter((r) => vaultTitleMatch(vaultTokens(r.clean), titleToks, r.year, year));
    let picked = [];
    if (type === 'movie') {
      picked = matched.filter((r) => !year || !r.year || Math.abs(year - r.year) <= 1);
    } else {
      const s1Years = [...new Set(matched.filter((r) => r.season === 1 && r.year).map((r) => r.year))];
      let start = null;
      if (year) start = s1Years.find((y) => Math.abs(y - year) <= 1) ?? null;
      // Dual listings (US and UK Season 1s under
      // different years) used to dead-end here; the
      // closest Season 1 year anchors instead.
      if (start === null && s1Years.length) {
        start = year
          ? [...s1Years].sort((a, b) => Math.abs(a - year) - Math.abs(b - year))[0]
          : s1Years[0];
      }
      // No Season 1 rows at all: anchor on the
      // earliest season that is listed.
      if (start === null) {
        const anchors = matched.filter((r) => r.season && r.year).map((r) => r.year - r.season + 1);
        if (anchors.length) start = Math.min(...anchors);
      }
      if (start !== null) {
        picked = matched.filter((r) => {
          if (r.season && r.year) return Math.abs(r.year - (start + r.season - 1)) <= 1;
          if (r.year) return r.year >= start - 1;
          return true;
        });
      } else {
        picked = matched.filter((r) => !year || !r.year || Math.abs(year - r.year) <= 1);
      }
    }
    if (picked.length) {
      const seen = new Set();
      versions = picked
        .sort((a, b) => (a.season || 0) - (b.season || 0))
        .filter((r) => (seen.has(r.url) ? false : (seen.add(r.url), true)))
        .map((r) => ({
          label: r.season
            ? 'Season ' + r.season + (r.year ? ' (' + r.year + ')' : '') + (r.tags.length ? ' [' + r.tags.join(', ') + ']' : '')
            : (r.tags.length ? r.tags.join(', ') : 'Standard'),
          url: r.url,
        }));
      break;
    }
  }
  };
  pickVersions();
  const result = versions.length ? { status: 'found', versions }
    : fetchedOk ? { status: 'none', versions: [] }
    : { status: 'unavailable', versions: [] };
  // A "found" is cached for the full TTL; a "none"
  // only for ten minutes, so a transient miss — the
  // vault hiccuping, a listing added an hour later —
  // heals on its own instead of sticking for an hour.
  if (result.status === 'found') vaultCache.set(key, { at: Date.now(), result, ttl: VAULT_TTL_MS });
  else if (result.status === 'none') vaultCache.set(key, { at: Date.now(), result, ttl: 600e3 });
  return result;
}

// ---------- Stremio/AIOStreams (optional) ----------
// Scans your AIOStreams stream results for AD signals. A
// formatter that labels rule-matched streams "(AD: ...)" is the
// strongest signal; raw release-name patterns also count.
// Prefer TorBox-cached and 1080p among matches. Without
// AIOSTREAMS_UUID + AIOSTREAMS_TOKEN this returns "unavailable"
// and everything else still works.
function adStreamScore(s) {
  const text = ((s && s.name) || '') + ' ' + ((s && s.title) || '');
  let base = 0;
  if (/audio description/i.test(text) || /audio-described/i.test(text)) base = 10;
  else if (/\(AD[:)]/i.test(text) || /\[AD\]/i.test(text) || /\bAD:\s/i.test(text)) base = 10;
  else if (/descriptive/i.test(text) || /\bDVS\b/.test(text)) base = 8;
  if (!base) return 0;
  let score = base;
  if (/\(AD:/i.test(text)) score += 5;
  if (/⚡|\[TB|torbox/i.test(text)) score += 4;
  if (/1080p/i.test(text)) score += 3;
  else if (/720p/i.test(text)) score += 1;
  return score;
}
async function stremioLookup(imdbId, type) {
  const unavailable = { status: 'unavailable', bestName: null };
  if (!imdbId) return unavailable;
  const creds = aioCreds();
  if (!creds) return unavailable;
  const kind = type === 'tv' ? 'series' : 'movie';
  const ids = type === 'tv' ? [imdbId, imdbId + ':1:1'] : [imdbId];
  let sawStreams = false;
  for (const id of ids) {
    let j;
    try {
      const r = await fetch(`${AIOSTREAMS_BASE}/stremio/${creds.uuid}/${creds.token}/stream/${kind}/${id}.json`,
        { signal: AbortSignal.timeout(25000) });
      if (!r.ok) continue;
      j = await r.json();
    } catch { continue; }
    const streams = (j && j.streams) || [];
    if (!streams.length) continue;
    sawStreams = true;
    const scored = streams.map((s) => ({ s, score: adStreamScore(s) })).filter((x) => x.score > 0);
    if (!scored.length) return { status: 'none', bestName: null };
    scored.sort((a, b) => b.score - a.score);
    const top = scored[0].s;
    const bestName = String(top.name || String(top.title || '').split('\n')[0] || '').trim() || null;
    return { status: 'found', bestName };
  }
  return sawStreams ? { status: 'none', bestName: null } : unavailable;
}

// ---------- routes' core logic ----------
async function adscoutSearch(q) {
  const j = await tmdbFetch('/search/multi', { query: q });
  return (j.results || [])
    .filter((r) => r.media_type === 'movie' || r.media_type === 'tv')
    .slice(0, 15)
    .map((r) => {
      const date = r.release_date || r.first_air_date || '';
      return {
        tmdbId: r.id, type: r.media_type,
        title: r.title || r.name || '',
        year: /^\d{4}/.test(date) ? +date.slice(0, 4) : null,
        overview: r.overview || '',
        posterPath: r.poster_path || null,
        backdropPath: r.backdrop_path || null,
      };
    });
}
async function adscoutTitle(tmdbId, type, region) {
  const reg = region || 'US';
  const d = await tmdbFetch('/' + type + '/' + tmdbId, { append_to_response: 'external_ids' });
  const date = d.release_date || d.first_air_date || '';
  const title = d.title || d.name || '';
  const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
  const imdbId = (d.external_ids && d.external_ids.imdb_id) || d.imdb_id || null;
  const seasons = type === 'tv' ? (typeof d.number_of_seasons === 'number' ? d.number_of_seasons : null) : null;
  const wrap = (p, fallback) => p.catch(() => fallback);
  const [adp, vault, stremio, providers] = await Promise.all([
    wrap(adpLookup({ title, originalTitle: d.original_title || d.original_name || '', type, year, imdbId }), { status: 'unavailable', services: [] }),
    wrap(vaultLookup({ title, type, year }), { status: 'unavailable', versions: [] }),
    wrap(stremioLookup(imdbId, type), { status: 'unavailable', bestName: null }),
    wrap(adscoutProviders(tmdbId, type, reg), { region: reg, status: 'unavailable', flatrate: [], ads: [], rent: [], buy: [] }),
  ]);
  return {
    tmdbId, type, title, year, imdbId, seasons,
    overview: d.overview || '',
    posterPath: d.poster_path || null,
    backdropPath: d.backdrop_path || null,
    showStatus: type === 'tv' ? (d.status || null) : null,
    adp, vault, stremio, providers,
  };
}

// --- Regional watch providers (TMDB /{type}/{id}/watch/providers):
// where a title can be streamed, rented, or bought in one
// country. Availability only — TMDB does not say whether the
// audio-described track is offered there; the ADP verdict
// stays the AD verdict. Cached in memory ~24 h per
// title+type+region, like the season lists.
const providersCache = new Map();
const PROVIDERS_TTL_MS = 24 * 3600e3;
function providerNames(list) {
  const seen = new Set();
  const names = [];
  for (const p of list || []) {
    const name = String((p && p.provider_name) || '').trim();
    if (name && !seen.has(name)) { seen.add(name); names.push(name); }
  }
  return names;
}
async function adscoutProviders(tmdbId, type, region) {
  const key = tmdbId + '|' + type + '|' + region;
  const hit = providersCache.get(key);
  if (hit && Date.now() - hit.at < PROVIDERS_TTL_MS) return hit.result;
  const j = await tmdbFetch('/' + type + '/' + tmdbId + '/watch/providers', {});
  const entry = (j.results || {})[region];
  let result;
  if (!entry) {
    result = { region, status: 'none', flatrate: [], ads: [], rent: [], buy: [] };
  } else {
    result = {
      region, status: 'found',
      flatrate: providerNames(entry.flatrate),
      ads: providerNames(entry.ads),
      rent: providerNames(entry.rent),
      buy: providerNames(entry.buy),
    };
    if (!result.flatrate.length && !result.ads.length && !result.rent.length && !result.buy.length) {
      result.status = 'none';
    }
  }
  providersCache.set(key, { at: Date.now(), result });
  return result;
}

// Season episode lists (TMDB /tv/{id}/season/{n}); episode lists
// are static, so they are cached in memory for ~24 h. Season 0
// (specials) works like any other season number.
const seasonCache = new Map();
const SEASON_TTL_MS = 24 * 3600e3;
async function adscoutSeason(tmdbId, season) {
  const key = tmdbId + '|' + season;
  const hit = seasonCache.get(key);
  if (hit && Date.now() - hit.at < SEASON_TTL_MS) return hit.result;
  const d = await tmdbFetch('/tv/' + tmdbId + '/season/' + season, {});
  const episodes = (d.episodes || [])
    .map((e) => ({
      episode: e.episode_number,
      name: e.name || '',
      airDate: e.air_date || null,
      runtime: typeof e.runtime === 'number' ? e.runtime : null,
      stillPath: e.still_path || null,
    }))
    .sort((a, b) => a.episode - b.episode);
  const result = { tmdbId, season, episodes };
  seasonCache.set(key, { at: Date.now(), result });
  return result;
}

// Popular with AD: TMDB's popular movies and shows (pages 1-2
// each, TMDB's order), filtered through the same ADP matcher the
// title route uses. The finished lists are cached on disk for
// 24 h. A cold build can run long (dozens of ADP lookups), so a
// caller waits at most ~60 s and then gets the partial lists
// while the build finishes in the background for next time.
// Single-flight: concurrent callers share one build.
const POPULAR_CACHE_FILE = path.join(DATA_DIR, 'popular-cache.json');
const POPULAR_TTL_MS = 24 * 3600e3;
const POPULAR_CAP = 25;
const POPULAR_SOFT_BUDGET_MS = 60e3;

let popularMem = null;   // { at, movies, shows }
let popularBuild = null; // in-flight build promise, with .state

async function loadPopularCache() {
  if (popularMem) return popularMem;
  try {
    const parsed = JSON.parse(await fs.promises.readFile(POPULAR_CACHE_FILE, 'utf8'));
    if (parsed && parsed.at && Array.isArray(parsed.movies) && Array.isArray(parsed.shows)) {
      popularMem = { at: parsed.at, movies: parsed.movies, shows: parsed.shows };
    }
  } catch { /* no cache yet */ }
  return popularMem;
}
async function savePopularCache(data) {
  popularMem = data;
  try {
    await fs.promises.mkdir(DATA_DIR, { recursive: true });
    await fs.promises.writeFile(POPULAR_CACHE_FILE, JSON.stringify(data));
  } catch { /* cache is best-effort */ }
}
async function tmdbPopularCandidates(type) {
  const out = [];
  for (const page of [1, 2]) {
    const j = await tmdbFetch('/' + type + '/popular', { page: String(page) });
    for (const r of j.results || []) out.push(r);
  }
  return out;
}
async function buildPopular(progress) {
  const buildType = async (type) => {
    let candidates;
    try { candidates = await tmdbPopularCandidates(type); }
    catch { return null; } // TMDB unreachable for this type
    const kept = [];
    for (const r of candidates) {
      if (kept.length >= POPULAR_CAP) break;
      const date = r.release_date || r.first_air_date || '';
      const title = r.title || r.name || '';
      const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
      let imdbId = null;
      try {
        const ids = await tmdbFetch('/' + type + '/' + r.id + '/external_ids', {});
        imdbId = ids && ids.imdb_id ? ids.imdb_id : null;
      } catch { /* matcher falls back to title + year */ }
      let adp;
      try {
        adp = await adpLookup({ title, originalTitle: r.original_title || r.original_name || '', type, year, imdbId });
      } catch { continue; }
      if (adp.status === 'found' && adp.services && adp.services.length) {
        kept.push({ tmdbId: r.id, title, year, services: adp.services, posterPath: r.poster_path || null, backdropPath: r.backdrop_path || null });
        if (type === 'movie') progress.movies = kept.slice();
        else progress.shows = kept.slice();
      }
    }
    return kept;
  };
  const [movies, shows] = await Promise.all([buildType('movie'), buildType('tv')]);
  // Cache only a complete build; a type TMDB couldn't serve is
  // retried on the next call instead of freezing an empty list.
  if (movies === null || shows === null) return null;
  const data = { at: Date.now(), movies, shows };
  await savePopularCache(data);
  return data;
}
async function adscoutPopular() {
  const cached = await loadPopularCache();
  if (cached && Date.now() - cached.at < POPULAR_TTL_MS) {
    return { movies: cached.movies, shows: cached.shows };
  }
  if (!popularBuild) {
    const state = { progress: { movies: [], shows: [] }, done: false, result: undefined };
    const p = buildPopular(state.progress)
      .then((d) => { state.result = d; })
      .catch(() => { state.result = null; })
      .finally(() => { state.done = true; if (popularBuild === p) popularBuild = null; });
    p.state = state;
    popularBuild = p;
  }
  const build = popularBuild;
  const deadline = Date.now() + POPULAR_SOFT_BUDGET_MS;
  while (!build.state.done && Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 2000));
  }
  if (build.state.done) {
    if (build.state.result) {
      return { movies: build.state.result.movies, shows: build.state.result.shows };
    }
    // Build failed (e.g. TMDB unreachable): stale cache if we
    // have one, otherwise honest empty lists.
    const stale = await loadPopularCache();
    if (stale) return { movies: stale.movies, shows: stale.shows };
    return { movies: [], shows: [] };
  }
  // Soft budget exceeded: partial lists now; the build keeps
  // running and its result is cached for the next call.
  return { movies: build.state.progress.movies, shows: build.state.progress.shows };
}

// ------------------------------------------------------------------
// Yapbuster recommendations + show updates (2.4): "More like
// this" on title pages, "Picked for you" and "New episodes"
// on Home. Recommendations are TMDB recommendations+similar
// merged, then ADP-checked exactly like Popular (external
// ids -> adpLookup), cached a day per title in memory.
const recCache = new Map();
async function adscoutRecommendations(tmdbId, type) {
  const cacheKey = type + '-' + tmdbId;
  const hit = recCache.get(cacheKey);
  if (hit && Date.now() - hit.at < 24 * 3600 * 1000) return hit.items;
  const merged = new Map();
  for (const kind of ['recommendations', 'similar']) {
    try {
      const j = await tmdbFetch('/' + type + '/' + tmdbId + '/' + kind, { page: '1' });
      for (const r of j.results || []) if (!merged.has(r.id)) merged.set(r.id, r);
    } catch { /* one source failing still leaves the other */ }
  }
  const items = [];
  let scanned = 0;
  for (const r of merged.values()) {
    if (items.length >= 12 || scanned >= 25) break;
    if (r.id === tmdbId) continue;
    scanned++;
    const date = r.release_date || r.first_air_date || '';
    const title = r.title || r.name || '';
    const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
    let imdbId = null;
    try {
      const ids = await tmdbFetch('/' + type + '/' + r.id + '/external_ids', {});
      imdbId = ids && ids.imdb_id ? ids.imdb_id : null;
    } catch { /* matcher falls back to title + year */ }
    let adp;
    try {
      adp = await adpLookup({ title, originalTitle: r.original_title || r.original_name || '', type, year, imdbId });
    } catch { continue; }
    if (adp.status === 'found' && adp.services && adp.services.length) {
      items.push({ tmdbId: r.id, type, title, year, services: adp.services, posterPath: r.poster_path || null, backdropPath: r.backdrop_path || null });
    }
  }
  recCache.set(cacheKey, { at: Date.now(), items });
  return items;
}

// Latest aired / next announced episode per show (TMDB),
// cached 12 h in memory. The app compares against the viewer's
// watched progress to spot genuinely new episodes.
const showUpdateCache = new Map();
async function adscoutShowUpdates(ids) {
  const out = [];
  for (const id of ids.slice(0, 20)) {
    const hit = showUpdateCache.get(id);
    if (hit && Date.now() - hit.at < 12 * 3600 * 1000) { out.push(hit.data); continue; }
    try {
      const j = await tmdbFetch('/tv/' + id, {});
      const le = j.last_episode_to_air || null;
      const ne = j.next_episode_to_air || null;
      const data = {
        tmdbId: id, status: j.status || null,
        lastSeason: le ? le.season_number : null,
        lastEpisode: le ? le.episode_number : null,
        lastName: le ? (le.name || null) : null,
        lastAirDate: le ? (le.air_date || null) : null,
        nextSeason: ne ? ne.season_number : null,
        nextEpisode: ne ? ne.episode_number : null,
        nextAirDate: ne ? (ne.air_date || null) : null,
      };
      showUpdateCache.set(id, { at: Date.now(), data });
      out.push(data);
    } catch { /* skip unreachable shows */ }
  }
  return out;
}

// --- Audio Vault media: the app hands the bridge a vault
// download URL plus the session cookies from its in-app
// vault browser (downloads sit behind the vault's login);
// the bridge downloads the file — TV seasons arrive as
// ZIPs — unpacks the audio, indexes it under VAULT_DIR,
// and streams episodes back with Range support. VAULT_DIR
// is settable in the environment; by default it is a
// "vault" folder inside the bridge's data folder, so the
// standard Docker volume keeps it across restarts.
const VAULT_DIR = process.env.VAULT_DIR || path.join(DATA_DIR, 'vault');
const VAULT_INDEX_FILE = path.join(VAULT_DIR, 'index.json');
const VAULT_AUDIO_EXTS = new Set(['mp3', 'm4a', 'aac', 'ogg', 'oga', 'flac', 'wav', 'opus']);
const vaultJobs = new Map();

function vaultLoadIndex() {
  try {
    const j = JSON.parse(fs.readFileSync(VAULT_INDEX_FILE, 'utf8'));
    if (j && Array.isArray(j.items)) return j;
  } catch { /* fresh library */ }
  return { items: [] };
}
function vaultSaveIndex(idx) {
  fs.mkdirSync(VAULT_DIR, { recursive: true });
  const tmp = VAULT_INDEX_FILE + '.tmp';
  fs.writeFileSync(tmp, JSON.stringify(idx, null, 1));
  fs.renameSync(tmp, VAULT_INDEX_FILE);
}
function vaultPublicItem(item) {
  return {
    id: item.id, title: item.title, type: item.type,
    season: item.season ?? null, label: item.label || '',
    tmdbId: item.tmdbId ?? null, addedAt: item.addedAt,
    episodes: item.episodes.map((e) => ({ id: e.id, name: e.name, size: e.size })),
  };
}
// Minimal ZIP reader: central directory + store/deflate via
// zlib. Enough for the vault's plain season ZIPs.
function unzipAudio(buf, destDir) {
  let eocd = -1;
  for (let i = buf.length - 22; i >= 0 && i >= buf.length - 22 - 65536; i--) {
    if (buf.readUInt32LE(i) === 0x06054b50) { eocd = i; break; }
  }
  if (eocd < 0) throw new Error('Not a ZIP file');
  const count = buf.readUInt16LE(eocd + 10);
  let off = buf.readUInt32LE(eocd + 16);
  const written = [];
  for (let n = 0; n < count; n++) {
    if (buf.readUInt32LE(off) !== 0x02014b50) break;
    const method = buf.readUInt16LE(off + 10);
    const compSize = buf.readUInt32LE(off + 20);
    const nameLen = buf.readUInt16LE(off + 28);
    const extraLen = buf.readUInt16LE(off + 30);
    const commentLen = buf.readUInt16LE(off + 32);
    const localOff = buf.readUInt32LE(off + 42);
    const rawName = buf.toString('utf8', off + 46, off + 46 + nameLen);
    off += 46 + nameLen + extraLen + commentLen;
    const base = rawName.split('/').pop();
    if (!base || rawName.endsWith('/')) continue;
    if (!VAULT_AUDIO_EXTS.has(extOf(base.toLowerCase()))) continue;
    const lNameLen = buf.readUInt16LE(localOff + 26);
    const lExtraLen = buf.readUInt16LE(localOff + 28);
    const dataStart = localOff + 30 + lNameLen + lExtraLen;
    const comp = buf.subarray(dataStart, dataStart + compSize);
    let data;
    if (method === 0) data = Buffer.from(comp);
    else if (method === 8) data = zlib.inflateRawSync(comp);
    else continue;
    const safe = base.replace(/[<>:"/\\|?*\x00-\x1f]/g, '_');
    fs.writeFileSync(path.join(destDir, safe), data);
    written.push({ name: safe.replace(/\.[a-z0-9]+$/i, ''), file: safe, size: data.length });
  }
  const numKey = (name) => {
    const m = /(\d+)/g; const parts = []; let x;
    while ((x = m.exec(name))) parts.push(parseInt(x[1], 10));
    return parts;
  };
  written.sort((a, b) => {
    const ka = numKey(a.name), kb = numKey(b.name);
    for (let i = 0; i < Math.max(ka.length, kb.length); i++) {
      const d = (ka[i] ?? 0) - (kb[i] ?? 0);
      if (d) return d;
    }
    return a.name.localeCompare(b.name);
  });
  return written;
}
async function vaultRunJob(job) {
  const idx = vaultLoadIndex();
  const existing = idx.items.find((i) => i.sourceUrl === job.url);
  if (existing) {
    job.state = 'done'; job.itemId = existing.id; job.note = 'Already on the PC.';
    return;
  }
  job.state = 'downloading';
  const incoming = path.join(VAULT_DIR, '.incoming');
  fs.mkdirSync(incoming, { recursive: true });
  const tmpFile = path.join(incoming, job.id + '.bin');
  const r = await fetch(job.url, {
    headers: {
      Cookie: job.cookie || '',
      'User-Agent': 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1',
    },
    redirect: 'follow',
  });
  const finalUrl = r.url || '';
  const ctype = (r.headers.get('content-type') || '').toLowerCase();
  if (!r.ok || finalUrl.includes('/login') || (ctype.includes('text/html') && !r.headers.get('content-disposition'))) {
    job.state = 'needs-login';
    job.error = 'The Vault sent a login page — the session has expired.';
    try { await r.body.cancel(); } catch { /* drained */ }
    return;
  }
  const sink = fs.createWriteStream(tmpFile);
  await streamPipeline(Readable.fromWeb(r.body), sink);
  const buf = fs.readFileSync(tmpFile);
  job.state = 'unpacking';
  const itemId = job.id;
  const itemDir = path.join(VAULT_DIR, itemId);
  fs.mkdirSync(itemDir, { recursive: true });
  let episodes = [];
  const isZip = buf.length > 4 && buf[0] === 0x50 && buf[1] === 0x4b && buf[2] === 0x03 && buf[3] === 0x04;
  if (isZip) {
    episodes = unzipAudio(buf, itemDir).map((e, i) => ({ id: 'e' + i, ...e }));
    if (!episodes.length) throw new Error('The ZIP held no audio files');
  } else {
    const cd = r.headers.get('content-disposition') || '';
    const fm = /filename\*?=(?:UTF-8'')?"?([^";]+)"?/i.exec(cd);
    let fname = fm ? decodeURIComponent(fm[1]) : ('vault-' + itemId + '.mp3');
    if (!VAULT_AUDIO_EXTS.has(extOf(fname.toLowerCase()))) fname += '.mp3';
    const safe = fname.replace(/[<>:"/\\|?*\x00-\x1f]/g, '_');
    fs.writeFileSync(path.join(itemDir, safe), buf);
    episodes = [{ id: 'e0', name: safe.replace(/\.[a-z0-9]+$/i, ''), file: safe, size: buf.length }];
  }
  fs.rmSync(tmpFile, { force: true });
  const item = {
    id: itemId, title: job.title, type: job.type, season: job.season ?? null,
    label: job.label || '', tmdbId: job.tmdbId ?? null, sourceUrl: job.url,
    addedAt: Date.now(), episodes,
  };
  idx.items.unshift(item);
  vaultSaveIndex(idx);
  job.state = 'done'; job.itemId = itemId;
}

// --- Newly described (2026-12-08): titles that most recently
// gained audio description, per the Audio Description Project.
// ADP's directory search cannot be ordered by add date (its
// sortable columns are title, release year and type only —
// order=created / sort_by=created are silently ignored), so
// the candidates come from ADP's own weekly "Newest AD Titles"
// page (adp.acb.org/newest-ad-titles): the titles added in the
// last ~7 days, grouped under the provider that added them.
// Each candidate is then run through the same ADP matcher the
// title route uses, so its services list is the title's full
// ADP listing — not just the provider whose section it was
// found under — and its TMDB id is resolved through TMDB
// search (the newest page carries no IMDb ids, so matching is
// the matcher's fallback: normalized title + type + year ±1).
// The page states one date window for the whole batch and
// gives no finer ordering, so items keep the page's published
// order. Cache / single-flight / soft budget mirror Popular.
const NEWLY_CACHE_FILE = path.join(DATA_DIR, 'newly-cache.json');
const NEWLY_TTL_MS = 24 * 3600e3;
const NEWLY_CAP = 25;
const NEWLY_SOFT_BUDGET_MS = 60e3;

let newlyMem = null;   // { at, movies, shows }
let newlyBuild = null; // in-flight build promise, with .state

async function loadNewlyCache() {
  if (newlyMem) return newlyMem;
  try {
    const parsed = JSON.parse(await fs.promises.readFile(NEWLY_CACHE_FILE, 'utf8'));
    if (parsed && parsed.at && Array.isArray(parsed.movies) && Array.isArray(parsed.shows)) {
      newlyMem = { at: parsed.at, movies: parsed.movies, shows: parsed.shows };
    }
  } catch { /* no cache yet */ }
  return newlyMem;
}
async function saveNewlyCache(data) {
  newlyMem = data;
  try {
    await fs.promises.mkdir(DATA_DIR, { recursive: true });
    await fs.promises.writeFile(NEWLY_CACHE_FILE, JSON.stringify(data));
  } catch { /* cache is best-effort */ }
}
// The newest page is a set of "<h3>{Provider} added N titles:</h3>"
// sections, each followed by a <ul> of "<li>Title [YYYY Movie|
// Series, ...]</li>" items (the title may be wrapped in a link
// to the provider's store page). Only the first <ul> after each
// such header belongs to the section — the rest of the page is
// site furniture full of unrelated <li>s.
function parseNewestPage(html) {
  const out = [];
  const sections = String(html).split(/<h3>/i);
  for (let i = 1; i < sections.length; i++) {
    const sec = sections[i];
    const headEnd = sec.indexOf('</h3>');
    if (headEnd < 0) continue;
    if (!/added\s+\d+\s+titles?:\s*$/.test(stripTags(sec.slice(0, headEnd)))) continue;
    const ulStart = sec.indexOf('<ul', headEnd);
    const ulEnd = sec.indexOf('</ul>', headEnd);
    if (ulStart < 0 || ulEnd < 0 || ulEnd < ulStart) continue;
    const items = sec.slice(ulStart, ulEnd).match(/<li>[\s\S]*?<\/li>/g) || [];
    for (const li of items) {
      const m = /^(.*?)\s*\[(\d{4})\s+(Movie|Series)\b/.exec(stripTags(li));
      if (!m || !m[1].trim()) continue;
      out.push({ title: m[1].trim(), year: +m[2], type: m[3] === 'Series' ? 'tv' : 'movie' });
    }
  }
  return out;
}
async function tmdbResolveNewly(title, type, year) {
  const tries = [];
  if (year) {
    tries.push(type === 'movie'
      ? { query: title, year: String(year) }
      : { query: title, first_air_date_year: String(year) });
  }
  tries.push({ query: title });
  for (const params of tries) {
    let j;
    try { j = await tmdbFetch('/search/' + type, params); } catch { continue; }
    let best = null;
    for (const r of j.results || []) {
      const rt = r.title || r.name || '';
      const ro = r.original_title || r.original_name || '';
      if (normTitle(rt) !== normTitle(title) && normTitle(ro) !== normTitle(title)) continue;
      const date = r.release_date || r.first_air_date || '';
      const ry = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
      if (year && ry && Math.abs(year - ry) > 1) continue;
      const diff = year && ry ? Math.abs(year - ry) : 0;
      if (!best || diff < best.diff) best = { id: r.id, title: rt, year: ry, diff, posterPath: r.poster_path || null, backdropPath: r.backdrop_path || null };
      if (diff === 0) break;
    }
    if (best) return best;
  }
  return null;
}
async function buildNewly(progress) {
  let html;
  try { html = await fetchText('https://adp.acb.org/newest-ad-titles', 25000); }
  catch { return null; } // ADP unreachable: caller falls back to cache/empty
  const candidates = [];
  const seen = new Set();
  for (const c of parseNewestPage(html)) {
    // A title added on two providers in the same week appears
    // once per provider section; it is one addition.
    const k = normTitle(c.title) + '|' + c.type + '|' + (c.year || '');
    if (seen.has(k)) continue;
    seen.add(k);
    candidates.push(c);
  }
  // Zero candidates means the page's shape changed, not that
  // nothing was described this week — refuse to cache it.
  if (!candidates.length) return null;
  const buildType = async (type) => {
    const kept = [];
    for (const c of candidates) {
      if (c.type !== type) continue;
      if (kept.length >= NEWLY_CAP) break;
      let adp;
      try { adp = await adpLookup({ title: c.title, originalTitle: '', type, year: c.year, imdbId: null }); }
      catch { continue; }
      if (adp.status !== 'found' || !adp.services || !adp.services.length) continue;
      const resolved = await tmdbResolveNewly(c.title, type, c.year);
      if (!resolved) continue;
      kept.push({
        tmdbId: resolved.id,
        title: resolved.title || c.title,
        year: resolved.year !== null && resolved.year !== undefined ? resolved.year : c.year,
        services: adp.services,
        posterPath: resolved.posterPath || null,
        backdropPath: resolved.backdropPath || null,
      });
      if (type === 'movie') progress.movies = kept.slice();
      else progress.shows = kept.slice();
    }
    return kept;
  };
  const [movies, shows] = await Promise.all([buildType('movie'), buildType('tv')]);
  const data = { at: Date.now(), movies, shows };
  await saveNewlyCache(data);
  return data;
}
async function adscoutNewlyDescribed() {
  const cached = await loadNewlyCache();
  if (cached && Date.now() - cached.at < NEWLY_TTL_MS) {
    return { movies: cached.movies, shows: cached.shows };
  }
  if (!newlyBuild) {
    const state = { progress: { movies: [], shows: [] }, done: false, result: undefined };
    const p = buildNewly(state.progress)
      .then((d) => { state.result = d; })
      .catch(() => { state.result = null; })
      .finally(() => { state.done = true; if (newlyBuild === p) newlyBuild = null; });
    p.state = state;
    newlyBuild = p;
  }
  const build = newlyBuild;
  const deadline = Date.now() + NEWLY_SOFT_BUDGET_MS;
  while (!build.state.done && Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 2000));
  }
  if (build.state.done) {
    if (build.state.result) {
      return { movies: build.state.result.movies, shows: build.state.result.shows };
    }
    // Build failed (e.g. ADP unreachable): stale cache if we
    // have one, otherwise honest empty lists.
    const stale = await loadNewlyCache();
    if (stale) return { movies: stale.movies, shows: stale.shows };
    return { movies: [], shows: [] };
  }
  // Soft budget exceeded: partial lists now; the build keeps
  // running and its result is cached for the next call.
  return { movies: build.state.progress.movies, shows: build.state.progress.shows };
}

// --- Browse (2.0): TMDB's genre lists + discover, and an
// AD-confirmed variant that runs discover candidates through
// the ADP matcher the way Popular does (disk-cached 24 h per
// type+genre, single-flight, soft budget).
const genreCache = { at: 0, movie: null, tv: null };
const GENRE_TTL_MS = 7 * 24 * 3600e3;
async function adscoutGenres() {
  if (genreCache.movie && Date.now() - genreCache.at < GENRE_TTL_MS) {
    return { movie: genreCache.movie, tv: genreCache.tv };
  }
  const [m, t] = await Promise.all([
    tmdbFetch('/genre/movie/list', {}),
    tmdbFetch('/genre/tv/list', {}),
  ]);
  genreCache.movie = (m.genres || []).map((g) => ({ id: g.id, name: g.name }));
  genreCache.tv = (t.genres || []).map((g) => ({ id: g.id, name: g.name }));
  genreCache.at = Date.now();
  return { movie: genreCache.movie, tv: genreCache.tv };
}

function browseRow(r, type) {
  const date = r.release_date || r.first_air_date || '';
  return {
    tmdbId: r.id, type,
    title: r.title || r.name || '',
    year: /^\d{4}/.test(date) ? +date.slice(0, 4) : null,
    overview: r.overview || '',
    posterPath: r.poster_path || null,
    backdropPath: r.backdrop_path || null,
  };
}
async function adscoutBrowse(type, genreId, sort, page) {
  const today = new Date().toISOString().slice(0, 10);
  const params = { with_genres: String(genreId), page: String(page) };
  if (sort === 'alpha') {
    params.sort_by = type === 'tv' ? 'name.asc' : 'original_title.asc';
    params['vote_count.gte'] = '10';
  } else if (sort === 'newest') {
    params.sort_by = type === 'tv' ? 'first_air_date.desc' : 'primary_release_date.desc';
    if (type === 'tv') params['first_air_date.lte'] = today; else params['primary_release_date.lte'] = today;
    params['vote_count.gte'] = '5';
  } else {
    params.sort_by = 'popularity.desc';
  }
  const j = await tmdbFetch('/discover/' + type, params);
  return {
    page: j.page || page, totalPages: j.total_pages || 1,
    results: (j.results || []).map((r) => browseRow(r, type)),
  };
}

const BROWSE_AD_CACHE_FILE = path.join(DATA_DIR, 'browse-ad-cache.json');
const BROWSE_AD_TTL_MS = 24 * 3600e3;
const BROWSE_AD_CAP = 25;
const BROWSE_AD_SOFT_BUDGET_MS = 60e3;
let browseAdMem = null; // { entries: { key: { at, items } } }
const browseAdBuilds = new Map(); // key -> promise with .state
async function loadBrowseAdCache() {
  if (browseAdMem) return browseAdMem;
  try {
    const parsed = JSON.parse(await fs.promises.readFile(BROWSE_AD_CACHE_FILE, 'utf8'));
    browseAdMem = parsed && parsed.entries ? parsed : { entries: {} };
  } catch { browseAdMem = { entries: {} }; }
  return browseAdMem;
}
async function saveBrowseAdCache() {
  try {
    await fs.promises.mkdir(DATA_DIR, { recursive: true });
    await fs.promises.writeFile(BROWSE_AD_CACHE_FILE, JSON.stringify(browseAdMem));
  } catch { /* best-effort */ }
}
async function buildBrowseAd(type, genreId, progress) {
  const out = [];
  for (const page of [1, 2, 3]) {
    if (out.length >= BROWSE_AD_CAP) break;
    let j;
    try {
      j = await tmdbFetch('/discover/' + type, { with_genres: String(genreId), sort_by: 'popularity.desc', page: String(page) });
    } catch { return null; }
    for (const r of j.results || []) {
      if (out.length >= BROWSE_AD_CAP) break;
      const date = r.release_date || r.first_air_date || '';
      const title = r.title || r.name || '';
      const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
      let imdbId = null;
      try {
        const ids = await tmdbFetch('/' + type + '/' + r.id + '/external_ids', {});
        imdbId = ids && ids.imdb_id ? ids.imdb_id : null;
      } catch { /* matcher falls back to title + year */ }
      let adp;
      try {
        adp = await adpLookup({ title, originalTitle: r.original_title || r.original_name || '', type, year, imdbId });
      } catch { continue; }
      if (adp.status === 'found' && adp.services && adp.services.length) {
        out.push({ tmdbId: r.id, type, title, year, overview: r.overview || '', services: adp.services, posterPath: r.poster_path || null, backdropPath: r.backdrop_path || null });
        progress.items = out.slice();
      }
    }
  }
  return out;
}
async function adscoutBrowseAd(type, genreId) {
  const key = type + '|' + genreId;
  const cache = await loadBrowseAdCache();
  const hit = cache.entries[key];
  if (hit && Date.now() - hit.at < BROWSE_AD_TTL_MS) return { items: hit.items };
  if (!browseAdBuilds.has(key)) {
    const state = { progress: { items: [] }, done: false, result: undefined };
    const p = buildBrowseAd(type, genreId, state.progress)
      .then((d) => { state.result = d; })
      .catch(() => { state.result = null; })
      .finally(() => { state.done = true; if (browseAdBuilds.get(key) === p) browseAdBuilds.delete(key); });
    p.state = state;
    browseAdBuilds.set(key, p);
  }
  const build = browseAdBuilds.get(key);
  const deadline = Date.now() + BROWSE_AD_SOFT_BUDGET_MS;
  while (!build.state.done && Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 2000));
  }
  if (build.state.done) {
    if (build.state.result) {
      cache.entries[key] = { at: Date.now(), items: build.state.result };
      saveBrowseAdCache();
      return { items: build.state.result };
    }
    if (hit) return { items: hit.items };
    return { items: [] };
  }
  return { items: build.state.progress.items };
}

// ---------- HTTP server ----------
// The web UI (public/) is served without a key: it is only the
// page shell. The page itself asks for the bridge key and sends
// it as X-Bridge-Key on every API call, like the app does.
const PUBLIC_DIR = path.join(__dirname, 'public');
const STATIC_FILES = {
  '/': ['index.html', 'text/html; charset=utf-8'],
  '/index.html': ['index.html', 'text/html; charset=utf-8'],
  '/app.js': ['app.js', 'text/javascript; charset=utf-8'],
  '/style.css': ['style.css', 'text/css; charset=utf-8'],
};
function sendStatic(res, file, contentType) {
  fs.readFile(path.join(PUBLIC_DIR, file), (err, data) => {
    if (err) return sendJson(res, 404, { error: 'Not found' });
    res.writeHead(200, { 'Content-Type': contentType, 'Content-Length': data.length });
    res.end(data);
  });
}

const server = http.createServer(async (req, res) => {
  try {
    const url = new URL(req.url, 'http://bridge');
    const p = url.pathname;
    res.on('finish', () => {
      console.log(`${new Date().toISOString()} ${req.method} ${p} -> ${res.statusCode}`);
    });

    if (p === '/health') return sendJson(res, 200, { ok: true });
    if (req.method === 'GET' && STATIC_FILES[p]) {
      const [file, contentType] = STATIC_FILES[p];
      return sendStatic(res, file, contentType);
    }
    if (req.headers['x-bridge-key'] !== BRIDGE_KEY) {
      return sendJson(res, 401, { error: 'Bad bridge key' });
    }

    if (req.method === 'GET' && p === '/adscout/search') {
      const q = (url.searchParams.get('q') || '').trim();
      if (!q) return sendJson(res, 400, { error: 'Missing q' });
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, { results: await adscoutSearch(q) });
      } catch (e) {
        return sendJson(res, 502, { error: 'TMDB search failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/title') {
      const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
      const type = url.searchParams.get('type') || '';
      if (!Number.isFinite(tmdbId) || (type !== 'movie' && type !== 'tv')) {
        return sendJson(res, 400, { error: 'Need tmdbId (number) and type (movie|tv)' });
      }
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      // Region for the TMDB watch-providers lookup: a
      // two-letter country code, US when absent or malformed.
      const regionRaw = (url.searchParams.get('region') || 'US').toUpperCase();
      const region = /^[A-Z]{2}$/.test(regionRaw) ? regionRaw : 'US';
      try {
        return sendJson(res, 200, await adscoutTitle(tmdbId, type, region));
      } catch (e) {
        return sendJson(res, 502, { error: 'Title lookup failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/season') {
      const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
      const seasonRaw = url.searchParams.get('season');
      const season = seasonRaw === null || seasonRaw.trim() === '' ? NaN : Number(seasonRaw);
      if (!Number.isFinite(tmdbId) || !Number.isInteger(season) || season < 0) {
        return sendJson(res, 400, { error: 'Need tmdbId (number) and season (integer >= 0)' });
      }
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutSeason(tmdbId, season));
      } catch (e) {
        return sendJson(res, 502, { error: 'Season lookup failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/popular') {
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutPopular());
      } catch (e) {
        return sendJson(res, 502, { error: 'Popular lookup failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/newly-described') {
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutNewlyDescribed());
      } catch (e) {
        return sendJson(res, 502, { error: 'Newly described lookup failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/genres') {
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutGenres());
      } catch (e) {
        return sendJson(res, 502, { error: 'Genre lookup failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/browse') {
      const type = url.searchParams.get('type') || '';
      const genreId = parseInt(url.searchParams.get('genre') || '', 10);
      const sortRaw = url.searchParams.get('sort') || 'popular';
      const sort = ['popular', 'alpha', 'newest'].includes(sortRaw) ? sortRaw : 'popular';
      const pageRaw = parseInt(url.searchParams.get('page') || '1', 10);
      const page = Number.isFinite(pageRaw) && pageRaw >= 1 ? pageRaw : 1;
      if ((type !== 'movie' && type !== 'tv') || !Number.isFinite(genreId)) {
        return sendJson(res, 400, { error: 'Need type (movie|tv) and genre (id)' });
      }
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutBrowse(type, genreId, sort, page));
      } catch (e) {
        return sendJson(res, 502, { error: 'Browse failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/browse-ad') {
      const type = url.searchParams.get('type') || '';
      const genreId = parseInt(url.searchParams.get('genre') || '', 10);
      if ((type !== 'movie' && type !== 'tv') || !Number.isFinite(genreId)) {
        return sendJson(res, 400, { error: 'Need type (movie|tv) and genre (id)' });
      }
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, await adscoutBrowseAd(type, genreId));
      } catch (e) {
        return sendJson(res, 502, { error: 'AD browse failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/recommendations') {
      const type = url.searchParams.get('type') || '';
      const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
      if ((type !== 'movie' && type !== 'tv') || !Number.isFinite(tmdbId)) {
        return sendJson(res, 400, { error: 'Need tmdbId and type (movie|tv)' });
      }
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, { items: await adscoutRecommendations(tmdbId, type) });
      } catch (e) {
        return sendJson(res, 502, { error: 'Recommendations failed: ' + e.message });
      }
    }
    if (req.method === 'GET' && p === '/adscout/show-updates') {
      const ids = (url.searchParams.get('ids') || '')
        .split(',').map((x) => parseInt(x, 10)).filter((n) => Number.isFinite(n) && n > 0);
      if (!tmdbKey()) return sendJson(res, 500, { error: 'TMDB key not configured on bridge' });
      try {
        return sendJson(res, 200, { shows: await adscoutShowUpdates(ids) });
      } catch (e) {
        return sendJson(res, 502, { error: 'Show updates failed: ' + e.message });
      }
    }
    if (req.method === 'POST' && p === '/adscout/vault-fetch') {
      const body = await readBody(req);
      const dlUrl = String(body.url || '');
      if (!/^https:\/\/audiovault\.net\/download\/\d+$/.test(dlUrl)) {
        return sendJson(res, 400, { error: 'Need an audiovault.net download URL' });
      }
      const job = {
        id: 'v' + Date.now().toString(36) + Math.floor(Math.random() * 1e4).toString(36),
        url: dlUrl,
        cookie: String(body.cookie || ''),
        title: String(body.title || 'Audio Vault download'),
        type: body.type === 'movie' ? 'movie' : 'tv',
        season: Number.isFinite(body.season) ? body.season : null,
        label: String(body.label || ''),
        tmdbId: Number.isFinite(body.tmdbId) ? body.tmdbId : null,
        state: 'queued', error: null, itemId: null, note: null, at: Date.now(),
      };
      vaultJobs.set(job.id, job);
      if (vaultJobs.size > 50) vaultJobs.delete(vaultJobs.keys().next().value);
      vaultRunJob(job).catch((e) => { job.state = 'failed'; job.error = e.message; });
      return sendJson(res, 200, { jobId: job.id });
    }
    if (req.method === 'GET' && p === '/adscout/vault-jobs') {
      const jobs = [...vaultJobs.values()].slice(-20).reverse()
        .map((j) => ({ id: j.id, title: j.title, label: j.label || '', state: j.state, error: j.error, note: j.note, itemId: j.itemId, at: j.at, url: j.url || null, type: j.type || 'tv', season: j.season ?? null, tmdbId: j.tmdbId ?? null }));
      return sendJson(res, 200, { jobs });
    }
    if (req.method === 'GET' && p === '/adscout/vault-library') {
      return sendJson(res, 200, { items: vaultLoadIndex().items.map(vaultPublicItem) });
    }
    if (req.method === 'GET' && p === '/adscout/vault-stream') {
      const item = vaultLoadIndex().items.find((i) => i.id === url.searchParams.get('item'));
      const ep = item && item.episodes.find((e) => e.id === url.searchParams.get('ep'));
      if (!item || !ep) return sendJson(res, 404, { error: 'Not in the vault library' });
      const full = path.join(VAULT_DIR, item.id, ep.file);
      let stat;
      try { stat = fs.statSync(full); } catch { return sendJson(res, 404, { error: 'File missing' }); }
      const type = MIME[extOf(ep.file)] || 'application/octet-stream';
      const range = req.headers.range;
      if (range) {
        const m = /bytes=(\d*)-(\d*)/.exec(range);
        if (m) {
          let start = m[1] === '' ? 0 : parseInt(m[1], 10);
          let end = m[2] === '' ? stat.size - 1 : parseInt(m[2], 10);
          if (isNaN(start) || start < 0) start = 0;
          if (isNaN(end) || end >= stat.size) end = stat.size - 1;
          if (start > end) return sendJson(res, 416, { error: 'Bad range' });
          res.writeHead(206, {
            'Content-Type': type, 'Content-Length': end - start + 1,
            'Content-Range': `bytes ${start}-${end}/${stat.size}`, 'Accept-Ranges': 'bytes',
          });
          return fs.createReadStream(full, { start, end }).pipe(res);
        }
      }
      res.writeHead(200, { 'Content-Type': type, 'Content-Length': stat.size, 'Accept-Ranges': 'bytes' });
      return fs.createReadStream(full).pipe(res);
    }
    if (req.method === 'POST' && p === '/adscout/vault-delete-episode') {
      const body = await readBody(req);
      const idx = vaultLoadIndex();
      const item = idx.items.find((i) => i.id === String(body.id || ''));
      if (!item) return sendJson(res, 404, { error: 'Not in the vault library' });
      const ex = item.episodes.findIndex((e) => e.id === String(body.ep || ''));
      if (ex < 0) return sendJson(res, 404, { error: 'Episode not in the vault library' });
      const [ep] = item.episodes.splice(ex, 1);
      fs.rmSync(path.join(VAULT_DIR, item.id, ep.file), { force: true });
      if (!item.episodes.length) {
        idx.items.splice(idx.items.indexOf(item), 1);
        fs.rmSync(path.join(VAULT_DIR, item.id), { recursive: true, force: true });
      }
      vaultSaveIndex(idx);
      return sendJson(res, 200, { ok: true });
    }
    if (req.method === 'POST' && p === '/adscout/vault-delete') {
      const body = await readBody(req);
      const idx = vaultLoadIndex();
      const ix = idx.items.findIndex((i) => i.id === String(body.id || ''));
      if (ix < 0) return sendJson(res, 404, { error: 'Not in the vault library' });
      const [gone] = idx.items.splice(ix, 1);
      vaultSaveIndex(idx);
      fs.rmSync(path.join(VAULT_DIR, gone.id), { recursive: true, force: true });
      return sendJson(res, 200, { ok: true });
    }
    return sendJson(res, 404, { error: 'Unknown route' });
  } catch (e) {
    return sendJson(res, e.status || 502, { error: e.message || 'Bridge error' });
  }
});

// Node's default keepAliveTimeout is 5 s: the server silently
// closes pooled connections the phone's loader still thinks are
// alive, and the next response is lost on the dead connection.
// Hold connections open far longer instead.
server.keepAliveTimeout = 120000;
server.headersTimeout = 125000;
fs.mkdirSync(DATA_DIR, { recursive: true });
server.listen(PORT, '0.0.0.0', () => {
  console.log(`yapbuster-bridge listening on ${PORT}, data dir ${DATA_DIR}`);
});
