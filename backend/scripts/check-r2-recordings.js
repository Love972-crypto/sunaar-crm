'use strict';

// Call-recording / Cloudflare R2 diagnostic. Run ON THE SERVER from backend/:
//   node scripts/check-r2-recordings.js
// Database: SELECT only (nothing is changed). R2: writes ONE tiny test object under
// diagnostics/ using the exact presigned-PUT path the phone uses, reads it back, deletes it.
// Secrets are never printed.

const { config } = require('../src/config');
const r2 = require('../src/services/r2');

const out = [];
const ok = (m) => out.push(`  OK    ${m}`);
const bad = (m) => out.push(`  FAIL  ${m}`);
const info = (m) => out.push(`        ${m}`);

function checkEnv() {
  out.push('\n[1] R2 settings (.env)');
  const c = config.r2 || {};
  for (const [name, value] of [
    ['R2_ENDPOINT', c.endpoint],
    ['R2_ACCESS_KEY_ID', c.accessKeyId],
    ['R2_SECRET_ACCESS_KEY', c.secretAccessKey],
    ['R2_BUCKET', c.bucket],
  ]) {
    if (!value || String(value).includes('REPLACE')) bad(`${name} is missing or still a placeholder`);
    else ok(`${name} is set`);
  }
  if (c.endpoint) {
    let u;
    try { u = new URL(c.endpoint); } catch { bad('R2_ENDPOINT is not a valid URL'); return; }
    if (u.protocol !== 'https:') bad('R2_ENDPOINT must start with https://');
    if (!/\.r2\.cloudflarestorage\.com$/i.test(u.hostname)) {
      bad(`R2_ENDPOINT host "${u.hostname}" is not <account-id>.r2.cloudflarestorage.com `
        + '(do NOT use the r2.dev public URL or a custom domain here)');
    } else ok(`R2_ENDPOINT host ${u.hostname}`);
    if (u.pathname && u.pathname !== '/') {
      bad(`R2_ENDPOINT must not contain a path ("${u.pathname}") — remove the bucket name from the URL`);
    }
    if (/\.eu\.r2\.|\.fedramp\./i.test(u.hostname)) info('jurisdiction endpoint in use — bucket must be in that jurisdiction');
  }
  if (c.secretAccessKey && String(c.secretAccessKey).length !== 64) {
    info(`R2_SECRET_ACCESS_KEY length is ${String(c.secretAccessKey).length} (Cloudflare secrets are 64 chars) — check for spaces/quotes`);
  }
  if (c.accessKeyId && String(c.accessKeyId).length !== 32) {
    info(`R2_ACCESS_KEY_ID length is ${String(c.accessKeyId).length} (Cloudflare key ids are 32 chars)`);
  }
}

async function checkR2RoundTrip() {
  out.push('\n[2] R2 upload test (same path as the phone: presigned PUT -> HEAD -> GET -> DELETE)');
  if (!r2.isConfigured()) { bad('R2 not configured — skipping'); return; }
  const key = `diagnostics/recording-check-${Date.now()}.m4a`;
  const body = Buffer.from('anvatrix-r2-diagnostic');
  try {
    const url = await r2.presignPut({ key, contentType: 'audio/mp4', expiresIn: 300 });
    const put = await fetch(url, { method: 'PUT', headers: { 'Content-Type': 'audio/mp4' }, body });
    if (!put.ok) {
      const text = (await put.text()).slice(0, 400);
      bad(`presigned PUT returned HTTP ${put.status}`);
      info(text.replace(/\s+/g, ' '));
      if (put.status === 403) info('403 = wrong access key/secret, token lacks "Object Read & Write" on this bucket, or server clock is wrong');
      if (put.status === 404) info('404 = bucket name (R2_BUCKET) does not exist in this account');
      return;
    }
    ok(`presigned PUT HTTP ${put.status}`);
    const head = await r2.headObject(key);
    if (Number(head.size) === body.length) ok(`HEAD size ${head.size} matches`);
    else bad(`HEAD size ${head.size} != ${body.length}`);
    const getUrl = await r2.presignGet({ key, expiresIn: 300 });
    const get = await fetch(getUrl);
    if (get.ok && Buffer.from(await get.arrayBuffer()).equals(body)) ok('presigned GET (playback) works');
    else bad(`presigned GET returned HTTP ${get.status}`);
  } catch (e) {
    bad(`R2 error: ${e.name || 'Error'}: ${e.message}`);
    if (/getaddrinfo|ENOTFOUND|ECONNREFUSED|ETIMEDOUT/i.test(String(e.message))) {
      info('server cannot reach Cloudflare R2 — check DNS/firewall on the VPS');
    }
    if (/SignatureDoesNotMatch|InvalidAccessKeyId|Unauthorized|AccessDenied/i.test(`${e.name} ${e.message}`)) {
      info('credentials rejected — create a new R2 API token (Object Read & Write) and update .env');
    }
    if (/RequestTimeTooSkewed/i.test(`${e.name} ${e.message}`)) info('server clock is wrong — enable NTP (timedatectl set-ntp true)');
  } finally {
    try { await r2.deleteObject(key); } catch { /* best effort */ }
  }
  info(`server clock (UTC): ${new Date().toISOString()}`);
}

async function q(db, label, sql) {
  try {
    const { rows } = await db.adminQuery(sql);
    out.push(`\n${label}`);
    if (!rows.length) info('(no rows)');
    for (const r of rows) info(JSON.stringify(r));
  } catch (e) {
    out.push(`\n${label}`);
    bad(`query failed: ${e.message}`);
  }
}

async function checkDatabase() {
  let db;
  try { db = require('../src/db'); } catch (e) { bad(`cannot load db: ${e.message}`); return; }
  await q(db, '[3] Connected calls (last 7 days) vs recordings',
    `SELECT count(*) FILTER (WHERE cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds > 0)::int AS connected_calls,
            count(*) FILTER (WHERE cl.recording_expected_at IS NOT NULL)::int AS phone_promised_recording,
            count(cr.id)::int AS recording_rows,
            count(*) FILTER (WHERE cr.status = 'active')::int AS active_playable,
            count(*) FILTER (WHERE cr.status = 'pending')::int AS stuck_pending,
            count(*) FILTER (WHERE cr.status = 'failed')::int AS failed,
            count(*) FILTER (WHERE cl.recording_missing_reason IS NOT NULL)::int AS phone_said_missing
       FROM anvatrix.call_logs cl
       LEFT JOIN anvatrix.call_recordings cr ON cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id
      WHERE cl.occurred_at > now() - interval '7 days'`);
  await q(db, '[4] Last 10 recording rows',
    `SELECT status, content_type, size_bytes, created_at, updated_at
       FROM anvatrix.call_recordings ORDER BY created_at DESC LIMIT 10`);
  await q(db, '[5] Phone-side recording pipeline status (per device)',
    `SELECT u.name AS agent, h.pipeline, h.status_code, h.backlog_count, h.last_success_at, h.heartbeat_at, h.app_version
       FROM anvatrix.mobile_pipeline_health h
       LEFT JOIN anvatrix.users u ON u.id = h.user_id
      WHERE h.pipeline ILIKE '%record%' OR h.status_code NOT IN ('healthy','ok')
      ORDER BY h.heartbeat_at DESC LIMIT 20`);
  await q(db, '[6] Recording settings per tenant',
    `SELECT t.name,
            (SELECT jsonb_object_agg(e.key, e.value)
               FROM jsonb_each(COALESCE(t.settings, '{}'::jsonb)) e
              WHERE e.key ILIKE '%record%' OR e.key ILIKE '%disclos%') AS recording_settings
       FROM anvatrix.tenants t ORDER BY t.created_at DESC LIMIT 10`);
  try { await db.pool.end(); await db.adminPool.end(); await db.metaSessionPool.end(); } catch { /* ignore */ }
}

(async () => {
  checkEnv();
  await checkR2RoundTrip();
  await checkDatabase();
  console.log(out.join('\n'));
  process.exit(0);
})().catch((e) => { console.error(e); process.exit(1); });
