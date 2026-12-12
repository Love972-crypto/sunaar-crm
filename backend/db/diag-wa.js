'use strict';
// TEMP read-only WhatsApp status diagnostic (Day-92 follow-up). NO writes, NO secret values
// (only IS NOT NULL booleans). Delete after use.
const { adminPool } = require('../src/db');

async function main() {
  const q = (sql, p = []) => adminPool.query(sql, p);

  console.log('=== tenants with broadcast jobs ===');
  console.table((await q(`
    SELECT j.tenant_id, t.slug, t.name, count(*)::int AS jobs
      FROM anvatrix.wa_broadcast_jobs j
      LEFT JOIN anvatrix.tenants t ON t.id = j.tenant_id
     GROUP BY j.tenant_id, t.slug, t.name
     ORDER BY jobs DESC`)).rows);

  console.log('\n=== OUTBOUND whatsapp comms: external_id presence + status spread ===');
  console.table((await q(`
    SELECT tenant_id,
           count(*)::int AS outbound,
           count(*) FILTER (WHERE external_id IS NULL)::int     AS ext_null,
           count(*) FILTER (WHERE external_id IS NOT NULL)::int AS ext_set,
           count(*) FILTER (WHERE status='sent')::int      AS sent,
           count(*) FILTER (WHERE status='delivered')::int AS delivered,
           count(*) FILTER (WHERE status='read')::int      AS read,
           count(*) FILTER (WHERE status='failed')::int    AS failed
      FROM anvatrix.customer_communications
     WHERE channel='whatsapp' AND direction='outbound'
     GROUP BY tenant_id ORDER BY outbound DESC`)).rows);

  console.log('\n=== INBOUND whatsapp comms (responses) ===');
  const inb = (await q(`
    SELECT tenant_id, count(*)::int AS inbound,
           count(*) FILTER (WHERE customer_id IS NULL)::int AS no_customer
      FROM anvatrix.customer_communications
     WHERE channel='whatsapp' AND direction='inbound'
     GROUP BY tenant_id ORDER BY inbound DESC`)).rows;
  console.table(inb.length ? inb : [{ note: 'NO inbound whatsapp messages at all (no reply ever logged)' }]);

  console.log('\n=== broadcast recipients: external_id / comm_id presence ===');
  console.table((await q(`
    SELECT tenant_id, count(*)::int AS recipients,
           count(*) FILTER (WHERE external_id IS NULL)::int AS ext_null,
           count(*) FILTER (WHERE comm_id IS NULL)::int     AS comm_null
      FROM anvatrix.wa_broadcast_recipients
     GROUP BY tenant_id ORDER BY recipients DESC`)).rows);

  console.log('\n=== comms-config table + columns ===');
  const cfgTbls = (await q(`
    SELECT table_name FROM information_schema.tables
     WHERE table_schema='anvatrix' AND table_name ILIKE '%comms_config%'`)).rows.map((r) => r.table_name);
  console.log('config tables:', cfgTbls);
  const cfgTbl = cfgTbls[0];
  if (cfgTbl) {
    const cols = (await q(`
      SELECT column_name FROM information_schema.columns
       WHERE table_schema='anvatrix' AND table_name=$1 ORDER BY ordinal_position`, [cfgTbl])).rows.map((r) => r.column_name);
    console.log(`${cfgTbl} columns:`, cols.join(', '));
    // active BSP + which secrets are SET (booleans only — never the values)
    const encCols = cols.filter((c) => c.endsWith('_enc') || c.includes('active_bsp') || c.includes('verify') || c.includes('phone') || c.includes('waba'));
    const sel = encCols.map((c) =>
      c.includes('active_bsp') ? `${c}` : `(${c} IS NOT NULL) AS ${c}_set`).join(', ');
    if (sel) {
      console.log('\n=== per-tenant comms config (booleans / active bsp) ===');
      console.table((await q(`SELECT tenant_id, ${sel} FROM anvatrix.${cfgTbl}`)).rows);
    }
  }
}

main().then(() => process.exit(0)).catch((e) => { console.error('DIAG ERROR:', e.message); process.exit(1); });
