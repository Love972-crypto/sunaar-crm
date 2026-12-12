// Consent-expiry reminder sweeper — Day 78 T5 (§10.3) — STUB / SEAM ONLY (not wired).
//
// WHY A STUB: T5 ("30 days before expiry, send a re-confirmation message") cannot ship a real
// SEND on Day 78. Three hard blockers (all confirmed against the codebase):
//   1. wa_consent_ttl_days defaults to 0 = NEVER EXPIRES (whatsappPolicy.consentTtlDays) — most
//      tenants have no expiry to count back from, so there is nothing to remind about yet.
//   2. No queue infra — an in-request send loop dies on Neon idle-in-txn (the same reason Day 76
//      deferred bulk-send). The real sweeper must claim→stamp→COMMIT, THEN send post-commit.
//   3. No Meta-approved UTILITY re-consent template (24-48h approval) — and a naive send hits the
//      gate catch-22 (consent_expired #3, then the 24h-window #4 for a free-form send).
//
// WHAT THIS SHIPS: the SEAM. The dedup claim column `customers.consent_reminder_sent_at` is
// migrated (reset to NULL on any re-grant by consentManager.applyConsent), and the due-detection
// logic is implemented + unit-testable here. runConsentExpiry() is a READ-ONLY DRY-RUN: it does
// NOT stamp and does NOT send (stamping without sending would burn the fire-once marker before a
// reminder ever goes out). It is NOT started in server.js.
//
// TO ACTIVATE LATER (documented for the future day): (a) add config.consentExpiry
// {sweepIntervalMs, batchLimit, sweeperEnabled}; (b) in runConsentExpiry, claim ONE row at a time
// with `FOR UPDATE OF c SKIP LOCKED`, stamp consent_reminder_sent_at=now(), COMMIT, THEN send a
// Meta-approved UTILITY template post-commit (best-effort; a send failure must NOT roll back the
// stamp); (c) anchor on (expires_at - 30d) so the send fires while consent is STILL valid (avoids
// the consent_expired catch-22); (d) wire start()/stop() into server.js once a template is approved.
const { adminPool } = require('../db');
const logger = require('../logger');

let timer = null;
let running = false;
let active = null;

// PURE: is a 30-days-before-expiry reminder due? granted within (ttl-lead .. ttl) days of asOf.
//   ttlDays <= 0      → never expires      → false
//   no grant time     → unknown age        → false
//   asOf in [expiresAt - leadDays, expiresAt) → due (still VALID, inside the lead window)
function consentExpiryDue(grantedAtIso, ttlDays, asOf = new Date(), leadDays = 30) {
  if (!ttlDays || ttlDays <= 0 || !grantedAtIso) return false;
  const grantMs = new Date(grantedAtIso).getTime();
  if (Number.isNaN(grantMs)) return false;
  const day = 86400000;
  const expiresMs = grantMs + ttlDays * day;
  const remindFromMs = expiresMs - leadDays * day;
  const nowMs = (asOf instanceof Date ? asOf : new Date(asOf)).getTime();
  return nowMs >= remindFromMs && nowMs < expiresMs;
}

// DRY-RUN (stub): return the customers whose consent is within the 30-day pre-expiry window for a
// tenant with a configured TTL and no reminder yet. Writes NOTHING and sends NOTHING. asOfDate is
// the injectable test seam (mirrors onboardingDripSweeper.runDrip). The real version will claim +
// stamp + send (see the TO ACTIVATE note above).
async function runConsentExpiry({ asOfDate, leadDays = 30 } = {}) {
  const asOf = asOfDate ? new Date(asOfDate) : new Date();
  const { rows } = await adminPool.query(
    `SELECT c.tenant_id, c.id AS customer_id,
            GREATEST(
              (c.consent_status->'marketing'->>'at')::timestamptz,
              (c.consent_status->'transactional'->>'at')::timestamptz
            ) AS granted_at,
            COALESCE((t.settings->>'wa_consent_ttl_days')::int, 0) AS ttl_days
       FROM anvatrix.customers c
       JOIN anvatrix.tenants t ON t.id = c.tenant_id
      WHERE c.deleted_at IS NULL
        AND c.consent_reminder_sent_at IS NULL
        AND COALESCE((t.settings->>'wa_consent_ttl_days')::int, 0) > 0
        AND (c.consent_status->'marketing'->>'at' IS NOT NULL
             OR c.consent_status->'transactional'->>'at' IS NOT NULL)`,
  );
  const due = rows.filter((r) =>
    consentExpiryDue(r.granted_at && new Date(r.granted_at).toISOString(), Number(r.ttl_days), asOf, leadDays));
  return { dueCount: due.length, due };
}

async function tick() {
  if (running) return { dueCount: 0, due: [] };
  running = true;
  try {
    return await runConsentExpiry();
  } finally {
    running = false;
  }
}

// Intentionally a no-op unless a future config.consentExpiry.sweeperEnabled exists AND a send body
// is implemented. NOT called from server.js today.
function start(config) {
  const cfg = config && config.consentExpiry;
  if (timer || !cfg || !cfg.sweeperEnabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[consent-expiry] tick crash'));
    if (active && active.finally) active.finally(() => { active = null; });
  }, cfg.sweepIntervalMs);
  if (timer.unref) timer.unref();
  logger.info('[consent-expiry] sweeper started (stub — no send wired)');
}

async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  const inFlight = active;
  if (inFlight) { try { await inFlight; } catch { /* logged */ } }
  running = false;
}

module.exports = { consentExpiryDue, runConsentExpiry, tick, start, stop };
