'use strict';
// ============================================================================
// Day 79 (T1) — INBOUND WEBHOOK load test + integrity gate. OWNER-HAND.
//
// 🔴 Lives in loadtest/ (NOT test/) so `node --test` never auto-runs it during `npm test`.
// 🔴 Run ONLY against a DISPOSABLE Neon branch (autosuspend off), AFTER:
//      1) seed-tenants.js has written loadtest/tenants.json WITH a webhookSecret per tenant
//         (the Day-79 seed-tenants emits it; an older tenants.json without it → this aborts).
//      2) the server is up with LOAD_TEST=1 (bypasses the 3000/min global IP floor — a burst from
//         one IP would otherwise 429), the background sweepers disabled, and PG_POOL_MAX set+recorded.
//
//   BASE=http://127.0.0.1:3000 COUNT=1000 CONCURRENCY=50 node loadtest/webhook-run.js
//
// Why this exists: the apptask line "1000 inbound webhooks/min — verify all logged without drops"
// is UNFALSIFIABLE by eyeballing HTTP 200s (an unsigned request 401s on every call and writes zero
// rows; an INSERT bug still returns 200). So the pass/fail is a DB-row integrity gate, not a status
// code. It drives the PUBLIC route POST /v1/webhooks/whatsapp/360dialog/:tenantId with a REAL
// D360-Signature HMAC (same as whatsappWebhook.test.js), then asserts on customer_communications:
//   (1) NO DROPS  — every unique injected wamid produced exactly one row;
//   (2) NO DUPES  — no wamid produced more than one row (the pg_advisory_xact_lock proof);
//   (3) RETRY-STORM — N identical wamids fired concurrently → exactly ONE row (the core invariant).
// ============================================================================
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');
const { adminPool } = require('../src/db');

const BASE = process.env.BASE || 'http://127.0.0.1:3000';
const COUNT = Number(process.env.COUNT || 1000);
const CONCURRENCY = Number(process.env.CONCURRENCY || 50);
const STORM = Number(process.env.STORM || 25); // identical-wamid retry storm size
const RUN = Date.now().toString(36);

const tenants = JSON.parse(fs.readFileSync(path.join(__dirname, 'tenants.json'), 'utf8'))
  .filter((t) => t.webhookSecret);
if (!tenants.length) {
  console.error('No tenants with a webhookSecret in loadtest/tenants.json — re-run the Day-79 seed-tenants.js.');
  process.exit(1);
}

const sign = (bodyStr, secret) => crypto.createHmac('sha256', secret).update(bodyStr).digest('hex');

// One fixed Indian-mobile sender per tenant → exactly ONE lead is auto-created per tenant and every
// later message matches it (keeps the run light + bounded; the integrity gate keys on wamid regardless).
const fromFor = (i) => `9198${String(i % 1e8).padStart(8, '0')}`;

// A 360Dialog / WhatsApp Cloud API inbound text payload (mirrors whatsappWebhook.test.js).
function inboundPayload(from, wamid, text = 'load') {
  return {
    object: 'whatsapp_business_account',
    entry: [{ changes: [{ value: {
      messaging_product: 'whatsapp',
      messages: [{ from, id: wamid, type: 'text', text: { body: text }, timestamp: '1700000000' }],
    } }] }],
  };
}

async function postWebhook(tenant, payload) {
  const body = JSON.stringify(payload);
  const sig = sign(body, tenant.webhookSecret);
  const r = await fetch(`${BASE}/v1/webhooks/whatsapp/360dialog/${tenant.tenantId}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json', 'D360-Signature': sig },
    body,
  });
  await r.arrayBuffer();
  return r.status;
}

async function main() {
  // 1) Build the injected set: COUNT unique wamids, round-robin across tenants.
  const injected = [];
  for (let i = 0; i < COUNT; i += 1) {
    const t = tenants[i % tenants.length];
    injected.push({ tenant: t, tenantId: t.tenantId, wamid: `wamid.zz79load.${RUN}.${i}`, from: fromFor(i % tenants.length) });
  }

  // 2) Drive CONCURRENCY workers over the queue. `next++` is atomic between awaits (single-threaded),
  //    so no two workers ever claim the same item.
  const t0 = Date.now();
  let next = 0; let ok = 0; let n429 = 0; let nOther = 0; let nErr = 0;
  async function worker() {
    while (next < injected.length) {
      const item = injected[next]; next += 1;
      try {
        const st = await postWebhook(item.tenant, inboundPayload(item.from, item.wamid)); // eslint-disable-line no-await-in-loop
        if (st === 429) n429 += 1;
        else if (st >= 200 && st < 300) ok += 1;
        else nOther += 1;
      } catch { nErr += 1; }
    }
  }
  await Promise.all(Array.from({ length: CONCURRENCY }, worker));
  const secs = (Date.now() - t0) / 1000;
  process.stderr.write(`sent=${injected.length} ok=${ok} 429=${n429} other=${nOther} err=${nErr} in ${secs.toFixed(1)}s (${(injected.length / secs).toFixed(0)}/s)\n`);
  if (n429) process.stderr.write('⚠️  got 429s — start the server with LOAD_TEST=1 to bypass the global IP limiter (else the count gate FAILS for the wrong reason).\n');

  // 3) Settle (the webhook COMMITs inside its handler before responding, but give in-flight writes a
  //    moment), then the TWO-assertion integrity gate, grouped per tenant.
  await new Promise((r) => setTimeout(r, 1500));
  const byTenant = new Map();
  for (const it of injected) {
    if (!byTenant.has(it.tenantId)) byTenant.set(it.tenantId, []);
    byTenant.get(it.tenantId).push(it.wamid);
  }
  let drops = 0; let dups = 0;
  for (const [tenantId, wamids] of byTenant) {
    const { rows } = await adminPool.query( // eslint-disable-line no-await-in-loop
      `SELECT external_id, COUNT(*)::int AS c FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND direction = 'inbound' AND external_id = ANY($2::text[])
        GROUP BY external_id`,
      [tenantId, wamids],
    );
    const seen = new Set(rows.map((r) => r.external_id));
    for (const w of wamids) if (!seen.has(w)) drops += 1;
    for (const r of rows) if (r.c > 1) dups += 1;
  }

  // 4) Retry-storm: fire STORM identical wamids concurrently → the advisory lock must yield exactly 1 row.
  const stormTenant = tenants[0];
  const stormWamid = `wamid.zz79storm.${RUN}`;
  await Promise.all(Array.from({ length: STORM }, () => postWebhook(stormTenant, inboundPayload(fromFor(0), stormWamid))));
  await new Promise((r) => setTimeout(r, 1000));
  const stormRows = (await adminPool.query(
    `SELECT COUNT(*)::int AS c FROM anvatrix.customer_communications
      WHERE tenant_id = $1 AND direction = 'inbound' AND external_id = $2`,
    [stormTenant.tenantId, stormWamid],
  )).rows[0].c;

  // 5) Verdict.
  const pass = drops === 0 && dups === 0 && stormRows === 1 && nErr === 0;
  console.log('\n── Day-79 webhook integrity gate ─────────────────────────────');
  console.log(`injected unique   : ${injected.length}`);
  console.log(`drops (missing)   : ${drops}            ${drops === 0 ? 'OK' : 'FAIL'}`);
  console.log(`duplicate wamids  : ${dups}            ${dups === 0 ? 'OK' : 'FAIL'}`);
  console.log(`retry-storm (${STORM}×) → rows : ${stormRows}    ${stormRows === 1 ? 'OK' : 'FAIL'}`);
  console.log('\nGATE = every unique inbound message logged exactly once; a retry storm of one id → one row.');
  console.log(`${pass ? '✅ PASS' : '❌ FAIL'} — record the result + the PG_POOL_MAX you ran with in docs/PERF-BASELINE-D79.md.\n`);
  await adminPool.end();
  process.exitCode = pass ? 0 : 1;
}

main().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
