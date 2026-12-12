// Default wage components seeded into every new tenant (Sprint 31, Day 151).
//
// A standard Indian CTC earnings breakup. The STATUTORY WAGE-BASE flags follow the law:
//   • PF wage (EPF/EPS)          = Basic + DA (+ retaining allowance)  → is_pf_wage on BASIC, DA
//   • Bonus wage (Bonus Act '65) = Basic + DA only                     → is_bonus_wage on BASIC, DA
//   • Gratuity wage              = last-drawn Basic + DA               → is_gratuity_wage on BASIC, DA
//   • ESI wage                   = (nearly) all cash allowances paid at ≤2-month intervals; LTA
//     (paid annually) is OUTSIDE ESI wages                            → is_esi_wage on all but LTA
//   • LTA                        = §10(5) travel exemption marker      → is_lta_eligible on LTA
//
// These are SHIPPED defaults (is_preset=TRUE); the Day-153 builder lets an admin add/edit/disable
// components per tenant. calc_type drives the builder's auto-calc:
//   BASIC   = 40% of CTC (≥50% of "wages" is validated at structure-save time, EPFO/Code on Wages)
//   HRA     = 40% of Basic (metro tenants raise to 50% in the builder)
//   SPECIAL = the balancing residual that makes earnings reconcile to gross
//
// Special Allowance is is_pf_wage=FALSE by convention; the 2019 SC (Vivekananda Vidyamandir)
// ruling can pull universally-paid allowances INTO the PF base — left admin-configurable per tenant.
const DEFAULT_WAGE_COMPONENTS = [
  { key: 'BASIC',   name: 'Basic Pay',              component_type: 'earning', calc_type: 'percent_of_ctc',   default_percent: 40, is_pf_wage: true,  is_esi_wage: true,  is_bonus_wage: true,  is_gratuity_wage: true,  is_lta_eligible: false, is_taxable: true,  sort_order: 10 },
  { key: 'DA',      name: 'Dearness Allowance',     component_type: 'earning', calc_type: 'percent_of_basic', default_percent: 0,  is_pf_wage: true,  is_esi_wage: true,  is_bonus_wage: true,  is_gratuity_wage: true,  is_lta_eligible: false, is_taxable: true,  sort_order: 20 },
  { key: 'HRA',     name: 'House Rent Allowance',   component_type: 'earning', calc_type: 'percent_of_basic', default_percent: 40, is_pf_wage: false, is_esi_wage: true,  is_bonus_wage: false, is_gratuity_wage: false, is_lta_eligible: false, is_taxable: true,  sort_order: 30 },
  { key: 'CONV',    name: 'Conveyance Allowance',   component_type: 'earning', calc_type: 'fixed',            default_percent: null, is_pf_wage: false, is_esi_wage: true, is_bonus_wage: false, is_gratuity_wage: false, is_lta_eligible: false, is_taxable: true,  sort_order: 40 },
  { key: 'MED',     name: 'Medical Allowance',      component_type: 'earning', calc_type: 'fixed',            default_percent: null, is_pf_wage: false, is_esi_wage: true, is_bonus_wage: false, is_gratuity_wage: false, is_lta_eligible: false, is_taxable: true,  sort_order: 50 },
  { key: 'LTA',     name: 'Leave Travel Allowance', component_type: 'earning', calc_type: 'fixed',            default_percent: null, is_pf_wage: false, is_esi_wage: false, is_bonus_wage: false, is_gratuity_wage: false, is_lta_eligible: true,  is_taxable: true,  sort_order: 60 },
  { key: 'SPECIAL', name: 'Special Allowance',      component_type: 'earning', calc_type: 'balancing',        default_percent: null, is_pf_wage: false, is_esi_wage: true, is_bonus_wage: false, is_gratuity_wage: false, is_lta_eligible: false, is_taxable: true,  sort_order: 100 },
];

// Seed the default wage components for a tenant on the given client (inside the caller's txn).
// Idempotent (ON CONFLICT (tenant_id,key) DO NOTHING). A `to_regclass` guard makes this a safe
// no-op until migrate-wage-components.sql has run — so provisioning never breaks pre-migration.
async function seedWageComponents(client, tenantId) {
  const exists = (await client.query("SELECT to_regclass('anvatrix.wage_components') AS t")).rows[0].t != null;
  if (!exists) return 0; // table not migrated yet — components seed once the migration runs

  // Keep all presets in one parent-guarded statement. The backfill snapshots tenant ids, so a
  // concurrent test cleanup/platform deletion can remove a tenant before its turn arrives. The
  // KEY SHARE lock makes a vanished parent a clean zero-row no-op and serializes a racing delete.
  const r = await client.query(
    `WITH target_tenant AS (
       SELECT id
         FROM anvatrix.tenants
        WHERE id = $1
        FOR KEY SHARE
     ), preset_defaults AS (
       SELECT *
         FROM jsonb_to_recordset($2::jsonb) AS d(
           key TEXT,
           name TEXT,
           component_type TEXT,
           calc_type TEXT,
           default_percent NUMERIC,
           is_pf_wage BOOLEAN,
           is_esi_wage BOOLEAN,
           is_bonus_wage BOOLEAN,
           is_gratuity_wage BOOLEAN,
           is_lta_eligible BOOLEAN,
           is_taxable BOOLEAN,
           sort_order INTEGER
         )
     )
     INSERT INTO anvatrix.wage_components
       (tenant_id, key, name, component_type, calc_type, default_percent,
        is_pf_wage, is_esi_wage, is_bonus_wage, is_gratuity_wage, is_lta_eligible, is_taxable,
        is_preset, sort_order)
     SELECT t.id, d.key, d.name, d.component_type, d.calc_type, d.default_percent,
            d.is_pf_wage, d.is_esi_wage, d.is_bonus_wage, d.is_gratuity_wage,
            d.is_lta_eligible, d.is_taxable, TRUE, d.sort_order
       FROM target_tenant AS t
       CROSS JOIN preset_defaults AS d
      WHERE TRUE
     ON CONFLICT (tenant_id, key) DO NOTHING`,
    [tenantId, JSON.stringify(DEFAULT_WAGE_COMPONENTS)]
  );
  return r.rowCount;
}

module.exports = { DEFAULT_WAGE_COMPONENTS, seedWageComponents };
