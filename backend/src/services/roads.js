// ============================================================================
// Google Roads API — "Snap to Roads" (GPStacking trail road-snapping).
// ============================================================================
// Turns a raw GPS breadcrumb trail into a road-hugging path, for a clean Google-Maps-style route
// line instead of straight zig-zags between fixes. Called SERVER-SIDE (the key never reaches the
// client — mirrors routes/geocode.js), at most ONCE per COMPLETED trip (routes/movement.js caches
// the result). GRACEFUL: any failure / missing key returns null, so the caller falls back to the raw
// straight-line trail — nothing breaks.
//
// Cost control: Snap-to-Roads is billed per request and caps at 100 points/request, so a long trip is
// CHUNKED (with a 1-point overlap so segments join). We also DOWN-SAMPLE very dense trails to
// <= MAX_SNAP_POINTS before chunking to bound cost + latency — interpolate=true re-densifies along the
// road anyway, so the drawn line stays smooth.
const { config } = require('../config');
const logger = require('../logger');

const SNAP_URL = 'https://roads.googleapis.com/v1/snapToRoads';
const CHUNK = 100; // Roads API hard limit: 100 points/request
const MAX_SNAP_POINTS = 1000; // down-sample beyond this (≤ ~10 chunks/trip)
const MAX_SNAP_SEGMENTS = 10; // whole-trip billing stays within the same bounded envelope
const FETCH_TIMEOUT_MS = 8000;

async function fetchWithTimeout(url) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), FETCH_TIMEOUT_MS);
  try {
    return await fetch(url, { signal: controller.signal });
  } finally {
    clearTimeout(timer);
  }
}

// Evenly down-sample to at most `max` points, ALWAYS keeping the exact first + last.
function downsample(points, max) {
  if (points.length <= max) return points;
  const step = (points.length - 1) / (max - 1);
  const out = [];
  for (let i = 0; i < max; i++) out.push(points[Math.round(i * step)]);
  out[max - 1] = points[points.length - 1]; // rounding can miss the true endpoint — pin it
  return out;
}

// One Snap-to-Roads call for <= 100 points → [[lat,lng], ...] (snapped + interpolated). Throws on non-OK.
async function snapChunk(chunk, key) {
  const path = chunk.map((p) => `${p.lat},${p.lng}`).join('|');
  const url = `${SNAP_URL}?interpolate=true&key=${encodeURIComponent(key)}&path=${encodeURIComponent(path)}`;
  const r = await fetchWithTimeout(url);
  if (!r.ok) {
    const body = await r.text().catch(() => '');
    const err = new Error(`roads_${r.status}`);
    err.status = r.status;
    err.body = body.slice(0, 300);
    throw err;
  }
  const data = await r.json();
  const out = [];
  for (const sp of data.snappedPoints || []) {
    const lat = sp.location && sp.location.latitude;
    const lng = sp.location && sp.location.longitude;
    if (typeof lat === 'number' && typeof lng === 'number') out.push([lat, lng]);
  }
  return out;
}

// Snap a raw trail (array of {lat,lng}) to roads → [[lat,lng], ...], or NULL if unavailable (no key /
// too few points / any upstream failure). NEVER throws — the caller falls back to the raw trail.
async function snapToRoads(points) {
  const key = config.google.roadsApiKey;
  if (!key || !Array.isArray(points) || points.length < 2) return null;
  try {
    const sampled = downsample(points, MAX_SNAP_POINTS);
    const snapped = [];
    const STEP = CHUNK - 1; // overlap 1 input point between chunks so the snapped segments join
    for (let i = 0; i < sampled.length; i += STEP) {
      // Skip a trailing chunk that would carry only the overlap point (no new data).
      if (i > 0 && i + 1 >= sampled.length) break;
      const chunk = sampled.slice(i, i + CHUNK); // <= 100 points
      // eslint-disable-next-line no-await-in-loop
      const part = await snapChunk(chunk, key);
      if (i > 0 && part.length) part.shift(); // drop the seam (overlaps the previous chunk's last input)
      snapped.push(...part);
    }
    return snapped.length >= 2 ? snapped : null;
  } catch (e) {
    logger.warn({ status: e.status, body: e.body, err: e.message }, '[roads] snapToRoads failed — raw trail kept');
    return null;
  }
}

// Snap each proven-continuous run independently.  A Roads API request must
// never receive points from opposite sides of a GPS gap: interpolation would
// manufacture a plausible-looking road journey that was never observed.
async function snapRoadSegments(segments) {
  if (!Array.isArray(segments)) return null;
  const drawable = segments.filter(
    (segment) => Array.isArray(segment) && segment.length >= 2
  );
  const totalPoints = drawable.reduce((sum, segment) => sum + segment.length, 0);
  if (drawable.length > MAX_SNAP_SEGMENTS || totalPoints > MAX_SNAP_POINTS) {
    logger.info(
      { segments: drawable.length, points: totalPoints },
      '[roads] fragmented trail exceeds snap budget — raw segments kept'
    );
    return drawable.map((segment) =>
      segment.map((p) => [Number(p.lat), Number(p.lng)])
    );
  }
  const out = [];
  for (const segment of drawable) {
    // eslint-disable-next-line no-await-in-loop
    const snapped = await snapToRoads(segment);
    if (snapped && snapped.length >= 2) {
      out.push(snapped);
    } else {
      // A failed segment remains an honest raw continuous line.  Never join it
      // to the preceding/following segment as a fallback.
      out.push(segment.map((p) => [Number(p.lat), Number(p.lng)]));
    }
  }
  return out.length > 0 ? out : null;
}

module.exports = {
  snapToRoads,
  snapRoadSegments,
  downsample,
  MAX_SNAP_POINTS,
  MAX_SNAP_SEGMENTS,
};
