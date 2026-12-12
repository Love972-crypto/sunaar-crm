'use strict';

// ============================================================================
// Time-trigger cron scanner (Day 122 · §7.11) — the producer for automation triggers
// that have NO route mutation to hook: a CLOCK CROSSING is the trigger, so a per-minute
// cron must SCAN. It EMITS anvatrix.domain_events rows (which the Day-121
// automationDispatcher then drains) — it NEVER executes actions itself (Day 124).
//
// Triggers shipped: customer.birthday, customer.anniversary. customer.idle is DEFERRED to
// Day 123 (it needs a per-rule idle threshold from the automations table, which does not
// exist yet) — scanIdle() is a no-op stub.
//
// Design (locked by the Day-122 plan review):
//   • SET-BASED, not a claim loop. Each (timezone × trigger) is ONE
//     INSERT … SELECT … ON CONFLICT (tenant_id, dedupe_key) DO NOTHING. There is no mutable
//     flag on customers to FOR-UPDATE-claim; the partial unique index ux_domain_events_dedupe
//     is the SOLE idempotency arbiter, so two ticks / two instances collide harmlessly.
//   • ONCE PER DAY via dedupe_key = '<event_type>:<customerId>:<branch-local-date>'. A
//     per-minute scan re-runs all day; every run after the first hits ON CONFLICT → no-op.
//   • BRANCH-LOCAL "today" computed BY THE DB CLOCK ((now() AT TIME ZONE tz)::date), NEVER a
//     JS clock — a JS/DB split clock is a real cross-midnight double-fire. The cron iterates
//     the DISTINCT branch timezones (+ the default for branch_id IS NULL customers) so the
//     month/day match values are CONSTANTS per query → the dob/doa expression index is sargable.
//   • LEFT JOIN branches + COALESCE(b.timezone, default): customers.branch_id is nullable
//     (ON DELETE SET NULL); an INNER JOIN or a bare b.timezone would SILENTLY drop branch-less
//     customers (NULL timezone → NULL date → no match).
//   • source='automation', generation=0, actor_user_id=NULL — a system-originated ROOT trigger
//     (not a human mutation, not an action cascade). Day-124 anti-loop is GENERATION-based, so a
//     gen-0 automation event still fires rules.
//   • do_not_contact = FALSE at the SCAN (DPDP): a Day-124 create_task/email action is not gated
//     by whatsappPolicy, so an opted-out customer must never enter the ledger as a greeting trigger.
//   • Birthday/anniversary fire for ALL lifecycle stages INCLUDING 'won' — a won customer is
//     exactly who D127's "Birthday WhatsApp" template greets. (The brief's "won/lost must not
//     fire" applies to IDLE, an agent-productivity signal — and idle is deferred.)
//   • Feb-29 birthdays SILENTLY skip in non-leap years (EXTRACT(DAY)=29 never equals day 28) — a
//     product decision that keeps the index sargable (no leap-year OR-predicate).
//
// DISABLED by default (config.timeTriggers.sweeperEnabled=false) until Day 123's rule matcher
// replaces the no-op consumer — enabling it sooner would burn every emitted event to 'processed'
// with no action (Day 123 flips the default). Cross-tenant → adminPool. tick({ tenantId }) scopes
// to one tenant's fixtures (tests). No per-row pg_notify — the dispatcher's catch-up sweep
// (<=15s) drains these; once-a-day events are not latency-sensitive.
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const eventBus = require('../services/eventBus');

// trigger → its DATE column. col is a hard-coded internal constant (NOT user input) → safe to
// interpolate. eventType MUST be in eventBus.DOMAIN_EVENT_TYPES (asserted at load below).
const TRIGGERS = [
  { eventType: 'customer.birthday', kind: 'birthday', col: 'dob' },
  { eventType: 'customer.anniversary', kind: 'anniversary', col: 'doa' },
];

// Fail LOUD at load if a trigger string was typo'd / dropped from DOMAIN_EVENT_TYPES.
// insertEvent does NOT validate the type (only emit() does), so without this a typo would
// silently write an unroutable event_type that the Day-123 matcher never matches.
for (const t of TRIGGERS) {
  if (!eventBus.isKnownEventType(t.eventType)) {
    throw new Error(`[time-trigger] '${t.eventType}' is not in eventBus.DOMAIN_EVENT_TYPES`);
  }
}
if (!eventBus.isKnownEventType('customer.idle')) {
  throw new Error("[time-trigger] 'customer.idle' is not in eventBus.DOMAIN_EVENT_TYPES");
}

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// Distinct branch timezones in scope, PLUS the default (for branch_id IS NULL customers, whose
// COALESCE(b.timezone, default) lands in the default group).
async function timezones(client, tenantId) {
  const params = [];
  let where = '';
  if (tenantId) { params.push(tenantId); where = ` WHERE tenant_id = $${params.length}`; }
  const { rows } = await client.query(`SELECT DISTINCT timezone FROM anvatrix.branches${where}`, params);
  const set = new Set(rows.map((r) => r.timezone).filter(Boolean));
  set.add(config.timeTriggers.defaultTimezone);
  return [...set];
}

// Today's (month, day, ymd) in `tz`, by the DB clock. ::int so node-pg returns JS numbers (the
// scan's WHERE keeps EXTRACT uncast to stay byte-identical to the index expression).
async function tzToday(client, tz) {
  const { rows } = await client.query(
    `SELECT EXTRACT(MONTH FROM (now() AT TIME ZONE $1)::date)::int AS m,
            EXTRACT(DAY   FROM (now() AT TIME ZONE $1)::date)::int AS d,
            (now() AT TIME ZONE $1)::date::text AS ymd`,
    [tz]
  );
  return rows[0];
}

// Emit every matching customer's event for ONE (tz, trigger). Set-based + idempotent.
async function scanTrigger(client, { tz, m, d, ymd, eventType, kind, col }, tenantId) {
  const params = [tz, m, d, ymd, eventType, kind];
  let tclause = '';
  if (tenantId) { params.push(tenantId); tclause = ` AND c.tenant_id = $${params.length}`; }
  // NOTE: EXTRACT(... FROM c.${col}) is UNCAST here on purpose — byte-identical to ix_cust_dob_md /
  // ix_cust_doa_md so the partial index is used. The partial predicate (col NOT NULL + not deleted)
  // is a subset of this WHERE, so the index covers it; do_not_contact / tz are residual filters.
  const res = await client.query(
    `INSERT INTO anvatrix.domain_events
       (tenant_id, event_type, entity_type, entity_id, actor_user_id, payload, dedupe_key, source, generation)
     SELECT c.tenant_id, $5, 'customer', c.id, NULL,
            jsonb_build_object('kind', $6::text, 'branch_local_date', $4::text,
                               'assigned_agent_id', c.assigned_agent_id, 'branch_id', c.branch_id),
            $5 || ':' || c.id::text || ':' || $4::text,
            'automation', 0
       FROM anvatrix.customers c
       LEFT JOIN anvatrix.branches b ON b.id = c.branch_id AND b.tenant_id = c.tenant_id
      WHERE c.${col} IS NOT NULL
        AND c.deleted_at IS NULL
        AND c.do_not_contact = FALSE
        AND EXTRACT(MONTH FROM c.${col}) = $2
        AND EXTRACT(DAY   FROM c.${col}) = $3
        AND COALESCE(b.timezone, $1) = $1${tclause}
     ON CONFLICT (tenant_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING`,
    params
  );
  return res.rowCount;
}

// Day-123 idle scan. For each ENABLED customer.idle rule (its trigger.idle_minutes is the window),
// emit customer.idle for that tenant's customers untouched past the window. Set-based + idempotent.
// The dedupe_key buckets on the customer's idle-ANCHOR (COALESCE(last_contacted_at, created_at)) /
// window — byte-identical to the WHERE anchor — so it suppresses re-fires WITHIN one idle stretch
// but RE-fires after the agent touches the customer (anchor advances → new bucket). rule_id is in
// the key so a 24h-rule and a 72h-rule on the same customer don't collide. Excludes won/lost +
// requires an assignee (idle is an agent-productivity signal); do_not_contact is NOT filtered here
// (an idle action may be internal, e.g. escalate — Day-124 gates any outbound channel). NOTE: on
// first enable, all currently-idle customers fire once (bounded one-time burst; dedupe prevents repeat).
async function scanIdle(client, tenantId) {
  const params = [];
  let tclause = '';
  if (tenantId) { params.push(tenantId); tclause = ` AND tenant_id = $${params.length}`; }
  const { rows: rules } = await client.query(
    `SELECT id, tenant_id, (trigger->>'idle_minutes')::int AS idle_minutes
       FROM anvatrix.automations
      WHERE enabled = TRUE AND (trigger->>'event_type') = 'customer.idle'
        AND (trigger->>'idle_minutes') ~ '^[0-9]+$'${tclause}`,
    params
  );
  let emitted = 0;
  for (const rule of rules) {
    if (!rule.idle_minutes || rule.idle_minutes <= 0) continue;
    try {
      // eslint-disable-next-line no-await-in-loop
      const r = await client.query(
        `INSERT INTO anvatrix.domain_events
           (tenant_id, event_type, entity_type, entity_id, actor_user_id, payload, dedupe_key, source, generation)
         SELECT c.tenant_id, 'customer.idle', 'customer', c.id, NULL,
                jsonb_build_object('kind', 'idle', 'idle_minutes', $2::int, 'rule_id', $1::uuid,
                                   'assigned_agent_id', c.assigned_agent_id, 'lifecycle_stage', c.lifecycle_stage),
                'customer.idle:' || c.id::text || ':' || $1::text || ':' ||
                  floor(extract(epoch FROM COALESCE(c.last_contacted_at, c.created_at)) / ($2::int * 60))::bigint::text,
                'automation', 0
           FROM anvatrix.customers c
          WHERE c.tenant_id = $3
            AND c.deleted_at IS NULL
            AND c.assigned_agent_id IS NOT NULL
            AND c.lifecycle_stage NOT IN ('won', 'lost')
            AND COALESCE(c.last_contacted_at, c.created_at) < now() - ($2::int * interval '1 minute')
         ON CONFLICT (tenant_id, dedupe_key) WHERE dedupe_key IS NOT NULL DO NOTHING`,
        [rule.id, rule.idle_minutes, rule.tenant_id]
      );
      emitted += r.rowCount;
    } catch (e) {
      logger.error({ err: e.message, ruleId: rule.id }, '[time-trigger] idle scan failed');
    }
  }
  return emitted;
}

// One sweep: for each in-scope timezone, emit birthday + anniversary events. ONE adminPool client
// for the whole tick (each scan is a single set-based statement; no per-row connect). Continues past
// a failing (tz, trigger) so one bad scan can't stall the rest. Pass { tenantId } to scope (tests).
async function tick({ tenantId } = {}) {
  if (running) return 0;
  running = true;
  let emitted = 0;
  const client = await adminPool.connect();
  try {
    const tzs = await timezones(client, tenantId);
    for (const tz of tzs) {
      // eslint-disable-next-line no-await-in-loop
      const today = await tzToday(client, tz);
      for (const trig of TRIGGERS) {
        try {
          // eslint-disable-next-line no-await-in-loop
          emitted += await scanTrigger(client, { tz, ...today, ...trig }, tenantId);
        } catch (e) {
          logger.error({ err: e.message, tz, eventType: trig.eventType }, '[time-trigger] scan failed');
        }
      }
    }
    // eslint-disable-next-line no-await-in-loop
    emitted += await scanIdle(client, tenantId); // Day-123 no-op
  } catch (e) {
    logger.error({ err: e.message }, '[time-trigger] tick failed');
  } finally {
    client.release();
    running = false;
  }
  return emitted;
}

// Start the interval. Called ONLY from server.start(); DISABLED by default until Day 123.
function start() {
  if (timer) return;
  if (!config.timeTriggers.sweeperEnabled) {
    logger.info('[time-trigger] sweeper disabled by config (TIME_TRIGGER_SWEEPER_ENABLED) — enabled in Day 123');
    return;
  }
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[time-trigger] tick crash'));
    active.finally(() => { active = null; });
  }, config.timeTriggers.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.timeTriggers.sweepIntervalMs }, '[time-trigger] sweeper started');
}

// Stop the interval AND await any in-flight tick so shutdown never races pool.end(). MUST be
// stopped BEFORE automationDispatcher.stop() (producer before consumer).
async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  const inFlight = active;
  if (inFlight) {
    try { await inFlight; } catch { /* already logged by the interval .catch */ }
  }
  running = false;
}

module.exports = { tick, scanTrigger, tzToday, timezones, start, stop, TRIGGERS };
