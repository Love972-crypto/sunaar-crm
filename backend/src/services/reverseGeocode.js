// ============================================================================
// Google Geocoding API — REVERSE geocode (lat/lng → a short street address).
// ============================================================================
// Turns a movement STOP coordinate into a human-readable address for the timeline ("MG Road, Sector 22"
// instead of raw lat/lng). Server-side (key IP-restricted, never sent to the client — mirrors geocode.js).
// Best-effort: any failure / missing key → null and the UI just shows the metadata. An in-process cache
// keyed by ~11 m-rounded coords keeps repeat views + nearby stops from re-billing (addresses don't move);
// the cache is per-process (cheap, resets on restart — fine for this low-traffic feature).
const { config } = require('../config');
const logger = require('../logger');

const URL = 'https://maps.googleapis.com/maps/api/geocode/json';
const TIMEOUT_MS = 6000;
const CACHE_MAX = 2000;
const _cache = new Map(); // "lat,lng" (4dp) → address string | null

const _key = (lat, lng) => `${lat.toFixed(4)},${lng.toFixed(4)}`;

async function fetchWithTimeout(url) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), TIMEOUT_MS);
  try {
    return await fetch(url, { signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

// Google's formatted_address is long ("Shop 4, MG Road, Sector 22, Chandigarh, 160022, India").
// Keep the first 2-3 meaningful parts for a compact timeline label.
function shorten(addr) {
  if (!addr) return null;
  const parts = addr.split(',').map((s) => s.trim()).filter(Boolean);
  return parts.length <= 3 ? parts.join(', ') : parts.slice(0, 3).join(', ');
}

// lat/lng → a short address (or null). NEVER throws.
async function reverseGeocode(lat, lng) {
  const key = config.google.geocodeApiKey;
  if (!key || typeof lat !== 'number' || typeof lng !== 'number') return null;
  const ck = _key(lat, lng);
  if (_cache.has(ck)) return _cache.get(ck);
  let address = null;
  try {
    const r = await fetchWithTimeout(`${URL}?latlng=${lat},${lng}&language=en&key=${encodeURIComponent(key)}`);
    if (r.ok) {
      const data = await r.json();
      if (data.status === 'OK' && Array.isArray(data.results) && data.results[0]) {
        address = shorten(data.results[0].formatted_address);
      }
    } else {
      logger.warn({ status: r.status }, '[reverse-geocode] non-OK');
    }
  } catch (e) {
    logger.warn({ err: e.message }, '[reverse-geocode] failed (soft)');
  }
  // Cache even null (don't re-hammer a failing/blank coord). Bounded FIFO evict.
  if (_cache.size >= CACHE_MAX) _cache.delete(_cache.keys().next().value);
  _cache.set(ck, address);
  return address;
}

module.exports = { reverseGeocode };
