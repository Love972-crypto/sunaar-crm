// ============================================================================
// GPStacking — movement timeline derivation (REAL data only).
// ============================================================================
// Turns a trip's raw GPS breadcrumbs + the lifecycle audit log into an ordered, human-readable
// timeline: tracking start → move segments (distance / avg+max speed / an HONEST speed-TIER activity —
// on-foot vs moving vs fast, NOT a bike-vs-car guess we cannot make from GPS alone) → stops (short vs
// long by dwell) → GPS offline/restored (from the watcher's own audit rows) → low-accuracy flags →
// the end reason. Everything is DERIVED from data we actually collect — nothing fabricated. Transport
// mode (walk/bike/car) and device-state events (battery / network / permission) need Android Activity
// Recognition + device-side reporting (a deferred phase), so they are deliberately absent.
const { haversineMeters } = require('./attendance');
const { analyzeMovementRoute } = require('./movementContinuity');

const STOP_SPEED_KMH = 2.5; // at/under → treat a fix as stationary
const DEFAULT_STOP_STEP_M = 5; // movement_settings.stop_threshold_m fallback
const SHORT_STOP_S = 120; // min dwell (2 min) to surface a Stop — below is an ignored micro-idle
const DEFAULT_LONG_STOP_MINUTES = 15;
const LOW_ACC_M = 150; // over this accuracy radius → low-confidence flag

function tierFor(avgKmh) {
  if (avgKmh == null) return { key: 'move', label: 'Moving' };
  // Speed alone cannot prove a transport mode.  "On foot" was an attractive
  // but fabricated inference (a slow vehicle or GPS drift looks identical).
  if (avgKmh < 8) return { key: 'slow', label: 'Slow movement' };
  if (avgKmh <= 30) return { key: 'move', label: 'Moving' };
  return { key: 'fast', label: 'Fast movement' };
}

// Is `cur` stationary relative to `prev`? (small step AND low speed.)
function isStationary(prev, cur, stopStepM) {
  const step = haversineMeters(prev.lat, prev.lng, cur.lat, cur.lng);
  if (!Number.isFinite(step)) return true;
  // Do not turn normal accuracy-radius drift into an 8 m "walk".  We still
  // retain both raw fixes; this only affects the derived activity label.
  const prevAccuracy = Number(prev.gps_accuracy_m ?? 0);
  const curAccuracy = Number(cur.gps_accuracy_m ?? 0);
  const uncertainty = Math.max(
    Number.isFinite(prevAccuracy) ? prevAccuracy : 0,
    Number.isFinite(curAccuracy) ? curAccuracy : 0
  );
  const effectiveStep = Math.max(0, step - uncertainty);
  const spd = cur.speed_kmh;
  return effectiveStep <= stopStepM && (spd == null || spd <= STOP_SPEED_KMH);
}

function secondsBetween(a, b) {
  return Math.max(0, (new Date(b).getTime() - new Date(a).getTime()) / 1000);
}

// Derive the ordered timeline. `points` are recorded_at-ASC { lat, lng, recorded_at, speed_kmh,
// gps_accuracy_m, distance_from_branch_m }. `activityLog` are created_at-ASC { action, created_at }.
function deriveTimeline(session, points = [], activityLog = [], options = {}) {
  const events = [];
  if (!session) return events;
  const configuredStopM = Number(options.stopThresholdM);
  const stopStepM = Number.isFinite(configuredStopM)
    ? Math.max(1, Math.min(1000, configuredStopM))
    : DEFAULT_STOP_STEP_M;
  const configuredLongMinutes = Number(options.longHaltMinutes);
  const longStopS = (Number.isFinite(configuredLongMinutes)
    ? Math.max(1, Math.min(240, configuredLongMinutes))
    : DEFAULT_LONG_STOP_MINUTES) * 60;
  const route = analyzeMovementRoute(points, {
    expectedIntervalS: options.expectedIntervalS,
    startedAt: session.started_at,
    endedAt: session.ended_at,
    now: options.now,
  });
  const orderedPoints = route.points;
  const firstPt = orderedPoints[0] || null;

  // 1) Tracking started.
  events.push({
    type: 'started',
    at: session.started_at,
    lat: firstPt ? firstPt.lat : (session.branch_lat ?? null),
    lng: firstPt ? firstPt.lng : (session.branch_lng ?? null),
    label: 'Tracking started',
    detail: 'The employee started live location tracking.',
  });

  // 2) Segment the fixes into MOVE / STOP runs.
  const flush = (run, fromIdx, toIdx, stationary) => {
    const a = run[fromIdx];
    const b = run[toIdx];
    const durS = secondsBetween(a.recorded_at, b.recorded_at);
    let maxAcc = 0;
    let dist = 0;
    let maxSpd = 0;
    let spdSum = 0;
    let spdN = 0;
    for (let k = fromIdx; k <= toIdx; k++) {
      const p = run[k];
      if (p.gps_accuracy_m != null) maxAcc = Math.max(maxAcc, p.gps_accuracy_m);
      if (k > fromIdx) {
        const d = haversineMeters(run[k - 1].lat, run[k - 1].lng, p.lat, p.lng);
        if (Number.isFinite(d)) dist += d;
      }
      // A segment's first point may carry speed derived from the PREVIOUS
      // broken leg. Only speeds belonging to drawable in-segment legs count.
      if (k > fromIdx && p.speed_kmh != null) {
        maxSpd = Math.max(maxSpd, p.speed_kmh);
        spdSum += p.speed_kmh;
        spdN += 1;
      }
    }
    const lowAccuracy = maxAcc > LOW_ACC_M;
    if (stationary) {
      if (durS < SHORT_STOP_S) return; // ignore micro-idles
      const isLong = durS >= longStopS;
      events.push({
        type: 'stop',
        at: a.recorded_at,
        end_at: b.recorded_at,
        duration_s: Math.round(durS),
        lat: a.lat,
        lng: a.lng,
        distance_from_branch_m: a.distance_from_branch_m ?? null,
        accuracy_m: maxAcc || null,
        low_accuracy: lowAccuracy,
        is_long: isLong,
        label: isLong ? 'Long stop' : 'Stopped',
        detail: null,
      });
    } else {
      const avg = spdN ? spdSum / spdN : (durS > 0 ? (dist / durS) * 3.6 : null);
      const tier = tierFor(avg);
      events.push({
        type: 'move',
        activity: tier.key,
        at: a.recorded_at,
        end_at: b.recorded_at,
        duration_s: Math.round(durS),
        lat: b.lat,
        lng: b.lng,
        distance_m: Math.round(dist),
        avg_speed_kmh: avg != null ? Math.round(avg * 10) / 10 : null,
        max_speed_kmh: maxSpd ? Math.round(maxSpd * 10) / 10 : null,
        accuracy_m: maxAcc || null,
        low_accuracy: lowAccuracy,
        label: tier.label,
        detail: null,
      });
    }
  };
  for (const continuousRun of route.segments) {
    if (continuousRun.length >= 2) {
      let runStartIdx = 0;
      let runStationary = isStationary(continuousRun[0], continuousRun[1], stopStepM);
      for (let i = 2; i < continuousRun.length; i++) {
        const stationary = isStationary(continuousRun[i - 1], continuousRun[i], stopStepM);
        if (stationary !== runStationary) {
          flush(continuousRun, runStartIdx, i - 1, runStationary);
          runStartIdx = i - 1;
          runStationary = stationary;
        }
      }
      flush(continuousRun, runStartIdx, continuousRun.length - 1, runStationary);
    }
  }

  // Explicitly show every unobserved interval.  These are not movement and
  // contribute neither route distance nor move/stop duration.
  events.push(...route.gaps);

  // 3) GPS offline / resumed — the watcher's own audit rows (real).
  let lastOfflineDetectedAt = null;
  for (const a of activityLog) {
    if (a.action === 'offline') {
      lastOfflineDetectedAt = a.created_at;
      events.push({
        type: 'gps_lost',
        at: a.created_at,
        label: 'Location updates delayed',
        detail: 'No location updates were received after the last fix.',
      });
    } else if (a.action === 'resumed') {
      const detail = a.detail && typeof a.detail === 'object' ? a.detail : {};
      let restoredAt = detail.recorded_at ?? null;
      if (restoredAt == null && lastOfflineDetectedAt != null) {
        const offlineMs = new Date(lastOfflineDetectedAt).getTime();
        const detectedMs = new Date(a.created_at).getTime();
        const recoveryPoint = orderedPoints.find((point) => {
          const receivedMs = new Date(point.received_at ?? point.created_at).getTime();
          return Number.isFinite(receivedMs) && receivedMs >= offlineMs && receivedMs <= detectedMs;
        });
        restoredAt = recoveryPoint?.recorded_at ?? null;
      }
      events.push({
        type: 'gps_restored',
        at: restoredAt ?? a.created_at,
        detected_at: a.created_at,
        label: 'Location updates resumed',
        detail: 'A new location fix was received.',
      });
      lastOfflineDetectedAt = null;
    }
  }

  // 4) Ended (with the real reason).
  if (session.ended_at) {
    const lastPt = orderedPoints[orderedPoints.length - 1] || null;
    let label = 'Tracking ended';
    let detail = null;
    if (session.status === 'completed') { label = 'Tracking completed'; detail = 'Employee marked the movement complete.'; }
    else if (session.status === 'auto_completed') { label = 'Auto-completed'; detail = 'Ended automatically because the attendance day closed.'; }
    else if (session.status === 'force_stopped') { label = 'Force-stopped'; detail = 'A manager force-stopped this movement.'; }
    if (session.end_reason === 'consent_revoked') { label = 'Stopped'; detail = 'Tracking stopped — consent withdrawn.'; }
    events.push({
      type: 'ended',
      at: session.ended_at,
      lat: lastPt ? lastPt.lat : null,
      lng: lastPt ? lastPt.lng : null,
      distance_m: route.routeDistanceM,
      duration_s: Math.round(secondsBetween(session.started_at, session.ended_at)),
      label,
      detail,
    });
  }

  const rank = { started: 0, gps_lost: 1, gap: 2, gps_restored: 3, move: 4, stop: 4, ended: 5 };
  events.sort((x, y) => {
    const byTime = new Date(x.at).getTime() - new Date(y.at).getTime();
    return byTime || (rank[x.type] ?? 10) - (rank[y.type] ?? 10);
  });
  return events;
}

module.exports = { deriveTimeline };
