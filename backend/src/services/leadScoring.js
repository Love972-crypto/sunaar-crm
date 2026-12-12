'use strict';

// ============================================================================
// D166 + D167 — rule-based + behavioral lead scoring (apptask Week 34). PURE + deterministic
// so the core logic unit-tests with NO database (test/leadScoring.test.js).
//
// MODEL v2 (D167) extends the V1 rule signals with two BEHAVIORAL signals — call talk-time
// ("conversation length") and WhatsApp inbound replies ("responsiveness") — and reserves an
// `intent` slot for transcript-derived intent. Transcription (D161-164) is PARKED
// (docs/pending/AI-CALLING-DEFERRED.md), so `intent` is a presence-gated NULL slot worth 0 now:
// its absence NEVER depresses a score (the other six components already sum to 100), and it
// lights up later when transcripts exist — no re-weighting churn for today's leads.
//
// CRITICAL: the score is written ONLY to customers.score_computed — DELIBERATELY separate from
// customers.score_current (aliased to {var:score} in ruleEngine.enrich(); writing it would fire
// every tenant's score automation = a storm). The sweeper writes score_computed via a plain
// UPDATE and emits NO domain event.
//
// NO demographics (gender / marital_status / dob / city) — DPDP §5 forbids automated profiling
// on them. Only observable BUSINESS + BEHAVIORAL signals are scored, and every component is
// recorded in the breakdown so the score is explainable ("why 80?").
//
// Component weights (max points) — sum to 100:
//   source 20 · recency 20 · calls 15 · callDepth 10 · waReplies 20 · stage 15 · intent 0(reserved)
// ============================================================================

const MODEL_VERSION = 'v2';

// Source quality — a warmer intent channel scores higher. Unknown/other → SOURCE_DEFAULT.
const SOURCE_POINTS = {
  referral: 20,
  website_form: 17,
  web_form: 17, // the value leadIngest actually writes
  fb_lead_ads: 16,
  facebook_message: 14,
  google_sheets: 10,
  webhook: 10,
  instagram_dm: 14,
  whatsapp: 14,
  whatsapp_inbound: 14,
  phone_call: 12,
  manual: 8,
  excel_import: 6,
};
const SOURCE_DEFAULT = 8;
const SOURCE_MAX = 20;

// Pipeline progression. 'lost' is special-cased (whole score → 0).
const STAGE_POINTS = { lead: 5, opportunity: 10, customer: 13, won: 15 };
const STAGE_MAX = 15;

const RECENCY_MAX = 20;
const CALLS_MAX = 15;
const CALL_DEPTH_MAX = 10;
const WA_MAX = 20;
const SCORE_MIN = 0;
const SCORE_MAX = 100;

function clamp(n, lo, hi) {
  return Math.max(lo, Math.min(hi, n));
}

// Whole days from `at` to `now` (>= 0). null if `at` is missing/unparseable.
function daysSince(at, now) {
  if (!at) return null;
  const t = new Date(at).getTime();
  if (!Number.isFinite(t)) return null;
  return Math.max(0, Math.floor((now.getTime() - t) / 86400000));
}

// Closer contact = more points. null (never contacted) → cold → 0.
function recencyPoints(days) {
  if (days === null) return 0;
  if (days <= 3) return 20;
  if (days <= 7) return 15;
  if (days <= 14) return 10;
  if (days <= 30) return 5;
  return 0;
}

// Engagement: call volume (capped at 3) + a small bonus for a recent (<=7d) call.
function callPoints(callCount, daysSinceLastCall) {
  const volume = clamp(Number(callCount) || 0, 0, 3) * 4; // up to 12
  const recentBonus = daysSinceLastCall !== null && daysSinceLastCall <= 7 ? 3 : 0;
  return clamp(volume + recentBonus, 0, CALLS_MAX);
}

// D167 "conversation length": total talk-time, 1 point per whole minute, capped at 10.
function callDepthPoints(totalCallSeconds) {
  const minutes = Math.floor((Number(totalCallSeconds) || 0) / 60);
  return clamp(minutes, 0, CALL_DEPTH_MAX);
}

// D167 "responsiveness": how many inbound replies the customer sent (capped at 5), 4 pts each.
function waPoints(waInboundCount) {
  return clamp(clamp(Number(waInboundCount) || 0, 0, 5) * 4, 0, WA_MAX);
}

// computeScore(signals, now) → { score, version, breakdown }.
// signals: { source, lifecycleStage, callCount, lastCallAt, totalCallSeconds,
//            lastContactedAt, lastEngagedAt, waInboundCount }.
// Any other keys (e.g. demographics) are IGNORED by construction.
function computeScore(signals = {}, now = new Date()) {
  const {
    source = null,
    lifecycleStage = 'lead',
    callCount = 0,
    lastCallAt = null,
    totalCallSeconds = 0,
    lastContactedAt = null,
    lastEngagedAt = null,
    waInboundCount = 0,
  } = signals;

  // A lost lead is dead — score 0 regardless of other signals (explainable, not a black box).
  if (lifecycleStage === 'lost') {
    return {
      score: 0,
      version: MODEL_VERSION,
      breakdown: {
        version: MODEL_VERSION,
        total: 0,
        components: { stage: { value: 'lost', points: 0, note: 'lost lead' } },
      },
    };
  }

  const srcKey = String(source || '').toLowerCase();
  const srcPts = clamp(srcKey in SOURCE_POINTS ? SOURCE_POINTS[srcKey] : SOURCE_DEFAULT, 0, SOURCE_MAX);

  // Recency = the most recent of last engagement / last contact.
  const dContact = daysSince(lastContactedAt, now);
  const dEngage = daysSince(lastEngagedAt, now);
  const recencyDays = [dContact, dEngage].reduce(
    (m, d) => (d === null ? m : m === null ? d : Math.min(m, d)),
    null
  );
  const recPts = recencyPoints(recencyDays);

  const dCall = daysSince(lastCallAt, now);
  const calls = Number(callCount) || 0;
  const callPts = callPoints(calls, dCall);
  const depthPts = callDepthPoints(totalCallSeconds);

  const waCount = Number(waInboundCount) || 0;
  const waPts = waPoints(waCount);

  const stagePts = clamp(STAGE_POINTS[lifecycleStage] != null ? STAGE_POINTS[lifecycleStage] : 0, 0, STAGE_MAX);

  const total = clamp(
    Math.round(srcPts + recPts + callPts + depthPts + waPts + stagePts),
    SCORE_MIN,
    SCORE_MAX
  );

  return {
    score: total,
    version: MODEL_VERSION,
    breakdown: {
      version: MODEL_VERSION,
      total,
      components: {
        source: { value: source || 'unknown', points: srcPts },
        recency: { days_since_contact: recencyDays, points: recPts },
        calls: { count: calls, days_since_last: dCall, points: callPts },
        callDepth: { total_seconds: Number(totalCallSeconds) || 0, points: depthPts },
        waReplies: { inbound_count: waCount, points: waPts },
        stage: { value: lifecycleStage, points: stagePts },
        // Reserved presence-gated slot — lights up when call transcripts ship (D161-164 parked).
        intent: { value: null, points: 0, note: 'transcripts deferred' },
      },
    },
  };
}

module.exports = {
  computeScore,
  MODEL_VERSION,
  SOURCE_POINTS,
  STAGE_POINTS,
  SCORE_MIN,
  SCORE_MAX,
};
