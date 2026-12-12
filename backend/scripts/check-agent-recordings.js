'use strict';

// Read-only: why one staff member's call recordings are (not) reaching the server.
// Run ON THE SERVER from backend/:  node scripts/check-agent-recordings.js "<name>" [days=14]
// SELECT only. Phone numbers are masked to their last 4 digits.

const db = require('../src/db');

const name = String(process.argv[2] || '').trim();
const days = Math.max(1, Math.min(90, Number(process.argv[3]) || 14));
if (!name) {
  console.error('Usage: node scripts/check-agent-recordings.js "<staff name>" [days]');
  process.exit(1);
}

const out = [];
async function q(label, sql, params = []) {
  out.push(`\n${label}`);
  try {
    const { rows } = await db.adminQuery(sql, params);
    if (!rows.length) out.push('        (no rows)');
    for (const r of rows) out.push(`        ${JSON.stringify(r)}`);
  } catch (e) {
    out.push(`  FAIL  ${e.message}`);
  }
}

const IST = (col) => `to_char(${col} AT TIME ZONE 'Asia/Kolkata', 'DD Mon HH24:MI')`;
const AGENT = `cl.agent_user_id IN (SELECT id FROM anvatrix.users WHERE name ILIKE $1)`;
const WINDOW = `cl.occurred_at > now() - interval '${days} days'`;

(async () => {
  const like = `%${name}%`;

  await q('[1] Matching staff accounts', `
    SELECT u.name, u.role, u.is_active, right(u.id::text, 6) AS user_id_tail, t.name AS tenant
      FROM anvatrix.users u LEFT JOIN anvatrix.tenants t ON t.id = u.tenant_id
     WHERE u.name ILIKE $1`, [like]);

  await q('[2] Phone status (every device, every pipeline)', `
    SELECT u.name, right(h.device_install_id, 6) AS device, h.pipeline, h.status_code, h.backlog_count,
           h.permission_state, h.provider_state, h.battery_restricted,
           ${IST('h.last_success_at')} AS last_success_ist, ${IST('h.heartbeat_at')} AS heartbeat_ist,
           ${IST('h.oldest_pending_at')} AS oldest_pending_ist, h.app_version
      FROM anvatrix.mobile_pipeline_health h JOIN anvatrix.users u ON u.id = h.user_id
     WHERE u.name ILIKE $1
     ORDER BY h.heartbeat_at DESC`, [like]);

  await q(`[3] Per day (last ${days} days, IST)`, `
    SELECT to_char(cl.occurred_at AT TIME ZONE 'Asia/Kolkata', 'DD Mon') AS day,
           count(*)::int AS calls,
           count(*) FILTER (WHERE cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds > 0)::int AS connected,
           count(*) FILTER (WHERE cl.recording_expected_at IS NOT NULL)::int AS phone_found_recording,
           count(cr.id) FILTER (WHERE cr.status = 'active')::int AS playable,
           count(cr.id) FILTER (WHERE cr.status = 'pending')::int AS pending,
           count(cr.id) FILTER (WHERE cr.status = 'failed')::int AS failed,
           count(*) FILTER (WHERE cl.recording_missing_reason IS NOT NULL)::int AS phone_said_missing
      FROM anvatrix.call_logs cl
      LEFT JOIN anvatrix.call_recordings cr ON cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id
     WHERE ${AGENT} AND ${WINDOW}
     GROUP BY 1, date_trunc('day', cl.occurred_at AT TIME ZONE 'Asia/Kolkata')
     ORDER BY date_trunc('day', cl.occurred_at AT TIME ZONE 'Asia/Kolkata') DESC`, [like]);

  await q('[4] Reasons the phone gave for a missing recording', `
    SELECT cl.recording_missing_reason AS reason, count(*)::int AS calls
      FROM anvatrix.call_logs cl
     WHERE ${AGENT} AND ${WINDOW} AND cl.recording_missing_reason IS NOT NULL
     GROUP BY 1 ORDER BY 2 DESC`, [like]);

  await q('[5] Last 20 connected calls', `
    SELECT ${IST('cl.occurred_at')} AS call_ist, cl.call_type, cl.duration_seconds AS secs,
           '…' || right(coalesce(cl.phone_e164, cl.raw_number, ''), 4) AS number,
           ${IST('cl.recording_expected_at')} AS phone_found_rec_ist,
           cl.recording_missing_reason AS missing_reason,
           cr.status AS rec_status, cr.size_bytes AS rec_bytes, round(cr.duration_ms / 1000.0)::int AS rec_secs,
           ${IST('cr.created_at')} AS rec_created_ist, ${IST('cr.updated_at')} AS rec_updated_ist
      FROM anvatrix.call_logs cl
      LEFT JOIN anvatrix.call_recordings cr ON cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id
     WHERE ${AGENT} AND cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds > 0
     ORDER BY cl.occurred_at DESC
     LIMIT 20`, [like]);

  await q('[6] Newest call row of any kind (is the phone still sending calls at all?)', `
    SELECT ${IST('max(cl.occurred_at)')} AS newest_call_ist, ${IST('max(cl.created_at)')} AS newest_row_created_ist,
           count(*) FILTER (WHERE cl.occurred_at > now() - interval '1 day')::int AS calls_last_24h
      FROM anvatrix.call_logs cl
     WHERE ${AGENT}`, [like]);

  console.log(out.join('\n'));
  try { await db.pool.end(); await db.adminPool.end(); await db.metaSessionPool.end(); } catch { /* ignore */ }
  process.exit(0);
})().catch((e) => { console.error(e); process.exit(1); });
