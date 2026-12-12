// ============================================================================
// services/compliance.js — DPDP Act 2023 §10.4 call/recording-disclosure +
// consent strings, in EN and HI (the ICP is a Hindi-first Indian SMB owner).
//
// A single, version-controlled home for the legally-load-bearing disclosure
// copy so the recording-disclosure obligation isn't scattered or missing.
// CONSTANTS ONLY — no DB, no migration, no route. Surfaced by the call /
// recording flow + the consent UI when those ship. Author: Day 68 (the
// long-overdue file specced on Day 44).
//
// 🔴 Keep EN and HI semantically EQUIVALENT — a Hindi user must receive the
// same disclosure, not a weaker one. If you change EN, change HI in the same
// commit (and have a fluent speaker review — machine-translated legal text is
// itself a liability).
// ============================================================================

// Shown/played BEFORE a call is recorded (DPDP requires informed consent to
// the recording, not a buried clause). The caller proceeds only after this.
const recordingDisclosure = {
  en:
    'This call may be recorded for quality, training and record-keeping '
    + 'purposes. By continuing, you consent to the recording. You can ask us '
    + 'not to record at any time.',
  hi:
    'गुणवत्ता, प्रशिक्षण और रिकॉर्ड रखने के उद्देश्य से इस कॉल को रिकॉर्ड किया जा सकता है। '
    + 'जारी रखकर, आप रिकॉर्डिंग के लिए अपनी सहमति देते हैं। आप कभी भी हमें रिकॉर्ड न करने के लिए कह सकते हैं।',
};

const RECORDING_DISCLOSURE_REQUIRED_INDUSTRIES = new Set([
  'loan_dsa',
  'collection_nbfc',
  'insurance',
]);

// Generic data-processing consent line (e.g. at lead capture / sign-up),
// pointing to the Privacy Policy as the basis under the DPDP Act.
const dataConsent = {
  en:
    'We process your personal data to provide and improve this service, as '
    + 'described in our Privacy Policy. You can withdraw consent or raise a '
    + 'grievance at any time.',
  hi:
    'हम इस सेवा को प्रदान करने और बेहतर बनाने के लिए आपके व्यक्तिगत डेटा को संसाधित करते हैं, '
    + 'जैसा कि हमारी गोपनीयता नीति में बताया गया है। आप कभी भी सहमति वापस ले सकते हैं या शिकायत दर्ज कर सकते हैं।',
};

// The named grievance contact (kept here too so a single change propagates).
const grievance = {
  officer: 'Vipin Panchal (Founder)',
  email: 'admin@anvatrix.org',
  responseHours: 72,
};

// Day 149 — the CURRENT Data Processing Agreement version. v2.0 (2026-06-26) publishes the full
// sub-processor list (Meta, MSG91, Resend, Razorpay, Cloudflare, Neon, Firebase). Bump this when the
// DPA text changes; tenants whose tenants.settings.dpa_signed_version != this are prompted to re-sign.
const DPA_VERSION = 'v2.0';

// A tenant has signed the current DPA iff their stored signed version matches DPA_VERSION.
function dpaSignedVersion(row) {
  const v = tenantSettings(row).dpa_signed_version;
  return typeof v === 'string' && v ? v : null;
}
function dpaNeedsResign(row) {
  return dpaSignedVersion(row) !== DPA_VERSION;
}

// Resolve a disclosure for a locale, defaulting to English for any unknown lang.
function disclosure(set, lang) {
  const obj = { recordingDisclosure, dataConsent }[set];
  if (!obj) return null;
  return obj[lang === 'hi' ? 'hi' : 'en'];
}

function tenantSettings(row) {
  return row && row.settings && typeof row.settings === 'object'
    ? row.settings
    : {};
}

// True when the tenant's INDUSTRY is one of the regulated ones (loan_dsa /
// collection_nbfc / insurance). Industry-only — distinct from the broader
// `recordingDisclosureRequired`, which ALSO honours a per-tenant settings opt-in.
function isRegulatedIndustry(row) {
  const industry = String(row && row.industry ? row.industry : '')
    .trim()
    .toLowerCase();
  return RECORDING_DISCLOSURE_REQUIRED_INDUSTRIES.has(industry);
}

function recordingDisclosureRequired(row) {
  const settings = tenantSettings(row);
  if (isRegulatedIndustry(row)) return true;
  return settings.recording_disclosure_required === true;
}

function recordingDisclosurePreamble(row) {
  const text = tenantSettings(row).recording_disclosure_preamble;
  return typeof text === 'string' && text.trim() ? text.trim() : null;
}

// Day 101 — the admin's one-time "auto-attest disclosure for all calls" switch. When ON, every
// agent's app stamps the standing disclosure proof on every recording automatically, so recordings
// upload with NO per-call attestation. Only meaningful when disclosure is required + a preamble is
// configured; the app gates on those before honouring it. Off by default (explicit opt-in).
function recordingDisclosureAutoAttest(row) {
  return tenantSettings(row).recording_disclosure_auto_attest === true;
}

// Day 97 — how many days a tenant's call recordings are kept before the expiry sweeper
// soft-deletes them. Two deliberate rules:
//   • REGULATED industries (loan_dsa / collection_nbfc / insurance) return null = EXEMPT
//     from auto-deletion. A blanket window could destroy audit evidence they are legally
//     required to retain; they stay un-expired until a per-tenant retention policy ships.
//   • Everyone else reads tenants.settings.recording_retention_days, CLAMPED to
//     [30, 3650] with a 180-day default — so a 0/negative/garbage value (e.g. a future
//     settings UI writing junk) can never collapse expiry to "now" and mass-delete.
// The resolved value is baked into call_recordings.expires_at at confirm time; the sweeper
// reads only expires_at and NEVER re-derives policy (so lowering retention later affects
// only future recordings, never a retroactive delete-storm).
// NOTE: the one-time backfill in db/migrate-call-recordings-expiry.sql re-implements this
// clamp (GREATEST(LEAST(…,3650),30) default 180) + the regulated-industry exemption in SQL.
// If you change these constants or the exempt set, update that migration's backfill to match.
const RECORDING_RETENTION_DEFAULT_DAYS = 180;
const RECORDING_RETENTION_MIN_DAYS = 30;
const RECORDING_RETENTION_MAX_DAYS = 3650;

function recordingRetentionDays(row) {
  if (isRegulatedIndustry(row)) return null;
  const n = Number.parseInt(tenantSettings(row).recording_retention_days, 10);
  if (!Number.isFinite(n)) return RECORDING_RETENTION_DEFAULT_DAYS;
  return Math.min(Math.max(n, RECORDING_RETENTION_MIN_DAYS), RECORDING_RETENTION_MAX_DAYS);
}

function shapeRecordingDisclosure(row, lang = 'en') {
  const preamble = recordingDisclosurePreamble(row);
  return {
    required: recordingDisclosureRequired(row),
    configured: preamble != null,
    auto_attest: recordingDisclosureAutoAttest(row),
    preamble,
    default_text: disclosure('recordingDisclosure', lang),
  };
}

// Office-SIM-only call tracking — the TENANT master switch the app reads to decide
// whether to apply the device-side SIM filter AT ALL. When false, agents keep
// syncing every SIM (today's behaviour); when true, only the agent's chosen office
// SIM is tracked.
//   • An explicit admin choice (settings.office_sim_filtering_enabled === true/false)
//     always wins.
//   • Default: ON for normal tenants, OFF for REGULATED industries — a regulated
//     tenant may be legally obliged to capture ALL business calls, and office-only
//     filtering could drop a business call that happened on the personal SIM. The
//     admin can still opt in (the app shows a warning for regulated tenants).
function officeSimFilteringEnabled(row) {
  const v = tenantSettings(row).office_sim_filtering_enabled;
  if (v === true || v === false) return v; // explicit admin choice wins
  return !isRegulatedIndustry(row);
}

module.exports = {
  recordingDisclosure,
  dataConsent,
  grievance,
  DPA_VERSION,
  dpaSignedVersion,
  dpaNeedsResign,
  disclosure,
  recordingDisclosureRequired,
  recordingDisclosurePreamble,
  recordingDisclosureAutoAttest,
  recordingRetentionDays,
  shapeRecordingDisclosure,
  isRegulatedIndustry,
  officeSimFilteringEnabled,
  RECORDING_DISCLOSURE_REQUIRED_INDUSTRIES,
  RECORDING_RETENTION_DEFAULT_DAYS,
};
