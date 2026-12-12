// ============================================================================
// Day 51 (T2/T3/T4) — attendance geofence + anti-spoof PURE math.
// DB-free, no network — runs instantly (mirrors the shiftFines unit-test precedent).
// ============================================================================
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');

const {
  haversineMeters,
  geofenceCheck,
  impossibleSpeed,
  GPS_ACCURACY_MAX_M,
} = require('../src/services/attendance');

describe('Day51 T2 — haversineMeters', () => {
  it('same point → 0', () => {
    assert.equal(haversineMeters(12.97, 77.59, 12.97, 77.59), 0);
  });
  it('1° of longitude at the equator ≈ 111195 m (±2)', () => {
    const d = haversineMeters(0, 0, 0, 1);
    assert.ok(Math.abs(d - 111195) <= 2, `got ${d}`);
  });
  it('antipodal ≈ 20015 km', () => {
    const d = haversineMeters(0, 0, 0, 180);
    assert.ok(Math.abs(d - 20015087) <= 50, `got ${d}`);
  });
  it('antimeridian (0,179.9)→(0,-179.9) is the SHORT ~22 km (Δλ normalized, not ~40000 km)', () => {
    const d = haversineMeters(0, 179.9, 0, -179.9);
    assert.ok(Math.abs(d - 22239) <= 60, `got ${d}`);
  });
  it('NaN for a string arg (node-pg returns NUMERIC as string → must be ::double precision)', () => {
    assert.ok(Number.isNaN(haversineMeters('12.97', 77.59, 12.97, 77.59)));
  });
});

describe('Day51 T3 — geofenceCheck (accuracy-capped)', () => {
  it('inside the radius → within', () => {
    const r = geofenceCheck({ distanceM: 80, accuracyM: 0, radiusM: 100 });
    assert.equal(r.within, true);
    assert.equal(r.effectiveM, 80);
  });
  it('outside the radius → not within', () => {
    const r = geofenceCheck({ distanceM: 250, accuracyM: 0, radiusM: 100 });
    assert.equal(r.within, false);
  });
  it('accuracy is CAPPED at 150 — accuracy_m=99999 cannot bypass from anywhere', () => {
    const r = geofenceCheck({ distanceM: 5000, accuracyM: 99999, radiusM: 100 });
    assert.equal(r.clampedAccuracyM, GPS_ACCURACY_MAX_M);
    assert.equal(r.effectiveM, 5000 - 150);
    assert.equal(r.within, false);
  });
  it('missing accuracy → 0 credit (?? not ||), never NaN', () => {
    const r = geofenceCheck({ distanceM: 90, accuracyM: undefined, radiusM: 100 });
    assert.equal(r.clampedAccuracyM, 0);
    assert.equal(r.within, true);
  });
  it('a legit accuracy of 0 is preserved (not coerced away by ||)', () => {
    const r = geofenceCheck({ distanceM: 90, accuracyM: 0, radiusM: 100 });
    assert.equal(r.clampedAccuracyM, 0);
  });
  it('accuracy can pull a near-edge punch inside (effective may go negative — fine)', () => {
    const r = geofenceCheck({ distanceM: 120, accuracyM: 50, radiusM: 100 });
    assert.equal(r.effectiveM, 70);
    assert.equal(r.within, true);
  });
});

describe('Day51 T4 — impossibleSpeed (soft flag)', () => {
  it('no prior point → not flagged', () => {
    const r = impossibleSpeed({
      priorLat: null, priorLng: null, priorAtMs: null, lat: 12.97, lng: 77.59, atMs: 2_000_000,
    });
    assert.deepEqual(r, { flagged: false, speedKmh: null });
  });
  it('elapsed <= 0 → not flagged (no divide-by-zero)', () => {
    const r = impossibleSpeed({
      priorLat: 12.97, priorLng: 77.59, priorAtMs: 1_000_000, lat: 12.98, lng: 77.60, atMs: 1_000_000,
    });
    assert.deepEqual(r, { flagged: false, speedKmh: null });
  });
  it('a normal walk over 10 minutes → not flagged', () => {
    const r = impossibleSpeed({
      priorLat: 12.9700, priorLng: 77.5900, priorAtMs: 0, lat: 12.9710, lng: 77.5910, atMs: 600_000,
    });
    assert.equal(r.flagged, false);
    assert.ok(r.speedKmh < 120);
  });
  it('teleport Bengaluru→Delhi in one minute → flagged', () => {
    const r = impossibleSpeed({
      priorLat: 12.97, priorLng: 77.59, priorAtMs: 0, lat: 28.61, lng: 77.20, atMs: 60_000,
    });
    assert.equal(r.flagged, true);
    assert.ok(r.speedKmh > 120);
  });
});
