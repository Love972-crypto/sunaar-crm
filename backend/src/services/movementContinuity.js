// ============================================================================
// Movement route continuity — factual GPS coverage, never an invented path.
// ============================================================================
// A location provider's interval is a target, not a guarantee.  When fixes stop
// for materially longer than that target, connecting the two known coordinates
// with a solid line falsely claims that the employee travelled that line.  This
// module is the one backend definition of a trustworthy, drawable leg.
//
// Raw points are NEVER discarded: callers receive every accepted fix with
// route_eligible / route_break_before flags.  Only the derived route, distance,
// road-snap input and movement timeline exclude unobserved or suspect legs.
const {
  haversineMeters,
  IMPOSSIBLE_SPEED_KMH,
} = require('./attendance');

const DEFAULT_EXPECTED_INTERVAL_S = 30;
const MIN_GAP_THRESHOLD_S = 30;
const GAP_INTERVAL_MULTIPLIER = 2.5;
const MAX_ROUTE_ACCURACY_M = 150;

function finiteDateMs(value) {
  const ms = new Date(value).getTime();
  return Number.isFinite(ms) ? ms : null;
}

function normalizeExpectedInterval(value) {
  const n = Number(value);
  if (!Number.isFinite(n)) return DEFAULT_EXPECTED_INTERVAL_S;
  return Math.max(5, Math.min(600, n));
}

function routeGapThresholdSeconds(expectedIntervalS) {
  return Math.max(
    MIN_GAP_THRESHOLD_S,
    normalizeExpectedInterval(expectedIntervalS) * GAP_INTERVAL_MULTIPLIER
  );
}

function routeEligibilityReason(point) {
  if (!point || !Number.isFinite(Number(point.lat)) || !Number.isFinite(Number(point.lng))) {
    return 'invalid_coordinate';
  }
  if (point.is_mock === true) return 'mock_location';
  const accuracy = Number(point.gps_accuracy_m ?? point.accuracy_m);
  if (Number.isFinite(accuracy) && accuracy > MAX_ROUTE_ACCURACY_M) return 'low_accuracy';
  const speed = Number(point.speed_kmh);
  if (Number.isFinite(speed) && speed > IMPOSSIBLE_SPEED_KMH) return 'impossible_speed';
  return null;
}

function factualGap({ fromAt, toAt, fromPointId = null, toPointId = null, reason }) {
  const fromMs = finiteDateMs(fromAt);
  const toMs = finiteDateMs(toAt);
  if (fromMs == null || toMs == null || toMs <= fromMs) return null;
  return {
    type: 'gap',
    at: fromAt,
    end_at: toAt,
    duration_s: Math.round((toMs - fromMs) / 1000),
    from_point_id: fromPointId == null ? null : String(fromPointId),
    to_point_id: toPointId == null ? null : String(toPointId),
    reason,
    label: 'Location gap',
    detail: 'No GPS fixes were recorded for this interval.',
  };
}

function comparePoints(a, b) {
  const am = finiteDateMs(a.recorded_at) ?? 0;
  const bm = finiteDateMs(b.recorded_at) ?? 0;
  if (am !== bm) return am - bm;
  try {
    return BigInt(a.id ?? 0) < BigInt(b.id ?? 0) ? -1
      : BigInt(a.id ?? 0) > BigInt(b.id ?? 0) ? 1 : 0;
  } catch {
    return String(a.id ?? '').localeCompare(String(b.id ?? ''));
  }
}

/**
 * Annotate every raw point and split it into continuous, route-eligible runs.
 *
 * @returns {{points:Array,segments:Array<Array>,gaps:Array,routeBreaks:Array,
 *   routeDistanceM:number,gpsCoveredDurationS:number,continuityThresholdS:number,
 *   sessionDurationS:number|null,coveragePercent:number|null}}
 */
function analyzeMovementRoute(rawPoints = [], options = {}) {
  const expectedIntervalS = normalizeExpectedInterval(options.expectedIntervalS);
  const thresholdS = routeGapThresholdSeconds(expectedIntervalS);
  const thresholdMs = thresholdS * 1000;
  const sorted = Array.isArray(rawPoints)
    ? rawPoints.map((p) => ({ ...p })).sort(comparePoints)
    : [];
  const points = [];
  const segments = [];
  const gaps = [];
  const routeBreaks = [];
  let segment = null;
  let previous = null;
  let routeDistanceM = 0;
  let gpsCoveredDurationS = 0;
  let mockPointCount = 0;
  let lowAccuracyPointCount = 0;
  let impossibleJumpCount = 0;
  const reasonCounts = {};

  const countReason = (reason) => {
    if (!reason) return;
    reasonCounts[reason] = (reasonCounts[reason] || 0) + 1;
  };

  for (const raw of sorted) {
    const currentMs = finiteDateMs(raw.recorded_at);
    const eligibilityReason = routeEligibilityReason(raw);
    if (eligibilityReason === 'mock_location') mockPointCount += 1;
    if (eligibilityReason === 'low_accuracy') lowAccuracyPointCount += 1;
    if (eligibilityReason === 'impossible_speed') impossibleJumpCount += 1;
    const routeEligible = eligibilityReason == null && currentMs != null;
    let routeBreakBefore = false;
    let routeBreakReason = null;
    let segmentDistanceM = null;
    let gapBeforeS = null;

    if (previous != null) {
      const previousMs = finiteDateMs(previous.recorded_at);
      const elapsedMs = currentMs == null || previousMs == null ? null : currentMs - previousMs;
      if (elapsedMs != null) gapBeforeS = Math.max(0, Math.round(elapsedMs / 1000));
      const previousEligible = previous.route_eligible === true;
      if (!previousEligible || !routeEligible) {
        routeBreakBefore = true;
        routeBreakReason = eligibilityReason || previous.route_ineligible_reason || 'untrusted_point';
      } else if (!(elapsedMs > 0)) {
        routeBreakBefore = true;
        routeBreakReason = 'non_monotonic_time';
      } else if (elapsedMs > thresholdMs) {
        routeBreakBefore = true;
        routeBreakReason = 'no_fix';
        countReason('no_fix');
        const gap = factualGap({
          fromAt: previous.recorded_at,
          toAt: raw.recorded_at,
          fromPointId: previous.id,
          toPointId: raw.id,
          reason: 'no_fix',
        });
        if (gap) gaps.push(gap);
      } else {
        const metres = haversineMeters(previous.lat, previous.lng, raw.lat, raw.lng);
        if (Number.isFinite(metres)) {
          const hours = elapsedMs / 3600000;
          const speedKmh = hours > 0 ? (metres / 1000) / hours : Number.POSITIVE_INFINITY;
          if (!Number.isFinite(speedKmh) || speedKmh > IMPOSSIBLE_SPEED_KMH) {
            routeBreakBefore = true;
            routeBreakReason = 'impossible_speed';
          } else {
            segmentDistanceM = Math.round(metres);
            routeDistanceM += segmentDistanceM;
            gpsCoveredDurationS += elapsedMs / 1000;
          }
        } else {
          routeBreakBefore = true;
          routeBreakReason = 'invalid_coordinate';
        }
      }
    }

    const point = {
      ...raw,
      is_mock: raw.is_mock === true,
      route_eligible: routeEligible,
      route_break_before: routeBreakBefore,
      route_break_reason: routeBreakReason,
      route_ineligible_reason: eligibilityReason,
      gap_before_s: gapBeforeS,
      // This is the factual drawable leg, not the legacy stored chord.  NULL at
      // a coverage/integrity break is intentional and prevents distance drift.
      segment_distance_m: segmentDistanceM,
    };
    points.push(point);

    if (routeBreakBefore && routeBreakReason !== 'no_fix') {
      countReason(routeBreakReason);
      if (routeBreakReason === 'impossible_speed'
          && eligibilityReason !== 'impossible_speed'
          && previous?.route_ineligible_reason !== 'impossible_speed') {
        impossibleJumpCount += 1;
      }
      routeBreaks.push({
        at: previous?.recorded_at ?? point.recorded_at,
        end_at: point.recorded_at,
        from_point_id: previous?.id == null ? null : String(previous.id),
        to_point_id: point.id == null ? null : String(point.id),
        reason: routeBreakReason,
      });
    }
    if (!routeEligible) {
      segment = null;
    } else {
      if (segment == null || routeBreakBefore) {
        segment = [];
        segments.push(segment);
      }
      segment.push(point);
    }
    previous = point;
  }

  const first = points[0] || null;
  const last = points[points.length - 1] || null;
  if (first && options.startedAt != null) {
    const startMs = finiteDateMs(options.startedAt);
    const firstMs = finiteDateMs(first.recorded_at);
    if (startMs != null && firstMs != null && firstMs - startMs > thresholdMs) {
      const gap = factualGap({
        fromAt: options.startedAt,
        toAt: first.recorded_at,
        toPointId: first.id,
        reason: 'no_fix_after_start',
      });
      if (gap) {
        gaps.unshift(gap);
        countReason('no_fix_after_start');
      }
    }
  }
  const coverageEnd = options.endedAt ?? options.now ?? null;
  if (last && coverageEnd != null) {
    const lastMs = finiteDateMs(last.recorded_at);
    const endMs = finiteDateMs(coverageEnd);
    if (lastMs != null && endMs != null && endMs - lastMs > thresholdMs) {
      const reason = options.endedAt != null ? 'no_fix_before_end' : 'no_fix_current';
      const gap = factualGap({
        fromAt: last.recorded_at,
        toAt: coverageEnd,
        fromPointId: last.id,
        reason,
      });
      if (gap) {
        gaps.push(gap);
        countReason(reason);
      }
    }
  }
  if (!first && options.startedAt != null && coverageEnd != null) {
    const gap = factualGap({
      fromAt: options.startedAt,
      toAt: coverageEnd,
      reason: 'no_fixes',
    });
    if (gap && gap.duration_s > thresholdS) {
      gaps.push(gap);
      countReason('no_fixes');
    }
  }

  const durationEnd = options.endedAt ?? options.now ?? null;
  const startedMs = finiteDateMs(options.startedAt);
  const endedMs = finiteDateMs(durationEnd);
  const sessionDurationS = startedMs == null || endedMs == null
    ? null
    : Math.max(0, Math.round((endedMs - startedMs) / 1000));
  const coveredRounded = Math.max(0, Math.round(gpsCoveredDurationS));
  const coveragePercent = sessionDurationS == null || sessionDurationS <= 0
    ? null
    : Math.max(0, Math.min(100, Math.round((coveredRounded / sessionDurationS) * 1000) / 10));

  return {
    points,
    segments,
    gaps,
    routeBreaks,
    routeDistanceM,
    gpsCoveredDurationS: coveredRounded,
    continuityThresholdS: thresholdS,
    expectedIntervalS,
    sessionDurationS,
    coveragePercent,
    integrity: {
      mock_point_count: mockPointCount,
      low_accuracy_point_count: lowAccuracyPointCount,
      impossible_jump_count: impossibleJumpCount,
      mock_signal_is_device_reported: true,
      reason_counts: reasonCounts,
    },
  };
}

module.exports = {
  DEFAULT_EXPECTED_INTERVAL_S,
  MAX_ROUTE_ACCURACY_M,
  analyzeMovementRoute,
  normalizeExpectedInterval,
  routeEligibilityReason,
  routeGapThresholdSeconds,
};
