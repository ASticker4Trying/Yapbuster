// Yapbuster bridge — Cloudflare Worker edition.
// The same data service as the Node bridge in the parent folder,
// ported to the Cloudflare Workers fetch model so it can run on
// Cloudflare's free tier with no computer of your own.
// Answers, for any movie or show: does it have audio description,
// where, and what's the best way to watch it?
// - TMDB: title identity, search, episode lists, popularity.
// - Audio Description Project (acb.org/adp): which services carry AD.
// - Audio Vault (audiovault.net): downloadable described versions.
// - Optional AIOStreams: best AD-tagged stream in your own Stremio
//   setup (only when AIOSTREAMS_UUID + AIOSTREAMS_TOKEN are set).
// Config is all secrets/variables on the Worker:
//   BRIDGE_KEY        required: the key the app must send
//   TMDB_KEY          required: your free TMDB API key (v3 or v4)
//   AIOSTREAMS_UUID   optional: your AIOStreams config UUID
//   AIOSTREAMS_TOKEN  optional: your AIOStreams manifest token
//   AIOSTREAMS_BASE   optional: where AIOStreams lives
//                     (default https://localhost:3000)
// Caches: if a KV namespace is bound as AD_CACHE, the durable
// caches (ADP lookups, the Popular and Newly Described lists,
// the AD browse lists) live there with a ~24 h TTL, under the
// same names the Node version uses for its files.
// Without KV they live in memory only and the bridge still works —
// it just re-checks its sources more often. Episode lists and
// Audio Vault lookups are memory-cached either way, like the
// Node version.
// Not in this edition: the Audio Vault download routes
// (vault-fetch, vault-library, vault-jobs, vault-stream,
// vault-delete, vault-delete-episode). They download files
// onto a disk and keep them there, which a Worker cannot
// do; they live in the computer bridge in the parent
// folder. On this bridge the app still reports which
// titles Audio Vault has — it just cannot fetch the
// files themselves.
// Every source degrades to status "unavailable" on any failure —
// never a fabricated answer.

// ---------- per-isolate state (the Node version's module state) ----------
const state = {
  tmdbParsed: undefined, // { raw, key } — key parse cache
  adpCache: null,        // { entries: {} }
  vaultCache: new Map(),
  seasonCache: new Map(),
  popularMem: null,      // { at, movies, shows }
  popularBuild: null,    // in-flight build promise, with .state
  recCache: new Map(),        // title -> { at, items } (recommendations)
  showUpdateCache: new Map(), // tmdbId -> { at, data }
  genreCache: { at: 0, movie: null, tv: null },
  newlyMem: null,            // { at, movies, shows }
  newlyBuild: null,          // in-flight build promise, with .state
  browseAdMem: null,         // { entries: { key: { at, items } } }
  browseAdBuilds: new Map(), // key -> in-flight build promise, with .state
};

function makeCfg(env) {
  return {
    bridgeKey: env.BRIDGE_KEY || '',
    tmdbRaw: (env.TMDB_KEY || '').trim(),
    aioBase: (env.AIOSTREAMS_BASE || 'https://localhost:3000').replace(/\/$/, ''),
    aioUuid: (env.AIOSTREAMS_UUID || '').trim(),
    aioToken: (env.AIOSTREAMS_TOKEN || '').trim(),
    kv: env.AD_CACHE || null,
  };
}

function json(status, obj) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

// ---------- TMDB ----------
function tmdbKey(cfg) {
  if (state.tmdbParsed && state.tmdbParsed.raw === cfg.tmdbRaw) return state.tmdbParsed.key;
  const raw = cfg.tmdbRaw;
  const hex = (raw.match(/\b[0-9a-f]{32}\b/i) || [])[0];
  const jwt = (raw.match(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/) || [])[0];
  const key = hex ? { v3: hex } : jwt ? { v4: jwt } : null;
  state.tmdbParsed = { raw, key };
  return key;
}
async function tmdbFetch(C, pathQ, params) {
  const k = tmdbKey(C.cfg);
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
function aioCreds(cfg) {
  return cfg.aioUuid && cfg.aioToken ? { uuid: cfg.aioUuid, token: cfg.aioToken } : null;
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
// directory search, parsed and cached for ~24 h (KV when bound,
// memory either way). Matching is by IMDb id first, then
// normalized title + type + year.
const ADP_TTL_MS = 24 * 3600e3;
const KV_TTL_SECONDS = 24 * 3600;
async function loadAdpCache(C) {
  if (state.adpCache) return state.adpCache;
  state.adpCache = { entries: {} };
  if (C.cfg.kv) {
    try {
      const parsed = await C.cfg.kv.get('adp-cache.json', 'json');
      if (parsed && parsed.entries) state.adpCache = parsed;
    } catch { /* cache is best-effort */ }
  }
  return state.adpCache;
}
function saveAdpCache(C) {
  if (!C.cfg.kv || !state.adpCache) return;
  const body = JSON.stringify(state.adpCache);
  // Fire-and-forget, like the Node version's file write — but a
  // Worker must register background work with waitUntil or it may
  // be dropped when the response finishes.
  C.ctx.waitUntil(C.cfg.kv.put('adp-cache.json', body, { expirationTtl: KV_TTL_SECONDS }).catch(() => {}));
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
async function adpLookup(C, { title, originalTitle, type, year, imdbId }) {
  const cache = await loadAdpCache(C);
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
    saveAdpCache(C);
  }
  return result;
}

// ---------- Audio Vault ----------
// The site's own search (per movie/show listing); rows are one
// downloadable version each. "Found" verdicts are cached ~1 h
// in memory; "none" verdicts only 10 minutes, so a transient
// miss heals on its own.
const VAULT_TTL_MS = 3600e3;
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

async function vaultLookup(C, { title, type, year }) {
  const key = normTitle(title) + '|' + type + '|' + (year || '');
  const hit = state.vaultCache.get(key);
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
  if (result.status === 'found') state.vaultCache.set(key, { at: Date.now(), result, ttl: VAULT_TTL_MS });
  else if (result.status === 'none') state.vaultCache.set(key, { at: Date.now(), result, ttl: 600e3 });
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
async function stremioLookup(C, imdbId, type) {
  const unavailable = { status: 'unavailable', bestName: null };
  if (!imdbId) return unavailable;
  const creds = aioCreds(C.cfg);
  if (!creds) return unavailable;
  const kind = type === 'tv' ? 'series' : 'movie';
  const ids = type === 'tv' ? [imdbId, imdbId + ':1:1'] : [imdbId];
  let sawStreams = false;
  for (const id of ids) {
    let j;
    try {
      const r = await fetch(`${C.cfg.aioBase}/stremio/${creds.uuid}/${creds.token}/stream/${kind}/${id}.json`,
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
async function adscoutSearch(C, q) {
  const j = await tmdbFetch(C, '/search/multi', { query: q });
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
async function adscoutTitle(C, tmdbId, type, region) {
  const reg = region || 'US';
  const d = await tmdbFetch(C, '/' + type + '/' + tmdbId, { append_to_response: 'external_ids' });
  const date = d.release_date || d.first_air_date || '';
  const title = d.title || d.name || '';
  const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
  const imdbId = (d.external_ids && d.external_ids.imdb_id) || d.imdb_id || null;
  const seasons = type === 'tv' ? (typeof d.number_of_seasons === 'number' ? d.number_of_seasons : null) : null;
  const wrap = (p, fallback) => p.catch(() => fallback);
  const [adp, vault, stremio, providers] = await Promise.all([
    wrap(adpLookup(C, { title, originalTitle: d.original_title || d.original_name || '', type, year, imdbId }), { status: 'unavailable', services: [] }),
    wrap(vaultLookup(C, { title, type, year }), { status: 'unavailable', versions: [] }),
    wrap(stremioLookup(C, imdbId, type), { status: 'unavailable', bestName: null }),
    wrap(adscoutProviders(C, tmdbId, type, reg), { region: reg, status: 'unavailable', flatrate: [], ads: [], rent: [], buy: [] }),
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

// Regional watch providers (TMDB /{type}/{id}/watch/providers):
// availability only \u2014 TMDB does not say whether the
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
async function adscoutProviders(C, tmdbId, type, region) {
  const key = tmdbId + '|' + type + '|' + region;
  const hit = providersCache.get(key);
  if (hit && Date.now() - hit.at < PROVIDERS_TTL_MS) return hit.result;
  const j = await tmdbFetch(C, '/' + type + '/' + tmdbId + '/watch/providers', {});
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
const SEASON_TTL_MS = 24 * 3600e3;
async function adscoutSeason(C, tmdbId, season) {
  const key = tmdbId + '|' + season;
  const hit = state.seasonCache.get(key);
  if (hit && Date.now() - hit.at < SEASON_TTL_MS) return hit.result;
  const d = await tmdbFetch(C, '/tv/' + tmdbId + '/season/' + season, {});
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
  state.seasonCache.set(key, { at: Date.now(), result });
  return result;
}

// Popular with AD: TMDB's popular movies and shows (pages 1-2
// each, TMDB's order), filtered through the same ADP matcher the
// title route uses. The finished lists are cached for 24 h (KV
// when bound, memory either way). A cold build can run long
// (dozens of ADP lookups), so a caller waits at most ~60 s and
// then gets the partial lists while the build finishes in the
// background for next time — on a Worker the build is kept alive
// past the response with ctx.waitUntil. Single-flight:
// concurrent callers share one build.
const POPULAR_TTL_MS = 24 * 3600e3;
const POPULAR_CAP = 25;
const POPULAR_SOFT_BUDGET_MS = 60e3;

async function loadPopularCache(C) {
  if (state.popularMem) return state.popularMem;
  if (C.cfg.kv) {
    try {
      const parsed = await C.cfg.kv.get('popular-cache.json', 'json');
      if (parsed && parsed.at && Array.isArray(parsed.movies) && Array.isArray(parsed.shows)) {
        state.popularMem = { at: parsed.at, movies: parsed.movies, shows: parsed.shows };
      }
    } catch { /* no cache yet */ }
  }
  return state.popularMem;
}
async function savePopularCache(C, data) {
  state.popularMem = data;
  if (C.cfg.kv) {
    try {
      await C.cfg.kv.put('popular-cache.json', JSON.stringify(data), { expirationTtl: KV_TTL_SECONDS });
    } catch { /* cache is best-effort */ }
  }
}
async function tmdbPopularCandidates(C, type) {
  const out = [];
  for (const page of [1, 2]) {
    const j = await tmdbFetch(C, '/' + type + '/popular', { page: String(page) });
    for (const r of j.results || []) out.push(r);
  }
  return out;
}
async function buildPopular(C, progress) {
  const buildType = async (type) => {
    let candidates;
    try { candidates = await tmdbPopularCandidates(C, type); }
    catch { return null; } // TMDB unreachable for this type
    const kept = [];
    for (const r of candidates) {
      if (kept.length >= POPULAR_CAP) break;
      const date = r.release_date || r.first_air_date || '';
      const title = r.title || r.name || '';
      const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
      let imdbId = null;
      try {
        const ids = await tmdbFetch(C, '/' + type + '/' + r.id + '/external_ids', {});
        imdbId = ids && ids.imdb_id ? ids.imdb_id : null;
      } catch { /* matcher falls back to title + year */ }
      let adp;
      try {
        adp = await adpLookup(C, { title, originalTitle: r.original_title || r.original_name || '', type, year, imdbId });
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
  await savePopularCache(C, data);
  return data;
}
async function adscoutPopular(C) {
  const cached = await loadPopularCache(C);
  if (cached && Date.now() - cached.at < POPULAR_TTL_MS) {
    return { movies: cached.movies, shows: cached.shows };
  }
  if (!state.popularBuild) {
    const bState = { progress: { movies: [], shows: [] }, done: false, result: undefined };
    const p = buildPopular(C, bState.progress)
      .then((d) => { bState.result = d; })
      .catch(() => { bState.result = null; })
      .finally(() => { bState.done = true; if (state.popularBuild === p) state.popularBuild = null; });
    p.state = bState;
    state.popularBuild = p;
    // Keep the build (and its cache write) alive even if this
    // request answers early with partial lists.
    C.ctx.waitUntil(p);
  }
  const build = state.popularBuild;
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
    const stale = await loadPopularCache(C);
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
async function adscoutRecommendations(C, tmdbId, type) {
  const cacheKey = type + '-' + tmdbId;
  const hit = state.recCache.get(cacheKey);
  if (hit && Date.now() - hit.at < 24 * 3600 * 1000) return hit.items;
  const merged = new Map();
  for (const kind of ['recommendations', 'similar']) {
    try {
      const j = await tmdbFetch(C, '/' + type + '/' + tmdbId + '/' + kind, { page: '1' });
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
      const ids = await tmdbFetch(C, '/' + type + '/' + r.id + '/external_ids', {});
      imdbId = ids && ids.imdb_id ? ids.imdb_id : null;
    } catch { /* matcher falls back to title + year */ }
    let adp;
    try {
      adp = await adpLookup(C, { title, originalTitle: r.original_title || r.original_name || '', type, year, imdbId });
    } catch { continue; }
    if (adp.status === 'found' && adp.services && adp.services.length) {
      items.push({ tmdbId: r.id, type, title, year, services: adp.services, posterPath: r.poster_path || null, backdropPath: r.backdrop_path || null });
    }
  }
  state.recCache.set(cacheKey, { at: Date.now(), items });
  return items;
}

// Latest aired / next announced episode per show (TMDB),
// cached 12 h in memory. The app compares against the viewer's
// watched progress to spot genuinely new episodes.
async function adscoutShowUpdates(C, ids) {
  const out = [];
  for (const id of ids.slice(0, 20)) {
    const hit = state.showUpdateCache.get(id);
    if (hit && Date.now() - hit.at < 12 * 3600 * 1000) { out.push(hit.data); continue; }
    try {
      const j = await tmdbFetch(C, '/tv/' + id, {});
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
      state.showUpdateCache.set(id, { at: Date.now(), data });
      out.push(data);
    } catch { /* skip unreachable shows */ }
  }
  return out;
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
const NEWLY_TTL_MS = 24 * 3600e3;
const NEWLY_CAP = 25;
const NEWLY_SOFT_BUDGET_MS = 60e3;


async function loadNewlyCache(C) {
  if (state.newlyMem) return state.newlyMem;
  if (C.cfg.kv) {
    try {
      const parsed = await C.cfg.kv.get('newly-cache.json', 'json');
      if (parsed && parsed.at && Array.isArray(parsed.movies) && Array.isArray(parsed.shows)) {
        state.newlyMem = { at: parsed.at, movies: parsed.movies, shows: parsed.shows };
      }
    } catch { /* no cache yet */ }
  }
  return state.newlyMem;
}
async function saveNewlyCache(C, data) {
  state.newlyMem = data;
  if (C.cfg.kv) {
    try {
      await C.cfg.kv.put('newly-cache.json', JSON.stringify(data), { expirationTtl: KV_TTL_SECONDS });
    } catch { /* cache is best-effort */ }
  }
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
async function tmdbResolveNewly(C, title, type, year) {
  const tries = [];
  if (year) {
    tries.push(type === 'movie'
      ? { query: title, year: String(year) }
      : { query: title, first_air_date_year: String(year) });
  }
  tries.push({ query: title });
  for (const params of tries) {
    let j;
    try { j = await tmdbFetch(C, '/search/' + type, params); } catch { continue; }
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
async function buildNewly(C, progress) {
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
      try { adp = await adpLookup(C, { title: c.title, originalTitle: '', type, year: c.year, imdbId: null }); }
      catch { continue; }
      if (adp.status !== 'found' || !adp.services || !adp.services.length) continue;
      const resolved = await tmdbResolveNewly(C, c.title, type, c.year);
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
  await saveNewlyCache(C, data);
  return data;
}
async function adscoutNewlyDescribed(C) {
  const cached = await loadNewlyCache(C);
  if (cached && Date.now() - cached.at < NEWLY_TTL_MS) {
    return { movies: cached.movies, shows: cached.shows };
  }
  if (!state.newlyBuild) {
    const bState = { progress: { movies: [], shows: [] }, done: false, result: undefined };
    const p = buildNewly(C, bState.progress)
      .then((d) => { bState.result = d; })
      .catch(() => { bState.result = null; })
      .finally(() => { bState.done = true; if (state.newlyBuild === p) state.newlyBuild = null; });
    p.state = bState;
    state.newlyBuild = p;
    C.ctx.waitUntil(p);
  }
  const build = state.newlyBuild;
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
    const stale = await loadNewlyCache(C);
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
const GENRE_TTL_MS = 7 * 24 * 3600e3;
async function adscoutGenres(C) {
  if (state.genreCache.movie && Date.now() - state.genreCache.at < GENRE_TTL_MS) {
    return { movie: state.genreCache.movie, tv: state.genreCache.tv };
  }
  const [m, t] = await Promise.all([
    tmdbFetch(C, '/genre/movie/list', {}),
    tmdbFetch(C, '/genre/tv/list', {}),
  ]);
  state.genreCache.movie = (m.genres || []).map((g) => ({ id: g.id, name: g.name }));
  state.genreCache.tv = (t.genres || []).map((g) => ({ id: g.id, name: g.name }));
  state.genreCache.at = Date.now();
  return { movie: state.genreCache.movie, tv: state.genreCache.tv };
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
async function adscoutBrowse(C, type, genreId, sort, page) {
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
  const j = await tmdbFetch(C, '/discover/' + type, params);
  return {
    page: j.page || page, totalPages: j.total_pages || 1,
    results: (j.results || []).map((r) => browseRow(r, type)),
  };
}

const BROWSE_AD_TTL_MS = 24 * 3600e3;
const BROWSE_AD_CAP = 25;
const BROWSE_AD_SOFT_BUDGET_MS = 60e3;
async function loadBrowseAdCache(C) {
  if (state.browseAdMem) return state.browseAdMem;
  state.browseAdMem = { entries: {} };
  if (C.cfg.kv) {
    try {
      const parsed = await C.cfg.kv.get('browse-ad-cache.json', 'json');
      if (parsed && parsed.entries) state.browseAdMem = parsed;
    } catch { /* cache is best-effort */ }
  }
  return state.browseAdMem;
}
function saveBrowseAdCache(C) {
  if (!C.cfg.kv || !state.browseAdMem) return;
  const body = JSON.stringify(state.browseAdMem);
  // Fire-and-forget via waitUntil, like the ADP cache save.
  C.ctx.waitUntil(C.cfg.kv.put('browse-ad-cache.json', body, { expirationTtl: KV_TTL_SECONDS }).catch(() => {}));
}
async function buildBrowseAd(C, type, genreId, progress) {
  const out = [];
  for (const page of [1, 2, 3]) {
    if (out.length >= BROWSE_AD_CAP) break;
    let j;
    try {
      j = await tmdbFetch(C, '/discover/' + type, { with_genres: String(genreId), sort_by: 'popularity.desc', page: String(page) });
    } catch { return null; }
    for (const r of j.results || []) {
      if (out.length >= BROWSE_AD_CAP) break;
      const date = r.release_date || r.first_air_date || '';
      const title = r.title || r.name || '';
      const year = /^\d{4}/.test(date) ? +date.slice(0, 4) : null;
      let imdbId = null;
      try {
        const ids = await tmdbFetch(C, '/' + type + '/' + r.id + '/external_ids', {});
        imdbId = ids && ids.imdb_id ? ids.imdb_id : null;
      } catch { /* matcher falls back to title + year */ }
      let adp;
      try {
        adp = await adpLookup(C, { title, originalTitle: r.original_title || r.original_name || '', type, year, imdbId });
      } catch { continue; }
      if (adp.status === 'found' && adp.services && adp.services.length) {
        out.push({ tmdbId: r.id, type, title, year, overview: r.overview || '', services: adp.services, posterPath: r.poster_path || null, backdropPath: r.backdrop_path || null });
        progress.items = out.slice();
      }
    }
  }
  return out;
}
async function adscoutBrowseAd(C, type, genreId) {
  const key = type + '|' + genreId;
  const cache = await loadBrowseAdCache(C);
  const hit = cache.entries[key];
  if (hit && Date.now() - hit.at < BROWSE_AD_TTL_MS) return { items: hit.items };
  if (!state.browseAdBuilds.has(key)) {
    const bState = { progress: { items: [] }, done: false, result: undefined };
    const p = buildBrowseAd(C, type, genreId, bState.progress)
      .then((d) => { bState.result = d; })
      .catch(() => { bState.result = null; })
      .finally(() => { bState.done = true; if (state.browseAdBuilds.get(key) === p) state.browseAdBuilds.delete(key); });
    p.state = bState;
    state.browseAdBuilds.set(key, p);
    C.ctx.waitUntil(p);
  }
  const build = state.browseAdBuilds.get(key);
  const deadline = Date.now() + BROWSE_AD_SOFT_BUDGET_MS;
  while (!build.state.done && Date.now() < deadline) {
    await new Promise((r) => setTimeout(r, 2000));
  }
  if (build.state.done) {
    if (build.state.result) {
      cache.entries[key] = { at: Date.now(), items: build.state.result };
      saveBrowseAdCache(C);
      return { items: build.state.result };
    }
    if (hit) return { items: hit.items };
    return { items: [] };
  }
  return { items: build.state.progress.items };
}

// ---------- setup-incomplete handling ----------
// If BRIDGE_KEY or TMDB_KEY is not set on the Worker yet, the
// bridge cannot work. Instead of crashing, / shows a plain-
// language page explaining what is missing, and the API routes
// answer 500 with a JSON error naming the missing secret.
function missingSecrets(C) {
  const missing = [];
  if (!C.cfg.bridgeKey) missing.push('BRIDGE_KEY');
  if (!tmdbKey(C.cfg)) missing.push('TMDB_KEY');
  return missing;
}
function setupErrorJson(missing) {
  const names = missing.join(' and ');
  const noun = missing.length > 1 ? 'secrets are' : 'secret is';
  const pronoun = missing.length > 1 ? 'them' : 'it';
  return 'Setup is not finished: the ' + names + ' ' + noun +
    ' not set on this bridge yet. Add ' + pronoun + ' in the Cloudflare dashboard (your Worker, then Settings, then Variables and Secrets), then redeploy. See the setup guide in the cloud folder of the Yapbuster project.';
}
function setupPage(missing) {
  const items = missing.map((name) => {
    if (name === 'TMDB_KEY') {
      return '<li><strong>TMDB_KEY</strong> — your free TMDB API key. Get one at themoviedb.org: sign up for a free account, then open Settings, then API, and copy the API Key or the Read Access Token.</li>';
    }
    return '<li><strong>BRIDGE_KEY</strong> — a password you invent. Make it long. It is the key you type into the Yapbuster app, and it keeps strangers from using your bridge.</li>';
  }).join('\n      ');
  return '<!DOCTYPE html>\n' +
    '<html lang="en">\n<head>\n<meta charset="utf-8">\n' +
    '<meta name="viewport" content="width=device-width, initial-scale=1">\n' +
    '<title>Yapbuster bridge — setup not finished</title>\n</head>\n<body>\n<main>\n' +
    '<h1>Yapbuster bridge: setup is not finished yet</h1>\n' +
    '<p>Your bridge is running, but it cannot answer questions yet because ' +
    (missing.length > 1 ? 'these secrets are' : 'this secret is') + ' missing:</p>\n' +
    '<ul>\n      ' + items + '\n</ul>\n' +
    '<h2>How to add them</h2>\n' +
    '<ol>\n' +
    '<li>Open the Cloudflare dashboard and go to Workers and Pages.</li>\n' +
    '<li>Open your Yapbuster bridge Worker.</li>\n' +
    '<li>Open Settings, then Variables and Secrets.</li>\n' +
    '<li>Add each secret above as a Secret, with exactly the name shown.</li>\n' +
    '<li>Redeploy the Worker (Deployments tab, then redeploy the latest deployment, if it does not update on its own).</li>\n' +
    '<li>Reload this page. The Yapbuster web page will appear here.</li>\n' +
    '</ol>\n' +
    '<p>The full setup guide is in the cloud folder of the Yapbuster project (README.md).</p>\n' +
    '</main>\n</body>\n</html>';
}

// ---------- fetch handler ----------
// The web UI (public/, served as Workers static assets) is the
// page shell only and needs no key. The API routes below it ask
// for the bridge key on every call, like the Node version.
export default {
  async fetch(request, env, ctx) {
    const C = { env, ctx, cfg: makeCfg(env) };
    const res = await handleRequest(request, C);
    try {
      console.log(new Date().toISOString() + ' ' + request.method + ' ' + new URL(request.url).pathname + ' -> ' + res.status);
    } catch { /* logging is best-effort */ }
    return res;
  },
};

async function handleRequest(request, C) {
  const env = C.env;
  try {
    const url = new URL(request.url);
    const p = url.pathname;

    if (p === '/health') return json(200, { ok: true });

    const missing = missingSecrets(C);
    const isApi = p.startsWith('/adscout/');

    if (isApi) {
      // No bridge key set at all: nothing can be checked against
      // it, so say what is missing instead of a bare 401.
      if (!C.cfg.bridgeKey) return json(500, { error: setupErrorJson(missing) });
      if (request.headers.get('x-bridge-key') !== C.cfg.bridgeKey) {
        return json(401, { error: 'Bad bridge key' });
      }
      if (!tmdbKey(C.cfg)) return json(500, { error: setupErrorJson(missing) });

      if (request.method === 'GET' && p === '/adscout/search') {
        const q = (url.searchParams.get('q') || '').trim();
        if (!q) return json(400, { error: 'Missing q' });
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, { results: await adscoutSearch(C, q) });
        } catch (e) {
          return json(502, { error: 'TMDB search failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/title') {
        const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
        const type = url.searchParams.get('type') || '';
        if (!Number.isFinite(tmdbId) || (type !== 'movie' && type !== 'tv')) {
          return json(400, { error: 'Need tmdbId (number) and type (movie|tv)' });
        }
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          const regionRaw = (url.searchParams.get('region') || 'US').toUpperCase();
          const region = /^[A-Z]{2}$/.test(regionRaw) ? regionRaw : 'US';
          return json(200, await adscoutTitle(C, tmdbId, type, region));
        } catch (e) {
          return json(502, { error: 'Title lookup failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/season') {
        const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
        const seasonRaw = url.searchParams.get('season');
        const season = seasonRaw === null || seasonRaw.trim() === '' ? NaN : Number(seasonRaw);
        if (!Number.isFinite(tmdbId) || !Number.isInteger(season) || season < 0) {
          return json(400, { error: 'Need tmdbId (number) and season (integer >= 0)' });
        }
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, await adscoutSeason(C, tmdbId, season));
        } catch (e) {
          return json(502, { error: 'Season lookup failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/popular') {
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, await adscoutPopular(C));
        } catch (e) {
          return json(502, { error: 'Popular lookup failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/newly-described') {
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, await adscoutNewlyDescribed(C));
        } catch (e) {
          return json(502, { error: 'Newly described lookup failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/genres') {
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, await adscoutGenres(C));
        } catch (e) {
          return json(502, { error: 'Genre lookup failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/browse') {
        const type = url.searchParams.get('type') || '';
        const genreId = parseInt(url.searchParams.get('genre') || '', 10);
        const sortRaw = url.searchParams.get('sort') || 'popular';
        const sort = ['popular', 'alpha', 'newest'].includes(sortRaw) ? sortRaw : 'popular';
        const pageRaw = parseInt(url.searchParams.get('page') || '1', 10);
        const page = Number.isFinite(pageRaw) && pageRaw >= 1 ? pageRaw : 1;
        if ((type !== 'movie' && type !== 'tv') || !Number.isFinite(genreId)) {
          return json(400, { error: 'Need type (movie|tv) and genre (id)' });
        }
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, await adscoutBrowse(C, type, genreId, sort, page));
        } catch (e) {
          return json(502, { error: 'Browse failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/browse-ad') {
        const type = url.searchParams.get('type') || '';
        const genreId = parseInt(url.searchParams.get('genre') || '', 10);
        if ((type !== 'movie' && type !== 'tv') || !Number.isFinite(genreId)) {
          return json(400, { error: 'Need type (movie|tv) and genre (id)' });
        }
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, await adscoutBrowseAd(C, type, genreId));
        } catch (e) {
          return json(502, { error: 'AD browse failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/recommendations') {
        const type = url.searchParams.get('type') || '';
        const tmdbId = parseInt(url.searchParams.get('tmdbId') || '', 10);
        if ((type !== 'movie' && type !== 'tv') || !Number.isFinite(tmdbId)) {
          return json(400, { error: 'Need tmdbId and type (movie|tv)' });
        }
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, { items: await adscoutRecommendations(C, tmdbId, type) });
        } catch (e) {
          return json(502, { error: 'Recommendations failed: ' + e.message });
        }
      }
      if (request.method === 'GET' && p === '/adscout/show-updates') {
        const ids = (url.searchParams.get('ids') || '')
          .split(',').map((x) => parseInt(x, 10)).filter((n) => Number.isFinite(n) && n > 0);
        if (!tmdbKey(C.cfg)) return json(500, { error: 'TMDB key not configured on bridge' });
        try {
          return json(200, { shows: await adscoutShowUpdates(C, ids) });
        } catch (e) {
          return json(502, { error: 'Show updates failed: ' + e.message });
        }
      }
      return json(404, { error: 'Unknown route' });
    }

    // Setup not finished: the front page explains what is missing
    // instead of loading a web app that cannot work yet.
    if (request.method === 'GET' && (p === '/' || p === '/index.html') && missing.length) {
      return new Response(setupPage(missing), {
        status: 200,
        headers: { 'Content-Type': 'text/html; charset=utf-8' },
      });
    }

    // Static web UI files (index.html, app.js, style.css).
    if ((request.method === 'GET' || request.method === 'HEAD') && env.ASSETS) {
      const assetRes = await env.ASSETS.fetch(request);
      if (assetRes.status !== 404) return assetRes;
    }

    // Anything else: same as the Node version — key check first,
    // then a plain 404.
    if (!C.cfg.bridgeKey) return json(500, { error: setupErrorJson(missing) });
    if (request.headers.get('x-bridge-key') !== C.cfg.bridgeKey) {
      return json(401, { error: 'Bad bridge key' });
    }
    return json(404, { error: 'Unknown route' });
  } catch (e) {
    return json(502, { error: (e && e.message) || 'Bridge error' });
  }
}
