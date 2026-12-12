// ============================================================================
// Seed Razorpay PLANS for the paid catalog plans, then map each plan_id into
// subscription_plans.razorpay_plan_id_monthly / _yearly.  (Sprint 7, §7.15)
// ============================================================================
// Run:  npm run seed:razorpay      (needs RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET in .env)
// IDEMPOTENT: skips any (plan, cycle) whose razorpay_plan_id is already set, so re-running
// never creates duplicate Razorpay plans. Owner's hand (creates Razorpay objects + writes DB).
// ALL paid plans are self-serve + transparently priced (incl. Enterprise — no "custom" tier).

require('dotenv').config();
const { makeOwnerPool } = require('../src/db');
const razorpay = require('../src/services/razorpay');

const PAID = ['starter', 'growth', 'enterprise'];
const CYCLES = [
  { cycle: 'monthly', col: 'razorpay_plan_id_monthly', priceCol: 'price_monthly', period: 'monthly' },
  { cycle: 'yearly', col: 'razorpay_plan_id_yearly', priceCol: 'price_yearly', period: 'yearly' },
];

async function main() {
  if (!razorpay.isConfigured()) {
    console.error('Razorpay not configured — set RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET in backend/.env');
    process.exit(1);
  }
  const pool = makeOwnerPool();
  let created = 0;
  let skipped = 0;
  try {
    const { rows: plans } = await pool.query(
      `SELECT id, code, name,
              price_monthly::double precision AS price_monthly,
              price_yearly::double precision  AS price_yearly,
              razorpay_plan_id_monthly, razorpay_plan_id_yearly
         FROM anvatrix.subscription_plans WHERE code = ANY($1) ORDER BY sort_order`,
      [PAID]
    );
    for (const p of plans) {
      for (const c of CYCLES) {
        if (p[c.col]) { console.log(`skip   ${p.code}/${c.cycle} — already mapped (${p[c.col]})`); skipped += 1; continue; }
        const price = p[c.priceCol];
        if (!price || price <= 0) { console.log(`skip   ${p.code}/${c.cycle} — price is 0`); skipped += 1; continue; }
        // eslint-disable-next-line no-await-in-loop
        const plan = await razorpay.createPlan({
          name: `${p.name} (${c.cycle})`,
          amount: Math.round(price * 100), // paise
          period: c.period,
          interval: 1,
          notes: { app: 'anvatrix', plan_code: p.code, cycle: c.cycle },
        });
        // c.col is a fixed allowlist value (never user input) — safe to interpolate.
        // eslint-disable-next-line no-await-in-loop
        await pool.query(`UPDATE anvatrix.subscription_plans SET ${c.col} = $1 WHERE id = $2`, [plan.id, p.id]);
        console.log(`create ${p.code}/${c.cycle} → ${plan.id}  (₹${price})`);
        created += 1;
      }
    }
    console.log(`\nrazorpay plans: ${created} created, ${skipped} skipped.`);
  } finally {
    await pool.end();
  }
}

main().catch((e) => { console.error('seed:razorpay failed:', e.message); process.exit(1); });
