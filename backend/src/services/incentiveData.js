// ============================================================================
// Incentive data access — the database reads behind the incentive (moved out of routes/incentives.js
// on 21-Dec-2026 so the CRM performance leaderboard can show the same bills and amount without
// working them out a second way). The rules themselves stay in services/incentives.js (no database).
// ============================================================================

const { rulesFromSettings, classifyEntries, summarizeMonth } = require('./incentives');

const TZ_SQL = `COALESCE(NULLIF(t.settings->>'timezone', ''), 'Asia/Kolkata')`;

async function tableReady(db) {
  const { rows } = await db.query(`SELECT to_regclass('anvatrix.lead_conversions') IS NOT NULL AS ready`);
  return rows[0].ready === true;
}

async function tenantInfo(db, tenantId) {
  const { rows } = await db.query(
    `SELECT t.settings, to_char(now() AT TIME ZONE ${TZ_SQL}, 'YYYY-MM') AS this_month
       FROM anvatrix.tenants t WHERE t.id = $1`,
    [tenantId]
  );
  return rows[0] || null;
}

// Every purchase entry of the workspace, oldest first — the duplicate rule is "for all time".
async function purchaseRows(db, tenantId) {
  const { rows } = await db.query(
    `SELECT lc.id, lc.customer_id, c.name AS lead_name, lc.agent_id, u.name AS agent_name, u.emp_code,
            COALESCE(b.code, lc.showroom_name) AS showroom_code, lc.store_customer_id, lc.customer_mobile,
            lc.purchase_amount, lc.invoices, to_char(lc.bill_date, 'YYYY-MM-DD') AS bill_date, lc.created_at,
            lc.source AS entry_source
       FROM anvatrix.lead_conversions lc
       JOIN anvatrix.customers c ON c.id = lc.customer_id AND c.tenant_id = lc.tenant_id
       LEFT JOIN anvatrix.branches b ON b.id = lc.branch_id AND b.tenant_id = lc.tenant_id
       LEFT JOIN anvatrix.users u ON u.id = lc.agent_id AND u.tenant_id = lc.tenant_id
      WHERE lc.tenant_id = $1 AND lc.conversion_type IN ('purchase', 'both')
        AND lc.voided_at IS NULL
      ORDER BY lc.created_at, lc.id`,
    [tenantId]
  );
  return rows;
}

// The month's counted bills and incentive per CRM user, as a Map keyed by agent id. Empty until
// the lead_conversions table exists.
async function monthByAgent(db, tenantId, month, settings) {
  if (!(await tableReady(db))) return new Map();
  const rules = rulesFromSettings(settings);
  const all = classifyEntries(await purchaseRows(db, tenantId), rules);
  const { agents } = summarizeMonth(all, month, rules);
  return new Map(agents.filter((a) => a.agent_id != null).map((a) => [a.agent_id, a]));
}

module.exports = { tableReady, tenantInfo, purchaseRows, monthByAgent };
