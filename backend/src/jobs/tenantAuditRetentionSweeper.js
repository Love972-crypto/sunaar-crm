// Tenant audit-log PARTITION-MAINTENANCE sweeper (D-357, split by the owner on 7-Sep-2026).
//
// THIS JOB DOES NOT DELETE ANYTHING. The owner split the two halves of audit retention:
//   1. MAINTENANCE — here, automatic. Make sure the monthly partitions the next few months will
//      need already exist, each with its RLS policies. Safe, idempotent, and it MUST happen: once
//      rows for month M land in the DEFAULT partition, creating M's partition starts failing with
//      the default-overlap error and only a row-move fixes it. "The job stopped" then stops being
//      self-healing — which is exactly why this half runs on a timer.
//   2. RETENTION — the owner's, run by hand: `npm run audit:drop-expired`. This job only REPORTS
//      which partitions have fallen outside the window.
//
// The split is a PRIVILEGE, not a flag. anvatrix.tenant_audit_log_drop_expired() is SECURITY
// INVOKER and granted to no runtime role, so this process could not drop an audit partition even
// if a future edit tried to. The failure mode of forgetting to run the owner command is KEEPING
// TOO MUCH DATA, which for an accountability record is the safe direction.
//
// DEFAULT-OFF ON THE DESTRUCTIVE HALF, and that is a departure from every other sweeper here. The
// reason is in src/config.js next to the flag: the ON-by-default destructive sweepers in this
// codebase are survivable only because a schema-readiness probe holds them inert until a migration
// lands, and tenant_audit_log has no such brake — it already exists, with rows. The startup log line
// states which way the flag is set, so the LOG is the ground truth rather than a registration
// comment (server.js:494 and :498 both currently misstate their sweeper's default, which is the
// failure this comment exists to avoid repeating).
//
// RUNTIME DDL, WHICH IS A FIRST FOR THIS CODEBASE. Neither runtime role can issue DDL of its own
// (has_schema_privilege(anvatrix_app | anvatrix_platform_app, 'anvatrix', 'CREATE') is FALSE, and
// src/config.js says the long-running server never opens the owner pool). So every schema change
// here goes through the SECURITY DEFINER functions defined in db/migrate-tenant-audit-log-partitions.sql,
// which are written to be un-aimable: they take NO relation name, they compute the cutoff and the
// span internally, they floor retention at 400 days regardless of what is passed, they refuse to
// touch the DEFAULT partition, and they re-count each partition immediately before dropping it and
// abort if it holds a single in-window row. This module can therefore ask for maintenance or for
// retention; it cannot ask for a particular table to be destroyed.
//
// Cross-tenant on adminPool (anvatrix_platform_app) — not an RLS bypass: nothing here reads tenant
// rows at all, it moves and removes storage.
const { adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');

const CFG = config.tenantAuditRetention;

// Read-only. The SINGLE definition of "expired" lives in SQL and is shared with the drop function,
// so the thing that REPORTS and the thing that DELETES can never disagree about which partitions
// are outside the window. Kept as an exported constant so a test can assert its shape.
const EXPIRED_SQL = 'SELECT part, range_end FROM anvatrix.tenant_audit_log_expired_partitions($1)';
// Both take numbers only. If a partition NAME ever appears in either of these strings, the
// un-aimable property above has been lost.
const ENSURE_SQL = 'SELECT anvatrix.tenant_audit_log_ensure_partitions($1, $2) AS made';

// The DEFAULT partition is what stops an out-of-range INSERT from raising "no partition of relation
// found for row" inside trg_domain_events_audit_capture — an AFTER INSERT trigger on domain_events,
// so that error aborts the PRODUCER's transaction, i.e. an ordinary business write. Dropping it
// would not degrade the audit screen, it would take writes down.
const DEFAULT_PARTITION = 'tenant_audit_log_default';

let timer = null;
let running = false; // in-process overlap guard
let active = null; // in-flight tick() promise (so stop() can await it)

// Independent JS-side verification of what the SQL selector handed back, run BEFORE the drop
// function is called. The SQL already refuses the default and anything whose range end is not past
// the cutoff; this is the second opinion, and it is the reason a change to that SQL cannot quietly
// widen what gets destroyed. Throws rather than filtering: a selector returning something it should
// not have is a broken invariant, not a row to skip, and the correct response is to drop NOTHING
// this tick and say so loudly.
function assertDroppable(rows, cutoffMs) {
  for (const row of rows || []) {
    const name = row && row.part;
    if (!name) throw new Error('audit retention: selector returned a row with no partition name');
    if (name === DEFAULT_PARTITION) {
      throw new Error(`audit retention: selector returned the DEFAULT partition (${name}) — refusing to drop anything`);
    }
    const end = row.range_end instanceof Date ? row.range_end.getTime() : Date.parse(row.range_end);
    if (!Number.isFinite(end)) {
      throw new Error(`audit retention: ${name} has an unreadable range end — refusing to drop anything`);
    }
    if (end > cutoffMs) {
      throw new Error(`audit retention: ${name} ends ${new Date(end).toISOString()}, inside the window — refusing to drop anything`);
    }
  }
  return rows || [];
}

// Cached dependency probe, the house shape (callLogRetentionSweeper.sweepDepsReady). Until
// db/migrate-tenant-audit-log-partitions.sql AND db/rls.sql have been applied, every tick is a clean
// no-op instead of an error every six hours. apply_partition_rls is included on purpose: without it
// the ensure function refuses to create anything, because a partition born without a tenant_iso
// policy is immediately readable across tenants by anvatrix_app (default privileges arrive on their
// own; policies do not).
let _depsReady;
async function sweepDepsReady(pool = adminPool) {
  // Only the real pool's answer is cached: an injected test pool must re-probe every time, or one
  // test's fixture would decide the next one's.
  if (pool === adminPool && _depsReady === true) return true;
  try {
    const { rows } = await pool.query(
      `SELECT (SELECT relkind FROM pg_class WHERE oid = to_regclass('anvatrix.tenant_audit_log')) = 'p'
          AND to_regprocedure('anvatrix.tenant_audit_log_ensure_partitions(int, int)') IS NOT NULL
          AND to_regprocedure('anvatrix.tenant_audit_log_expired_partitions(int)') IS NOT NULL
          AND to_regprocedure('anvatrix.apply_partition_rls(regclass)') IS NOT NULL AS ok`
    );
    const ok = !!(rows[0] && rows[0].ok === true);
    if (ok && pool === adminPool) _depsReady = true;
    return ok;
  } catch {
    return false;
  }
}

// One sweep. Returns { created, droppable } so a test can assert without reading logs. There is
// no `dropped` because this job cannot drop: the SQL function is granted to no runtime role.
// `pool` is injectable ONLY so the unit tests can assert the SQL this job sends without executing
// any DDL (metaWebhookSpoolSweeper.pruneTerminalRows is the in-repo precedent). Production always
// takes the default.
async function tick({ pool = adminPool, cfg = CFG } = {}) {
  if (running) return { created: 0, droppable: 0 };
  running = true;
  const out = { created: 0, droppable: 0 };
  try {
    if (!(await sweepDepsReady(pool))) return out;

    if (cfg.maintenanceEnabled) {
      const { rows } = await pool.query(ENSURE_SQL, [cfg.retentionDays, cfg.aheadMonths]);
      const made = (rows[0] && rows[0].made) || [];
      out.created = made.length;
      if (made.length) {
        logger.info({ created: made }, '[audit-retention] created audit-log partitions');
      }
    }

    const { rows: expired } = await pool.query(EXPIRED_SQL, [cfg.retentionDays]);
    out.droppable = expired.length;
    if (expired.length === 0) return out;

    const cutoffMs = Date.now() - cfg.retentionDays * 24 * 60 * 60 * 1000;
    assertDroppable(expired, cutoffMs);

    // REPORT ONLY. Owner decision, 7-Sep-2026: the two halves are split. This job creates
    // partitions ahead (harmless — its failure mode is keeping too much data) and tells the owner
    // what has fallen out of the window; only the owner drops, with `npm run audit:drop-expired`.
    //
    // That is enforced by PRIVILEGE, not by this code: tenant_audit_log_drop_expired() is
    // SECURITY INVOKER and granted to no runtime role, so anvatrix_platform_app could not drop a
    // partition even if a future edit here tried to. A flag can be flipped by one env var; a
    // missing GRANT cannot.
    logger.info(
      { droppable: expired.map((r) => r.part), retentionDays: cfg.retentionDays, run: "npm run audit:drop-expired" },
      '[audit-retention] partitions are past the retention window and are waiting for the owner to drop them'
    );
    return out;


  } catch (e) {
    logger.error({ err: e.message }, '[audit-retention] tick crash');
  } finally {
    running = false;
  }
  return out;
}

// Start the interval. Called ONLY from server.start() so test requires never spin a timer.
function start() {
  if (!CFG.maintenanceEnabled) {
    logger.info('[audit-retention] sweeper disabled (AUDIT_LOG_PARTITION_MAINTENANCE_ENABLED=false)');
    return;
  }
  if (timer) return;
  sweepDepsReady().then((ok) => {
    if (!ok) {
      logger.warn('[audit-retention] partition functions absent — sweeper is a no-op until db/migrate-tenant-audit-log-partitions.sql and db/rls.sql are applied');
    }
  });
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[audit-retention] tick error'));
    if (active) active.finally(() => { active = null; });
  }, CFG.sweepIntervalMs);
  timer.unref();
  // No drop flag is logged because this process cannot delete audit history at all — the grant is
  // absent, not merely the flag. Retention is the owner command, and it is named in the report.
  logger.info(
    {
      everyMs: CFG.sweepIntervalMs,
      retentionDays: CFG.retentionDays,
      aheadMonths: CFG.aheadMonths,
      maintenanceEnabled: CFG.maintenanceEnabled,
    },
    '[audit-retention] sweeper started'
  );
}

// Stop + await any in-flight tick so shutdown never races pool.end().
async function stop() {
  if (timer) {
    clearInterval(timer);
    timer = null;
  }
  const inFlight = active;
  if (inFlight) {
    try {
      await inFlight;
    } catch {
      /* already logged */
    }
  }
  running = false;
}

module.exports = {
  tick,
  start,
  stop,
  assertDroppable,
  DEFAULT_PARTITION,
  ENSURE_SQL,
  EXPIRED_SQL,
};
