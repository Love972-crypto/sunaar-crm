// ============================================================================
// Attendance geofence + anti-spoof — pure math, DB-free + side-effect-free  (§7.14)
// ============================================================================
// Mirrors the shiftFines.js precedent: directly unit-testable without a DB. The Day-52 punch
// handler imports these; Day 51 ships the functions + unit tests only (no DB write path).

const EARTH_RADIUS_M = 6371000; // mean Earth radius (metres)
const GPS_ACCURACY_MAX_M = 150; // client-reported accuracy is capped here before geofence
//                                 credit — else accuracy_m=99999 would pass from anywhere.
const IMPOSSIBLE_SPEED_KMH = 120; // faster than this between two punches = likely GPS spoof
const OT_GRACE_MIN = 30; // overtime counts only AFTER worked past (shift_end + this) — apptask Day-52 T4
const MAX_OPEN_SHIFT_HOURS = 18; // a punch-out closing an open row older than this = a forgotten
//                                  punch-out (reject → Day-56 correction), not a 24h+ worked day

const toRad = (deg) => (deg * Math.PI) / 180;

// Great-circle distance in INTEGER metres. Δλ is normalized to (-180, 180] so an
// antimeridian-crossing pair returns the SHORT path (globally correct, not just India).
// Returns NaN if any arg isn't a finite number — guards the node-pg NUMERIC-as-string trap
// (branch lat/lng MUST be fetched with ::double precision or this gets a string → NaN).
function haversineMeters(lat1, lng1, lat2, lng2) {
  for (const v of [lat1, lng1, lat2, lng2]) {
    if (typeof v !== 'number' || !Number.isFinite(v)) return NaN;
  }
  const dLat = toRad(lat2 - lat1);
  const dLng = toRad(((lng2 - lng1 + 540) % 360) - 180); // (lng2-lng1)+540 ∈ [180,900] → no neg modulo
  const a =
    Math.sin(dLat / 2) ** 2 +
    Math.cos(toRad(lat1)) * Math.cos(toRad(lat2)) * Math.sin(dLng / 2) ** 2;
  const c = 2 * Math.atan2(Math.sqrt(a), Math.sqrt(1 - a));
  return Math.round(EARTH_RADIUS_M * c);
}

// Geofence decision. `distanceM` is the RAW haversine; `accuracyM` is the client's reported GPS
// accuracy, clamped to [0, GPS_ACCURACY_MAX_M] (missing → 0 via ?? so a legitimate 0 survives —
// NOT || which would discard 0). effective = round(distance) − clampedAccuracy (may be negative
// when very accurate + very close, which is correct). The RAW distance is what callers store in
// the audit column; only `within` uses the accuracy-adjusted value.
function geofenceCheck({ distanceM, accuracyM, radiusM }) {
  const clampedAccuracyM = Math.min(Math.max(Math.round(accuracyM ?? 0), 0), GPS_ACCURACY_MAX_M);
  const effectiveM = Math.round(distanceM) - clampedAccuracyM;
  return { effectiveM, clampedAccuracyM, within: effectiveM <= radiusM };
}

// Impossible-speed SOFT flag between a prior punch (coords + epoch-ms) and the new one. Soft
// signal only; the guards make it never throw, never divide-by-zero, and never flag without a
// real prior fix. Returns { flagged, speedKmh: number|null }.
//   • no prior point / missing prior coords or time → { flagged:false, speedKmh:null }
//   • elapsed <= 0 (clock skew / same instant)       → { flagged:false, speedKmh:null }
function impossibleSpeed({ priorLat, priorLng, priorAtMs, lat, lng, atMs }) {
  if (
    priorLat == null || priorLng == null || priorAtMs == null ||
    lat == null || lng == null || atMs == null
  ) {
    return { flagged: false, speedKmh: null };
  }
  const elapsedSec = (atMs - priorAtMs) / 1000;
  if (!(elapsedSec > 0)) return { flagged: false, speedKmh: null }; // never divide by <=0
  const distM = haversineMeters(priorLat, priorLng, lat, lng);
  if (!Number.isFinite(distM)) return { flagged: false, speedKmh: null };
  const speedKmh = (distM / elapsedSec) * 3.6;
  if (!Number.isFinite(speedKmh)) return { flagged: false, speedKmh: null };
  // The FLAG is what matters; clamp the stored magnitude to fit NUMERIC(7,2) — a mock-GPS
  // continent jump can be millions of km/h, which would overflow the column.
  return {
    flagged: speedKmh > IMPOSSIBLE_SPEED_KMH,
    speedKmh: Math.min(Math.round(speedKmh * 100) / 100, 99999.99),
  };
}

// Hours after an OVERNIGHT shift's real (next-day) end at which a forgotten punch-out auto-closes.
// A DAY shift uses the date-change midnight; an overnight shift ends in the EARLY MORNING, so its
// "next midnight" is ~17h later — that would (a) dangle "punched in" all day and (b) BLOCK the NEXT
// night's punch-in. So an overnight forgotten-punch-out closes GRACE hours after the actual end
// instead. Vipin: 6h (≈ the day shift's 18:00→00:00 grace; leaves room for early-morning OT).
const OVERNIGHT_AUTOCLOSE_GRACE_HOURS = 6;

// THE SINGLE definition of a row's "auto-close instant" — the moment a forgotten punch-out expires.
// Shared by routes/attendance.js (latestOpenRow + GET /today live-filter) AND
// jobs/staleAttendanceSweeper (the sweep), so the punch flow, the live display, and the sweeper can
// NEVER disagree. Returns an SQL timestamptz expression; args are SQL column/literal snippets
// (ad=attendance_date, et=end_time, st=start_time, tz=branch timezone column/literal):
//   • OVERNIGHT (end_time <= start_time): the shift's REAL next-day end + GRACE hours — never closes
//     mid-shift, and clears well before the next night's shift starts.
//   • DAY / null shift: the branch-local DATE-CHANGE midnight (Vipin's "raat 12 baje" rule).
function autoCloseAtSql(ad, et, st, tz) {
  const z = `COALESCE(${tz},'Asia/Kolkata')`;
  return `(CASE WHEN ${et} IS NOT NULL AND ${et} <= ${st}
                THEN ((((${ad} + 1) + ${et}) AT TIME ZONE ${z}) + INTERVAL '${OVERNIGHT_AUTOCLOSE_GRACE_HOURS} hours')
                ELSE ((${ad} + 1)::timestamp AT TIME ZONE ${z}) END)`;
}

module.exports = {
  EARTH_RADIUS_M,
  GPS_ACCURACY_MAX_M,
  IMPOSSIBLE_SPEED_KMH,
  OT_GRACE_MIN,
  MAX_OPEN_SHIFT_HOURS,
  OVERNIGHT_AUTOCLOSE_GRACE_HOURS,
  haversineMeters,
  geofenceCheck,
  impossibleSpeed,
  autoCloseAtSql,
};
