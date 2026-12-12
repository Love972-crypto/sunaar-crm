// Leave-type templates (Sprint 13, Day 61).
//
// Production tenants receive only an INACTIVE COMP_OFF identity because payroll resolves that
// exact key when a company opts into comp-off. UL and every other leave type remain company-authored,
// so production provisioning neither fills the active catalogue nor reserves ordinary policy codes.
// Bootstrap/dev may still seed the full active list so visual fixtures remain useful.
//
//   EL  Earned Leave    18/yr, accrues MONTHLY (1.5/mo), carries forward, encashable on exit
//   CL  Casual Leave    12/yr, credited at FY start (annual)
//   SL  Sick Leave      12/yr, annual; a doctor's note is expected above 2 days
//   ML  Maternity Leave 182 days (Maternity Benefit Act = 26 weeks), female, granted on join
//   PtL Paternity Leave 15 days, male, granted on join
//   COMP_OFF Comp-off    0 quota, accrues ON-EARN (1 credit per off-day-worked, credited by the
//                        payroll `pay` transition — Day 9 / A7), is_paid, is_compoff, NOT encashable
//                        by default (R-DECISIONS: non-encashable unless flagged), 60-day expiry window.
// min_service_months kept 0 for V1 (the ML 80-days-worked statutory waiting period is a later refinement).
const DEFAULT_LEAVE_TYPES = [
  { key: 'EL', name: 'Earned Leave', default_annual_quota: 18, accrual_pattern: 'monthly', is_paid: true, carry_forward_max: 30, encashable_on_exit: true, requires_doc_above_days: null, gender_restriction: null, min_service_months: 0 },
  { key: 'CL', name: 'Casual Leave', default_annual_quota: 12, accrual_pattern: 'annual', is_paid: true, carry_forward_max: null, encashable_on_exit: false, requires_doc_above_days: null, gender_restriction: null, min_service_months: 0 },
  { key: 'SL', name: 'Sick Leave', default_annual_quota: 12, accrual_pattern: 'annual', is_paid: true, carry_forward_max: null, encashable_on_exit: false, requires_doc_above_days: 2, gender_restriction: null, min_service_months: 0 },
  { key: 'ML', name: 'Maternity Leave', default_annual_quota: 182, accrual_pattern: 'on_join', is_paid: true, carry_forward_max: null, encashable_on_exit: false, requires_doc_above_days: null, gender_restriction: 'female', min_service_months: 0 },
  { key: 'PtL', name: 'Paternity Leave', default_annual_quota: 15, accrual_pattern: 'on_join', is_paid: true, carry_forward_max: null, encashable_on_exit: false, requires_doc_above_days: null, gender_restriction: 'male', min_service_months: 0 },
  // Day 9 (A7) — comp-off bank. Quota 0 (credits accrue on-earn from off-day-worked); is_compoff/is_encashable
  // come from the Day-8 migrate-leave-types-encashable.sql migration (only set when those columns exist).
  { key: 'COMP_OFF', name: 'Comp Off', default_annual_quota: 0, accrual_pattern: 'on_earn', is_paid: true, carry_forward_max: null, encashable_on_exit: false, requires_doc_above_days: null, gender_restriction: null, min_service_months: 0, is_compoff: true, is_encashable: false },
  // Optional bootstrap fixture: Unpaid Leave (LWP). Production companies may create, rename,
  // archive, or delete their own UL policy just like any other company-authored leave type.
  // is_paid=false makes approved days flow into payroll's unpaid-day deduction; quota 0 is inert.
  { key: 'UL', name: 'Unpaid Leave (LWP)', default_annual_quota: 0, accrual_pattern: 'annual', is_paid: false, carry_forward_max: null, encashable_on_exit: false, requires_doc_above_days: null, gender_restriction: null, min_service_months: 0 },
];

const SYSTEM_LEAVE_KEYS = Object.freeze(['COMP_OFF']);

// Seed starter leave types for a tenant on the given client (inside the caller's txn).
// Idempotent (ON CONFLICT (tenant_id,key) DO NOTHING). A `to_regclass` guard makes this a safe
// no-op until migrate-leave-tables.sql has run — so provisioning never breaks pre-migration.
async function seedLeaveTypes(client, tenantId, { isActive = true, keys = null } = {}) {
  const exists = (await client.query("SELECT to_regclass('anvatrix.leave_types') AS t")).rows[0].t != null;
  if (!exists) return 0; // table not migrated yet — leave types seed once the migration runs
  // Day 9 — is_compoff / is_encashable are added by the Day-8 migrate-leave-types-encashable.sql. Detect
  // them so COMP_OFF seeds its flags ONLY once that migration has run (graceful pre-migration: COMP_OFF
  // still seeds as a plain paid type, and a later re-seed is a no-op via ON CONFLICT — the flags are then
  // set by that migration's own backfill / a subsequent seed). Keeps provisioning order-independent.
  const flagCols = (await client.query(
    `SELECT column_name FROM information_schema.columns
      WHERE table_schema = 'anvatrix' AND table_name = 'leave_types'
        AND column_name IN (
          'is_active', 'is_compoff', 'is_encashable',
          'default_entitlement_amount', 'is_flexible_off'
        )`
  )).rows.map((r) => r.column_name);
  const hasCompoff = flagCols.includes('is_compoff');
  const hasEncashable = flagCols.includes('is_encashable');
  const hasEntitlement = flagCols.includes('default_entitlement_amount');
  const hasFlexibleOff = flagCols.includes('is_flexible_off');
  const hasActive = flagCols.includes('is_active');

  // A partial deployment without is_active would apply the table's legacy TRUE default. When the
  // caller asked for inactive templates, skipping is safer than silently filling the live policy.
  if (!isActive && !hasActive) return 0;

  const selected = keys == null
    ? DEFAULT_LEAVE_TYPES
    : DEFAULT_LEAVE_TYPES.filter((type) => keys.includes(type.key));
  if (keys != null && new Set(selected.map((type) => type.key)).size !== new Set(keys).size) {
    throw new Error('unknown_leave_type_seed_key');
  }

  let n = 0;
  for (const lt of selected) {
    const cols = ['tenant_id', 'key', 'name', 'is_paid', 'default_annual_quota', 'accrual_pattern',
      'carry_forward_max', 'encashable_on_exit', 'requires_doc_above_days', 'gender_restriction', 'min_service_months'];
    const vals = [tenantId, lt.key, lt.name, lt.is_paid, lt.default_annual_quota, lt.accrual_pattern,
      lt.carry_forward_max, lt.encashable_on_exit, lt.requires_doc_above_days, lt.gender_restriction, lt.min_service_months];
    if (hasActive) { cols.push('is_active'); vals.push(isActive); }
    if (hasCompoff) { cols.push('is_compoff'); vals.push(lt.is_compoff === true); }
    if (hasEncashable) { cols.push('is_encashable'); vals.push(lt.is_encashable === true); }
    if (hasEntitlement) {
      const amount = lt.accrual_pattern === 'monthly'
        ? Number(lt.default_annual_quota) / 12
        : ['per_present_days', 'on_earn'].includes(lt.accrual_pattern)
          ? 1
          : Number(lt.default_annual_quota);
      cols.push('default_entitlement_amount'); vals.push(amount);
    }
    if (hasFlexibleOff) { cols.push('is_flexible_off'); vals.push(false); }
    const placeholders = vals.map((_, i) => `$${i + 1}`).join(',');
    // eslint-disable-next-line no-await-in-loop
    const r = await client.query(
      `INSERT INTO anvatrix.leave_types (${cols.join(', ')})
       VALUES (${placeholders})
       ON CONFLICT (tenant_id, key) DO NOTHING`,
      vals
    );
    n += r.rowCount;
  }
  return n;
}

module.exports = { DEFAULT_LEAVE_TYPES, SYSTEM_LEAVE_KEYS, seedLeaveTypes };
