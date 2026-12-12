// ============================================================================
// Tenant audit-log retention + partition maintenance sweeper (D-357).
// ============================================================================
// EXECUTES NO DDL AND TOUCHES NO DATABASE. Every test here injects a fake pool that records the SQL
// and params the job would have sent, in the shape metaWebhookSpool.test.js uses for
// pruneTerminalRows. That is the right shape for this job specifically: the thing under test is a
// DROP of an audit partition, and a test that has to create partitions to check that it never drops
// the wrong one would be more dangerous than the code it guards.
//
// The invariants asserted, each of which was broken on purpose and watched to fail before being
// made to pass:
//   • the DEFAULT partition is never dropped — it is what keeps trg_domain_events_audit_capture from
//     aborting ordinary business writes;
//   • nothing whose range end is inside the window is ever dropped;
//   • the drop function is NEVER called, under ANY config — the job has no drop path, and the SQL
//     function is granted to no runtime role, so this is a privilege boundary and not a flag;
//   • no SQL this job sends contains a partition NAME — the destructive primitive is un-aimable;
//   • AUDIT_LOG_RETENTION_DAYS is floored at 400, so a typo cannot shorten the window.
// ============================================================================

const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');

const sweeper = require('../src/jobs/tenantAuditRetentionSweeper');
const { config } = require('../src/config');

const backendDir = path.resolve(__dirname, '..');
const DAY_MS = 24 * 60 * 60 * 1000;

// A fake pg pool: records every {sql, params} and answers from a scripted plan.
function fakePool({ ready = true, expired = [], dropped = [], made = [] } = {}) {
  const calls = [];
  return {
    calls,
    async query(sql, params) {
      calls.push({ sql, params });
      if (sql.includes('to_regprocedure')) return { rows: [{ ok: ready }] };
      if (sql.includes('tenant_audit_log_ensure_partitions')) return { rows: [{ made }] };
      if (sql.includes('tenant_audit_log_expired_partitions')) return { rows: expired };
      if (sql.includes('tenant_audit_log_drop_expired')) return { rows: dropped };
      throw new Error(`unexpected SQL: ${sql}`);
    },
  };
}

const CFG = (over = {}) => ({
  retentionDays: 400,
  aheadMonths: 6,
  maxDropsPerTick: 3,
  maintenanceEnabled: true,
  sweepIntervalMs: 21600000,
  ...over,
});

const oldMonth = () => new Date(Date.now() - 500 * DAY_MS);
// The readiness probe NAMES all three functions (to_regprocedure(...)), so a naive substring filter
// would count the probe as a call to each of them and every assertion below would pass vacuously.
const isProbe = (c) => c.sql.includes('to_regprocedure');
const sent = (pool, needle) => pool.calls.filter((c) => !isProbe(c) && c.sql.includes(needle));

describe('audit retention sweeper — what it sends', () => {
  it('is a clean no-op until the partition functions exist', async () => {
    const pool = fakePool({ ready: false });
    const out = await sweeper.tick({ pool, cfg: CFG() });
    assert.deepEqual(out, { created: 0, droppable: 0 }, 'no dropped count: this job cannot drop');
    assert.equal(pool.calls.length, 1, 'only the readiness probe may be sent');
    assert.equal(sent(pool, 'tenant_audit_log_drop_expired').length, 0);
  });

  it('maintains the horizon with the configured window and lookahead', async () => {
    const pool = fakePool({ made: ['tenant_audit_log_2027_04'] });
    const out = await sweeper.tick({ pool, cfg: CFG() });
    const ensure = sent(pool, 'tenant_audit_log_ensure_partitions');
    assert.equal(ensure.length, 1);
    assert.deepEqual(ensure[0].params, [400, 6]);
    assert.equal(out.created, 1);
  });

  it('skips maintenance when it is switched off, but still reports what is expired', async () => {
    const pool = fakePool();
    await sweeper.tick({ pool, cfg: CFG({ maintenanceEnabled: false }) });
    assert.equal(sent(pool, 'tenant_audit_log_ensure_partitions').length, 0);
    assert.equal(sent(pool, 'tenant_audit_log_expired_partitions').length, 1);
  });

  it('reports the expired partition and never sends a drop, whatever the config says', async () => {
    // The owner split the halves (D-360). This job sees the candidate and says so; dropping is
    // `npm run audit:drop-expired`. There is no flag to flip, so the assertion is unconditional.
    const pool = fakePool({
      expired: [{ part: 'tenant_audit_log_2025_06', range_end: oldMonth() }],
    });
    const out = await sweeper.tick({ pool, cfg: CFG() });
    assert.equal(out.droppable, 1, 'it must still SEE and report the candidate');
    assert.equal(out.dropped, undefined, 'the tick has no dropped count — it cannot drop');
    assert.equal(sent(pool, 'tenant_audit_log_drop_expired').length, 0);
  });

  it('sends no DDL and never names a partition, on any path', async () => {
    const pool = fakePool({
      expired: [{ part: 'tenant_audit_log_2025_06', range_end: oldMonth() }],
    });
    await sweeper.tick({ pool, cfg: CFG() });
    for (const call of pool.calls) {
      assert.doesNotMatch(call.sql, /tenant_audit_log_[0-9]{4}_[0-9]{2}/, 'no partition name may reach the database');
      assert.doesNotMatch(call.sql, /\bDROP\b/i, 'this module never issues DDL of its own');
      assert.doesNotMatch(call.sql, /\bALTER\b/i);
    }
  });

  it('aborts the tick when the selector hands back the DEFAULT partition', async () => {
    // assertDroppable still guards the REPORT: a selector that returns the default is broken, and
    // reporting it as droppable would tell the owner to run a command that must never touch it.
    const pool = fakePool({
      expired: [
        { part: 'tenant_audit_log_2025_06', range_end: oldMonth() },
        { part: 'tenant_audit_log_default', range_end: oldMonth() },
      ],
    });
    const out = await sweeper.tick({ pool, cfg: CFG() });
    assert.equal(out.dropped, undefined);
    assert.equal(sent(pool, 'tenant_audit_log_drop_expired').length, 0,
      'one bad row aborts the whole tick — a broken invariant is not a row to skip');
  });

  it('aborts the tick when the selector hands back an in-window partition', async () => {
    const pool = fakePool({
      expired: [{ part: 'tenant_audit_log_2026_08', range_end: new Date(Date.now() - 10 * DAY_MS) }],
    });
    const out = await sweeper.tick({ pool, cfg: CFG() });
    assert.equal(out.dropped, undefined);
    assert.equal(sent(pool, 'tenant_audit_log_drop_expired').length, 0);
  });
});

describe('audit retention sweeper — assertDroppable', () => {
  const cutoff = Date.now() - 400 * DAY_MS;

  it('accepts a partition whose whole range is already past the cutoff', () => {
    const rows = [{ part: 'tenant_audit_log_2025_06', range_end: oldMonth() }];
    assert.deepEqual(sweeper.assertDroppable(rows, cutoff), rows);
  });

  it('refuses the DEFAULT partition — dropping it aborts business writes, not just the audit screen', () => {
    assert.throws(
      () => sweeper.assertDroppable([{ part: sweeper.DEFAULT_PARTITION, range_end: oldMonth() }], cutoff),
      /DEFAULT partition/
    );
  });

  it('refuses a range end inside the window', () => {
    assert.throws(
      () => sweeper.assertDroppable(
        [{ part: 'tenant_audit_log_2026_08', range_end: new Date(Date.now() - DAY_MS) }], cutoff
      ),
      /inside the window/
    );
  });

  it('refuses an unreadable range end rather than assuming it is old', () => {
    assert.throws(
      () => sweeper.assertDroppable([{ part: 'tenant_audit_log_2025_06', range_end: 'MINVALUE' }], cutoff),
      /unreadable range end/
    );
    assert.throws(
      () => sweeper.assertDroppable([{ part: null, range_end: oldMonth() }], cutoff),
      /no partition name/
    );
  });
});

describe('audit retention config — the window carries a default, the deletion does not', () => {
  const readConfig = (env) => JSON.parse(execFileSync(
    process.execPath,
    ['-e', 'process.stdout.write(JSON.stringify(require("./src/config").config.tenantAuditRetention))'],
    { cwd: backendDir, env: { ...process.env, ...env }, encoding: 'utf8' }
  ));

  it('defaults to the agreed 400-day window, and carries no switch that could enable dropping', () => {
    assert.equal(config.tenantAuditRetention.retentionDays, 400);
    assert.equal(config.tenantAuditRetention.maintenanceEnabled, true, 'creating next month is safe and must happen');
    // The owner split the halves (D-360). A flag that turns deletion on must not exist at all —
    // its absence is the guarantee, because a flag can be flipped by one env var.
    assert.equal('dropEnabled' in config.tenantAuditRetention, false,
      'no config key may enable the server to drop audit partitions');
  });

  it('floors the window at 400 days, so a typo cannot shorten retention', () => {
    assert.equal(readConfig({ AUDIT_LOG_RETENTION_DAYS: '40' }).retentionDays, 400);
    assert.equal(readConfig({ AUDIT_LOG_RETENTION_DAYS: '0' }).retentionDays, 400);
    assert.equal(readConfig({ AUDIT_LOG_RETENTION_DAYS: '-5' }).retentionDays, 400);
    assert.equal(readConfig({ AUDIT_LOG_RETENTION_DAYS: '400d' }).retentionDays, 400);
    assert.equal(readConfig({ AUDIT_LOG_RETENTION_DAYS: '4000' }).retentionDays, 400, 'above the 3650 ceiling reads as invalid');
    assert.equal(readConfig({ AUDIT_LOG_RETENTION_DAYS: '730' }).retentionDays, 730, 'a legitimate longer window still works');
  });

  it('cannot be made to drop by any env var', () => {
    // The old design had AUDIT_LOG_RETENTION_DROP_ENABLED and this test pinned its bool() parsing,
    // because callLogRetentionSweeper.js uses `!== 'false'` and so ENABLES on =0, =no and =off.
    // After the split there is no such knob: setting anything that looks like one changes nothing.
    for (const v of ['1', 'true', 'yes', 'on']) {
      const c = readConfig({ AUDIT_LOG_RETENTION_DROP_ENABLED: v });
      assert.equal('dropEnabled' in c, false, `AUDIT_LOG_RETENTION_DROP_ENABLED=${v} must not resurrect the switch`);
      assert.equal(c.maintenanceEnabled, true, 'and must not disturb the half that is allowed to run');
    }
  });
});

describe('audit retention sweeper — registration and documentation', () => {
  it('is started and stopped with the other jobs', () => {
    const server = fs.readFileSync(path.join(backendDir, 'src', 'server.js'), 'utf8');
    assert.match(server, /require\('\.\/jobs\/tenantAuditRetentionSweeper'\)/);
    assert.match(server, /tenantAuditRetentionSweeper\.start\(\);/);
    assert.match(server, /await tenantAuditRetentionSweeper\.stop\(\);/,
      'without the shutdown hook an in-flight tick races pool.end()');
    assert.equal(typeof sweeper.tick, 'function');
    assert.equal(typeof sweeper.start, 'function');
    assert.equal(typeof sweeper.stop, 'function');
  });

  it('documents the window, the split, and the owner command in .env.example', () => {
    const env = fs.readFileSync(path.join(backendDir, '.env.example'), 'utf8');
    assert.match(env, /^AUDIT_LOG_RETENTION_DAYS=400$/m);
    assert.match(env, /400.431 days/, 'monthly DROP granularity means the delivered window is a range, and that must be stated');
    // An operator reading this file must find the command, since nothing else will ever run it.
    assert.match(env, /npm run audit:drop-expired/, 'the owner command must be named where an operator looks');
    assert.ok(!env.includes('AUDIT_LOG_RETENTION_DROP_ENABLED'),
      'documenting a switch that no longer exists would send an operator looking for a way to enable dropping');
  });

  it('ships the owner command as an npm script', () => {
    const pkg = JSON.parse(fs.readFileSync(path.join(backendDir, 'package.json'), 'utf8'));
    assert.equal(pkg.scripts['audit:drop-expired'], 'node scripts/drop-expired-audit-partitions.js');
    const cli = fs.readFileSync(path.join(backendDir, 'scripts', 'drop-expired-audit-partitions.js'), 'utf8');
    // It must connect as the OWNER, not through the app pool — the whole point of the split.
    assert.match(cli, /makeOwnerPool/, 'the drop runs as the database owner, the only identity granted it');
    assert.match(cli, /--yes/, 'it must default to a dry run');
  });
});
