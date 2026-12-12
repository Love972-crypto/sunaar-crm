'use strict';
// ============================================================================
// Day 77 T6 — PLATFORM WhatsApp margin report (OWNER-ONLY CLI).
//   node db/wa-margin-report.js [YYYY-MM]     (default = current IST month)
//
// Per tenant for the month: billable conversations, OUR Meta cost (Σ cost_inr), the
// subscription revenue (seats × monthly plan price), and margin. Read-only via adminPool.
//
// ⚠️ This shows OUR economics (cost + margin) — it is intentionally a CLI for the platform
//    owner (Vipin) ONLY. There is NO tenant route/UI for this (the tenant report at
//    GET /v1/billing/wa-usage shows the tenant only its own usage + overage, never our cost).
//    Revenue here = seats × monthly plan price; it excludes GST and yearly-cycle normalisation,
//    so treat the margin as an estimate.
// ============================================================================
const { adminPool } = require('../src/db');

async function main() {
  const arg = process.argv[2];
  const monthOk = /^\d{4}-(0[1-9]|1[0-2])$/.test(arg || '');
  const client = await adminPool.connect();
  try {
    const { rows: mrow } = await client.query(
      monthOk
        ? "SELECT ($1 || '-01')::date AS bm"
        : "SELECT date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata')::date AS bm",
      monthOk ? [arg] : []
    );
    const billingMonth = mrow[0].bm;
    const monthLabel = String(billingMonth).slice(0, 7);

    const { rows } = await client.query(
      `SELECT t.id AS tenant_id, t.name AS tenant,
              sp.code AS plan, ts.seats,
              sp.price_monthly::double precision AS price_monthly,
              COALESCE(cc.billable, 0) AS billable_convos,
              COALESCE(cc.cost_inr, 0)::double precision AS wa_cost_inr
         FROM anvatrix.tenants t
         JOIN anvatrix.tenant_subscriptions ts ON ts.tenant_id = t.id
         JOIN anvatrix.subscription_plans sp ON sp.id = ts.plan_id
         LEFT JOIN LATERAL (
           SELECT COUNT(*) FILTER (WHERE is_new_conversation) AS billable,
                  COALESCE(SUM(cost_inr),0) AS cost_inr
             FROM anvatrix.communication_costs
            WHERE tenant_id = t.id AND billing_month = $1 AND category <> 'service'
         ) cc ON true
        WHERE ts.status IN ('active','past_due','trial')
        ORDER BY wa_cost_inr DESC`,
      [billingMonth]
    );

    console.log(`\nWhatsApp margin — ${monthLabel} (IST)\n`);
    console.log(
      'tenant'.padEnd(26), 'plan'.padEnd(11), 'seats'.padStart(6),
      'billable'.padStart(10), 'WA cost'.padStart(11), 'plan rev'.padStart(11), 'margin'.padStart(11)
    );
    console.log('-'.repeat(88));
    let totCost = 0;
    let totRev = 0;
    for (const r of rows) {
      const seats = Number(r.seats) || 1;
      const rev = Number(r.price_monthly || 0) * seats;
      const cost = Number(r.wa_cost_inr || 0);
      totCost += cost;
      totRev += rev;
      console.log(
        String(r.tenant || r.tenant_id).slice(0, 25).padEnd(26),
        String(r.plan).padEnd(11),
        String(seats).padStart(6),
        String(r.billable_convos).padStart(10),
        cost.toFixed(2).padStart(11),
        rev.toFixed(2).padStart(11),
        (rev - cost).toFixed(2).padStart(11)
      );
    }
    console.log('-'.repeat(88));
    console.log(
      'TOTAL'.padEnd(55),
      totCost.toFixed(2).padStart(11),
      totRev.toFixed(2).padStart(11),
      (totRev - totCost).toFixed(2).padStart(11)
    );
    console.log('\nNote: revenue = seats × monthly plan price (excludes GST + yearly cycles). Estimate.\n');
  } finally {
    client.release();
    await adminPool.end();
  }
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
