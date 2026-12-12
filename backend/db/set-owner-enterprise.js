'use strict';
// ============================================================================
// OWNER UPGRADE — make the platform-owner tenant a permanent, free Enterprise.
//
// WHAT IT DOES (one atomic transaction on adminPool):
//   • tenant_subscriptions → plan_id = Enterprise, status = 'active' (NOT trial),
//     trial_ends_at = NULL, current_period_end = NULL, cancel_at_period_end = FALSE,
//     past_due_since = NULL, dunning_stage = 0, retry_count = 0.
//   • tenants → plan = 'enterprise', status = 'active', trial_ends_at = NULL.
//
// WHY: the owner account must NEVER expire and must NEVER hit a plan limit. There is
//   no Razorpay subscription on it (razorpay_subscription_id stays NULL), so the
//   dunning sweep — which only ever touches 'past_due'/'suspended' rows — can never
//   reach it. status='active' + no trial/period dates makes that bullet-proof.
//
// SAFE TO RE-RUN: it sets fixed values, so running twice changes nothing the 2nd time.
// SCOPED: targets ONLY the tenant whose slug === OWNER_SLUG below. No customer touched.
//
// RUN (from backend/):  node db/set-owner-enterprise.js
// ============================================================================
const { adminPool } = require('../src/db');

const OWNER_SLUG = 'anvatrix';   // the platform-owner tenant (your company)
const TARGET_PLAN = 'enterprise'; // unlimited leads + users + ERP + all features

async function main() {
  const client = await adminPool.connect();
  try {
    // 1) Resolve the Enterprise plan id (fail loud if the catalog is missing it).
    const plan = await client.query(
      `SELECT id, name, limits, features FROM anvatrix.subscription_plans WHERE code = $1`,
      [TARGET_PLAN]
    );
    if (!plan.rows.length) throw new Error(`Plan '${TARGET_PLAN}' not found in subscription_plans`);
    const planId = plan.rows[0].id;

    // 2) Resolve the owner tenant (must be exactly one; never touch a customer).
    const ten = await client.query(
      `SELECT id, name, billing_email, plan, status FROM anvatrix.tenants WHERE slug = $1 AND deleted_at IS NULL`,
      [OWNER_SLUG]
    );
    if (ten.rows.length !== 1) {
      throw new Error(`Expected exactly 1 tenant with slug='${OWNER_SLUG}', found ${ten.rows.length}. Aborting.`);
    }
    const tenant = ten.rows[0];

    // ── BEFORE snapshot ──
    console.log('\n──────── BEFORE ────────');
    console.log(`Company   : ${tenant.name}  (${tenant.billing_email})`);
    console.log(`tenants   : plan='${tenant.plan}', status='${tenant.status}'`);
    const subBefore = await client.query(
      `SELECT status, plan_id, trial_ends_at, current_period_end, past_due_since, dunning_stage
         FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1`,
      [tenant.id]
    );
    console.log('sub       :', subBefore.rows[0] || '(no subscription row)');

    // 3) The atomic update.
    await client.query('BEGIN');

    const subUpd = await client.query(
      `UPDATE anvatrix.tenant_subscriptions
          SET plan_id = $1,
              status = 'active',
              trial_ends_at = NULL,
              current_period_end = NULL,
              cancel_at_period_end = FALSE,
              past_due_since = NULL,
              dunning_stage = 0,
              retry_count = 0,
              updated_at = now()
        WHERE tenant_id = $2`,
      [planId, tenant.id]
    );

    if (subUpd.rowCount === 0) {
      // No subscription row existed — create a minimal permanent-active one.
      await client.query(
        `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status, billing_cycle, seats)
              VALUES ($1, $2, 'active', 'yearly', 1)`,
        [tenant.id, planId]
      );
      console.log('sub       : no row existed → INSERTED a fresh active Enterprise subscription.');
    } else if (subUpd.rowCount > 1) {
      throw new Error(`Owner had ${subUpd.rowCount} subscription rows (expected 1). Rolled back — tell me, do not guess.`);
    }

    await client.query(
      `UPDATE anvatrix.tenants
          SET plan = $1, status = 'active', trial_ends_at = NULL
        WHERE id = $2`,
      [TARGET_PLAN, tenant.id]
    );

    await client.query('COMMIT');

    // ── AFTER snapshot (re-resolve exactly the way planLimits.js would) ──
    const after = await client.query(
      `SELECT t.plan AS tenant_plan, t.status AS tenant_status, t.trial_ends_at AS tenant_trial,
              s.status AS sub_status, s.trial_ends_at AS sub_trial, s.current_period_end,
              p.code AS plan_code, p.name AS plan_name,
              p.limits->>'max_leads' AS max_leads, p.limits->>'max_users' AS max_users,
              p.features->>'erp' AS erp
         FROM anvatrix.tenants t
         JOIN anvatrix.tenant_subscriptions s ON s.tenant_id = t.id
         JOIN anvatrix.subscription_plans p   ON p.id = s.plan_id
        WHERE t.id = $1`,
      [tenant.id]
    );
    const a = after.rows[0];
    console.log('\n──────── AFTER (done ✅) ────────');
    console.log(`Plan         : ${a.plan_name} (${a.plan_code})`);
    console.log(`Max leads    : ${a.max_leads === null ? 'UNLIMITED ♾️' : a.max_leads}`);
    console.log(`Max users    : ${a.max_users === null ? 'UNLIMITED ♾️' : a.max_users}`);
    console.log(`ERP feature  : ${a.erp === 'true' ? 'ON ✅' : a.erp}`);
    console.log(`tenant status: ${a.tenant_status}   (trial date: ${a.tenant_trial || 'none — never expires'})`);
    console.log(`sub status   : ${a.sub_status}   (trial: ${a.sub_trial || 'none'}, period-end: ${a.current_period_end || 'none — never expires'})`);
    console.log('\n🎉 Owner account is now permanent, free Enterprise — unlimited & non-expiring.\n');
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    console.error('\n❌ FAILED (nothing changed):', e.message, '\n');
    process.exitCode = 1;
  } finally {
    client.release();
    await adminPool.end();
  }
}

main();
