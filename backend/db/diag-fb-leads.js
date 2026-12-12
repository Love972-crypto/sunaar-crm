'use strict';
// TEMP read-only Facebook Lead Ads diagnostic (Day-111 follow-up). NO writes, NO secret VALUES
// (only IS NOT NULL booleans). Splits the leadgen chain: env → connection → queue → created lead.
// Run:  node db/diag-fb-leads.js            (all FB connections + jobs)
//       node db/diag-fb-leads.js <page_id>  (focus one Page)
// Delete after use.
const { config } = require('../src/config');
const { adminPool } = require('../src/db');

const PAGE = process.argv[2] || null;

async function main() {
  const q = (sql, p = []) => adminPool.query(sql, p);

  console.log('=== 1. Shared Meta App env (booleans only — never the value) ===');
  console.table([{
    META_APP_ID_set: !!(config.meta && config.meta.appId),
    META_APP_SECRET_set: !!(config.meta && config.meta.appSecret),
    META_VERIFY_TOKEN_set: !!(config.meta && config.meta.verifyToken),
    graphApiVersion: config.meta && config.meta.graphApiVersion,
    webhook_url: `${config.apiBaseUrl}/v1/webhooks/meta`,
  }]);
  if (!(config.meta && config.meta.appSecret)) {
    console.log('  ⚠️  META_APP_SECRET unset → POST /v1/webhooks/meta acks {skipped:meta_not_configured} and DROPS every lead.');
  }
  if (!(config.meta && config.meta.verifyToken)) {
    console.log('  ⚠️  META_VERIFY_TOKEN unset → GET subscription handshake 404s → callback URL can never be verified in the Meta App.');
  }

  console.log('\n=== 2. ai_inbound_jobs table migrated? ===');
  const tbl = (await q(`SELECT to_regclass('anvatrix.ai_inbound_jobs') IS NOT NULL AS x`)).rows[0].x;
  console.log('  ai_inbound_jobs exists:', tbl, tbl ? '' : '  ⚠️  table MISSING → webhook enqueue throws 42P01 → 500 → Meta retries forever, nothing lands.');
  const ccTbl = (await q(`SELECT to_regclass('anvatrix.channel_connections') IS NOT NULL AS x`)).rows[0].x;
  console.log('  channel_connections exists:', ccTbl, ccTbl ? '' : '  ⚠️  table MISSING → no Page can ever be connected.');

  if (ccTbl) {
    console.log('\n=== 3. Facebook connections (is the Page linked + token present?) ===');
    const conns = (await q(`
      SELECT cc.tenant_id, t.slug, cc.external_account_id AS page_id, cc.status,
             (cc.page_token_enc IS NOT NULL) AS token_set, cc.updated_at
        FROM anvatrix.channel_connections cc
        LEFT JOIN anvatrix.tenants t ON t.id = cc.tenant_id
       WHERE cc.platform = 'facebook' ${PAGE ? 'AND cc.external_account_id = $1' : ''}
       ORDER BY cc.updated_at DESC`, PAGE ? [PAGE] : [])).rows;
    console.table(conns.length ? conns : [{ note: PAGE ? `NO facebook connection for page_id=${PAGE} → webhook resolveByAccount() returns null → lead DROPPED ("unlinked Page")` : 'NO facebook connections at all' }]);
  }

  if (tbl) {
    console.log('\n=== 4. Leadgen jobs in the queue (status spread) ===');
    const spread = (await q(`
      SELECT page_id, status, count(*)::int AS n
        FROM anvatrix.ai_inbound_jobs
       WHERE platform='facebook' AND kind='leadgen' ${PAGE ? 'AND page_id = $1' : ''}
       GROUP BY page_id, status ORDER BY page_id, status`, PAGE ? [PAGE] : [])).rows;
    console.table(spread.length ? spread : [{ note: 'ZERO leadgen jobs enqueued → the webhook never reached enqueue (FB did not deliver, OR META_APP_SECRET unset → dropped, OR Page not linked → dropped). Problem is UPSTREAM of our queue.' }]);

    console.log('\n=== 5. Most recent 10 leadgen jobs (full detail incl. last_error) ===');
    const recent = (await q(`
      SELECT id, tenant_id, page_id, external_id AS leadgen_id, form_id, status, attempts,
             left(coalesce(last_error,''), 120) AS last_error, customer_id, created_at, updated_at
        FROM anvatrix.ai_inbound_jobs
       WHERE platform='facebook' AND kind='leadgen' ${PAGE ? 'AND page_id = $1' : ''}
       ORDER BY created_at DESC LIMIT 10`, PAGE ? [PAGE] : [])).rows;
    console.table(recent.length ? recent : [{ note: 'no rows' }]);
  }

  console.log('\n=== 6. Customers actually created from FB Lead Ads (customer_sources) ===');
  const srcTbl = (await q(`SELECT to_regclass('anvatrix.customer_sources') IS NOT NULL AS x`)).rows[0].x;
  if (srcTbl) {
    const created = (await q(`
      SELECT tenant_id, count(*)::int AS fb_leads, max(captured_at) AS latest
        FROM anvatrix.customer_sources
       WHERE source='fb_lead_ads'
       GROUP BY tenant_id ORDER BY fb_leads DESC`)).rows;
    console.table(created.length ? created : [{ note: 'NO customers ever created from fb_lead_ads' }]);
  } else {
    console.log('  customer_sources table missing.');
  }

  console.log('\n=== 7. Leadgen sweeper config ===');
  console.table([config.leadgen || { note: 'no leadgen config' }]);
}

main().then(() => process.exit(0)).catch((e) => { console.error('DIAG ERROR:', e.message); process.exit(1); });
