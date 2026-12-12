// ============================================================================
// Day 37-38 + 41 — industry template config (zod) + applyTemplate seeding for all 4 V1
// templates (Real Estate, Edu-tech, Loan DSA, Jewellery). Safe vs live Neon: throwaway
// `zztpl-` tenants, cleaned up after.
// ============================================================================
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool, pool } = require('../src/db');
const {
  applyTemplate,
  configSchema,
  REAL_ESTATE_CONFIG,
  TEMPLATE_CATALOG,
} = require('../src/services/templates');

const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
// Distinct prefix (NOT zz13test-) — other test files sweep `zz13test-%` tenants but do
// NOT delete pipelines/customers, so they'd FK-fail on our seeded rows if we shared it.
const PREFIX = 'zztpl-';
const tids = {}; // re | edu | loan | jew | nos

async function counts(t) {
  const q = async (tbl) =>
    (await adminPool.query(`SELECT count(*)::int n FROM anvatrix.${tbl} WHERE tenant_id = $1`, [t]))
      .rows[0].n;
  return { p: await q('pipelines'), s: await q('pipeline_stages'), c: await q('customers') };
}

// applyTemplate runs NO txn of its own (advisory lock needs one) — the CALLER owns it.
async function applyOnce(opts) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const r = await applyTemplate(client, opts);
    await client.query('COMMIT');
    return r;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

// 1 pipeline + N stages (exactly ONE won + ONE lost, asserted BY NAME not position) +
// 5 sample leads (all _sample-marked, phone NULL, unassigned, spread over >=3 buckets).
async function assertSeeded(t, exp) {
  assert.deepEqual(await counts(t), { p: 1, s: exp.stages, c: 5 });
  const { rows: st } = await adminPool.query(
    `SELECT name, stage_type FROM anvatrix.pipeline_stages WHERE tenant_id = $1 ORDER BY position`,
    [t]
  );
  assert.equal(st.length, exp.stages);
  assert.equal(st.filter((r) => r.stage_type === 'won').length, 1, 'exactly one won stage');
  assert.equal(st.filter((r) => r.stage_type === 'lost').length, 1, 'exactly one lost stage');
  assert.equal(st.find((r) => r.stage_type === 'won').name, exp.wonName);
  assert.equal(st.find((r) => r.stage_type === 'lost').name, exp.lostName);
  const { rows: leads } = await adminPool.query(
    `SELECT lifecycle_stage, phone_e164, assigned_agent_id, stage_id, custom_fields->>'_sample' AS sample
       FROM anvatrix.customers WHERE tenant_id = $1`,
    [t]
  );
  assert.equal(leads.length, 5);
  for (const l of leads) {
    assert.equal(l.sample, 'true');
    assert.equal(l.phone_e164, null);
    assert.equal(l.assigned_agent_id, null);
    // Day-41 guard: a mis-keyed sample stage_key seeds a SILENT stage_id=NULL orphan — fail loudly.
    assert.notEqual(l.stage_id, null, 'sample stage_id resolved (stage_key matched a real stage)');
  }
  assert.ok(new Set(leads.map((l) => l.lifecycle_stage)).size >= 3, 'spread across >=3 buckets');
}

async function sweep() {
  const like = [`${PREFIX}%`];
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  await adminPool.query(`DELETE FROM anvatrix.customer_stage_transitions WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customer_sources       WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.customers              WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.pipeline_stages        WHERE ${inZz}`, like);
  await adminPool.query(`DELETE FROM anvatrix.pipelines              WHERE ${inZz}`, like);
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

async function mkTenant(suffix) {
  const slug = `${PREFIX}${suffix}-${RUN}`;
  return (
    await adminPool.query(
      `INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1, 'TPL test', $2) RETURNING id`,
      [slug, `${slug}@zztpltest.invalid`]
    )
  ).rows[0].id;
}

before(async () => {
  await sweep();
  for (const t of TEMPLATE_CATALOG) {
    await adminPool.query(
      `INSERT INTO anvatrix.industry_templates (key, name, version, config, is_active)
            VALUES ($1, $2, $3, $4, TRUE)
       ON CONFLICT (key) DO UPDATE SET name = EXCLUDED.name, version = EXCLUDED.version,
                                       config = EXCLUDED.config, is_active = TRUE`,
      [t.key, t.name, t.version, JSON.stringify(t.config)]
    );
  }
  tids.re = await mkTenant('re');
  tids.edu = await mkTenant('e');
  tids.loan = await mkTenant('l');
  tids.jew = await mkTenant('j');
  tids.nos = await mkTenant('n');
});

after(async () => {
  try {
    await sweep();
  } finally {
    await Promise.allSettled([pool.end(), adminPool.end()]);
  }
});

describe('industry template config (zod)', () => {
  it('accepts the real Real Estate config', () => {
    assert.doesNotThrow(() => configSchema.parse(REAL_ESTATE_CONFIG));
  });
  it('rejects a config missing a required top-level key', () => {
    const bad = { ...REAL_ESTATE_CONFIG };
    delete bad.pipelines;
    assert.throws(() => configSchema.parse(bad));
  });
  it('all 4 catalog configs validate', () => {
    for (const t of TEMPLATE_CATALOG) assert.doesNotThrow(() => configSchema.parse(t.config));
  });
});

describe('applyTemplate — Real Estate', () => {
  it('seeds 1 pipeline + 9 stages + 5 leads (Registration won, Lost lost)', async () => {
    assert.equal((await applyOnce({ tenantId: tids.re, templateKey: 'real_estate' })).alreadyApplied, false);
    await assertSeeded(tids.re, { stages: 9, wonName: 'Registration', lostName: 'Lost' });
  });
  it('re-apply is a no-op', async () => {
    const before = await counts(tids.re);
    assert.equal((await applyOnce({ tenantId: tids.re, templateKey: 'real_estate' })).alreadyApplied, true);
    assert.deepEqual(await counts(tids.re), before);
  });
});

describe('applyTemplate — Edu-tech', () => {
  it('seeds 1 pipeline + 8 stages + 5 leads (Enrolled won, Dropped lost)', async () => {
    assert.equal((await applyOnce({ tenantId: tids.edu, templateKey: 'edutech' })).alreadyApplied, false);
    await assertSeeded(tids.edu, { stages: 8, wonName: 'Enrolled', lostName: 'Dropped' });
  });
  it('sample leads carry NO child PII (no student_name / grade)', async () => {
    const { rows } = await adminPool.query(
      `SELECT custom_fields FROM anvatrix.customers WHERE tenant_id = $1`,
      [tids.edu]
    );
    for (const r of rows) {
      assert.equal(r.custom_fields.student_name, undefined);
      assert.equal(r.custom_fields.grade, undefined);
    }
  });
  it('re-apply is a no-op', async () => {
    assert.equal((await applyOnce({ tenantId: tids.edu, templateKey: 'edutech' })).alreadyApplied, true);
  });
});

describe('applyTemplate — Loan DSA', () => {
  it('seeds 1 pipeline + 8 stages + 5 leads (Disbursement won, Rejected lost)', async () => {
    assert.equal((await applyOnce({ tenantId: tids.loan, templateKey: 'loan_dsa' })).alreadyApplied, false);
    await assertSeeded(tids.loan, { stages: 8, wonName: 'Disbursement', lostName: 'Rejected' });
  });
  it('re-apply is a no-op', async () => {
    assert.equal((await applyOnce({ tenantId: tids.loan, templateKey: 'loan_dsa' })).alreadyApplied, true);
  });
});

describe('applyTemplate — Jewellery', () => {
  it('seeds 1 pipeline + 7 stages + 5 leads (Purchased won, Lost lost)', async () => {
    assert.equal((await applyOnce({ tenantId: tids.jew, templateKey: 'jewellery' })).alreadyApplied, false);
    await assertSeeded(tids.jew, { stages: 7, wonName: 'Purchased', lostName: 'Lost' });
  });
  it('re-apply is a no-op', async () => {
    assert.equal((await applyOnce({ tenantId: tids.jew, templateKey: 'jewellery' })).alreadyApplied, true);
  });
});

describe('applyTemplate — includeSampleData:false', () => {
  it('seeds the pipeline + stages but ZERO sample leads', async () => {
    const r = await applyOnce({ tenantId: tids.nos, templateKey: 'loan_dsa', includeSampleData: false });
    assert.equal(r.alreadyApplied, false);
    assert.equal(r.sampleLeads, 0);
    assert.deepEqual(await counts(tids.nos), { p: 1, s: 8, c: 0 });
  });
});
