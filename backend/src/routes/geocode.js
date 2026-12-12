// ============================================================================
// Anvatrix AI CRM — geocoding proxy (Sprint-6 · location search · hardened Day 130)
// ============================================================================
//   GET /v1/geocode?q=<text>  → forward-geocode, Google Places first, OSM fallback.
//
// The Google Maps key is held SERVER-SIDE (config.google.mapsApiKey, from .env) and
// is NEVER sent to the client — the Flutter app calls THIS endpoint (authed), and we
// call Google. Returns { results: [{ label, lat, lon }] } (≤6), matching the Flutter
// GeoPlace shape, so the LocationSearchBox just swaps its search fn.
//
// ── Why the OSM fallback (Day 130) ───────────────────────────────────────────
// The Places key is IP-restricted to the production VPS, so on LOCAL dev (or any host
// that isn't the VPS) Google returns 403 API_KEY_IP_ADDRESS_BLOCKED. Previously that
// surfaced to the client as a 502 and the app fell back to calling Nominatim DIRECTLY
// from the browser — which on web is unreliable (CORS / Nominatim blocks browser UAs),
// so search appeared dead on local + web. We now fall back to Nominatim SERVER-SIDE:
// keyless, works from any IP, and the browser never makes the cross-origin call. Net:
// location search ALWAYS returns something — local, web, and prod — with Google's
// (better, India-biased) results whenever its key is reachable.

const express = require('express');
const rateLimit = require('express-rate-limit');
const { z } = require('zod');

const { authRequired } = require('../middleware/auth');
const { config } = require('../config');
const { validateAddress } = require('../services/addressValidation');

const router = express.Router();

const querySchema = z.object({ q: z.string().trim().min(3).max(200) });

const PLACES_URL = 'https://places.googleapis.com/v1/places:searchText';
const NOMINATIM_URL = 'https://nominatim.openstreetmap.org/search';
const FETCH_TIMEOUT_MS = 8000;

// This route can spend REAL money per call (Google Places Text Search). The global
// limiter is IP-keyed + lenient; cap each ACCOUNT here (authRequired runs first, so
// req.auth is set) — an IP key is bypassable via rotated IPs, an account key isn't.
const geocodeLimiter = rateLimit({
  windowMs: 60 * 1000,
  max: 20,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => req.auth?.userId || 'anon',
  message: { error: 'too_many_requests' },
});

// fetch() with a hard timeout so a stalled upstream can't pin the request. The caller
// distinguishes an AbortError (→ 504) from other failures.
async function fetchWithTimeout(url, options) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
  try {
    return await fetch(url, { ...options, signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

// Google Places (New) text search → [{ label, lat, lon }]. Throws on a non-OK response
// (the error carries .status + a truncated .body for the log) so the caller can fall back.
async function googlePlacesSearch(q, key) {
  const r = await fetchWithTimeout(PLACES_URL, {
    method: 'POST',
    headers: {
      'Content-Type': 'application/json',
      'X-Goog-Api-Key': key,
      // Field mask = only what we need → cheaper SKU + smaller payload.
      'X-Goog-FieldMask': 'places.displayName,places.formattedAddress,places.location',
    },
    body: JSON.stringify({
      textQuery: q,
      regionCode: 'IN', // India-first bias (still returns global matches)
      languageCode: 'en',
      maxResultCount: 6,
    }),
  });
  if (!r.ok) {
    const body = await r.text().catch(() => '');
    const err = new Error(`places_${r.status}`);
    err.status = r.status;
    err.body = body.slice(0, 300);
    throw err;
  }
  const data = await r.json();
  const results = [];
  for (const p of data.places || []) {
    const lat = p.location && p.location.latitude;
    const lon = p.location && p.location.longitude;
    if (typeof lat !== 'number' || typeof lon !== 'number') continue;
    const name = p.displayName && p.displayName.text;
    const addr = p.formattedAddress;
    const label = name && addr ? `${name}, ${addr}` : addr || name || '';
    if (label) results.push({ label, lat, lon });
  }
  return results;
}

// OSM/Nominatim fallback → [{ label, lat, lon }]. Keyless and not IP-restricted, so it
// works from local dev AND the VPS. Server-side, so the browser never makes the cross-origin
// call (no web CORS) and we send the descriptive User-Agent Nominatim's policy requires. NO
// country filter — results are global, matching the app's prior keyless search (a hard
// countrycodes filter would silently return zero hits for any non-India query). Throws on non-OK.
async function nominatimSearch(q) {
  const url = `${NOMINATIM_URL}?q=${encodeURIComponent(q)}&format=jsonv2&limit=6&addressdetails=0`;
  const r = await fetchWithTimeout(url, {
    headers: {
      // A real, identifying UA is REQUIRED by the Nominatim policy (a generic/empty one
      // gets blocked). Includes the app contact per their guidance.
      'User-Agent': 'AnvatrixCRM/1.0 (https://anvatrix.org; admin@anvatrix.org)',
      Accept: 'application/json',
    },
  });
  if (!r.ok) {
    const err = new Error(`nominatim_${r.status}`);
    err.status = r.status;
    throw err;
  }
  const data = await r.json();
  if (!Array.isArray(data)) return [];
  const results = [];
  for (const e of data) {
    const lat = Number(e.lat);
    const lon = Number(e.lon);
    const label = (e.display_name || '').toString();
    if (Number.isFinite(lat) && Number.isFinite(lon) && label) {
      results.push({ label, lat, lon });
    }
  }
  return results;
}

// Any signed-in user may search a place (used by the branch form). No tenant context
// needed — geocoding touches no tenant data, so we skip tenantContext entirely.
router.get('/', authRequired, geocodeLimiter, async (req, res, next) => {
  // A too-short / missing query is a no-op (not an error) → empty list, before any upstream call.
  const parsed = querySchema.safeParse(req.query);
  if (!parsed.success) return res.json({ results: [] });
  const { q } = parsed.data;

  const key = config.google.mapsApiKey;
  const log = req.log || console;

  // 1) Prefer Google Places when a key is configured AND the call returns hits. On the VPS
  //    the IP-restricted key works; on local dev / any Google error / zero hits we fall
  //    through to the keyless OSM fallback so search is never a dead end.
  if (key) {
    try {
      const results = await googlePlacesSearch(q, key);
      if (results.length > 0) return res.json({ results });
      // Google returned 0 hits → try OSM before giving up (Indian local names often miss on Places).
    } catch (e) {
      // ANY Google failure — an IP-block (403 on local dev), a 5xx, OR a timeout (AbortError) —
      // falls through to the keyless OSM fallback so search is never a dead end. (The OSM call
      // has its own AbortError→504, so a real timeout still surfaces only if BOTH time out.)
      log.warn?.(
        { status: e.status, body: e.body, err: e.message },
        '[geocode] google places failed — falling back to OSM'
      );
    }
  }

  // 2) Keyless OSM/Nominatim fallback (no API key, no IP restriction) — works everywhere.
  try {
    const results = await nominatimSearch(q);
    return res.json({ results });
  } catch (e) {
    if (e.name === 'AbortError') return res.status(504).json({ error: 'geocoding_timeout' });
    log.warn?.({ err: e.message }, '[geocode] nominatim fallback failed');
    return next(e);
  }
});

// ── GET /v1/geocode/validate?address=<text>&region=<CC> — validate + standardise a postal address ──
// (Google Address Validation) for the branch form's "Verify address". Any signed-in user; touches no
// tenant data, so (like the search route) it skips tenantContext. Best-effort → { result: null }.
const validateSchema = z.object({
  address: z.string().trim().min(4).max(400),
  region: z.string().trim().length(2).optional(),
});

router.get('/validate', authRequired, geocodeLimiter, async (req, res, next) => {
  const parsed = validateSchema.safeParse(req.query);
  if (!parsed.success) return res.json({ result: null }); // too-short / blank → a no-op, not an error
  try {
    const result = await validateAddress(parsed.data.address, parsed.data.region || 'IN');
    return res.json({ result: result || null }); // graceful: no key / no match → null
  } catch (e) {
    return next(e);
  }
});

module.exports = router;
