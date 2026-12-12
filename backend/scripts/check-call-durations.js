'use strict';

// Read-only check of the call durations the website shows (call_logs.duration_seconds).
// Compares them with two independent signals: the uploaded recording's own length
// (call_recordings.duration_ms) and the phone's start/end timing (ended_at - started_at).
// Run ON THE SERVER from backend/:  node scripts/check-call-durations.js [days=7]
// SELECT only. Phone numbers are masked to their last 4 digits.

const db = require('../src/db');

const days = Math.max(1, Math.min(90, Number(process.argv[2]) || 7));
const WINDOW = `cl.occurred_at > now() - interval '${days} days'`;
const out = [];

async function q(label, sql) {
  out.push(`\n${label}`);
  try {
    const { rows } = await db.adminQuery(sql);
    if (!rows.length) out.push('        (no rows)');
    for (const r of rows) out.push(`        ${JSON.stringify(r)}`);
  } catch (e) {
    out.push(`  FAIL  ${e.message}`);
  }
}

const IST = (col) => `to_char(${col} AT TIME ZONE 'Asia/Kolkata', 'DD Mon HH24:MI:SS')`;
const MASK = `'…' || right(coalesce(cl.phone_e164, cl.raw_number, ''), 4)`;

(async () => {
  await q(`[1] Recorded calls (last ${days} days): website duration vs recording length`,
    `SELECT count(*)::int AS recorded_calls,
            count(*) FILTER (WHERE cr.duration_ms IS NULL)::int AS recording_length_unknown,
            count(*) FILTER (WHERE cr.duration_ms IS NOT NULL
              AND abs(cl.duration_seconds - cr.duration_ms / 1000.0) <= greatest(10, cl.duration_seconds * 0.15))::int AS close_match,
            count(*) FILTER (WHERE cr.duration_ms IS NOT NULL
              AND cl.duration_seconds > cr.duration_ms / 1000.0 + greatest(10, cl.duration_seconds * 0.15))::int AS website_longer_than_recording,
            count(*) FILTER (WHERE cr.duration_ms IS NOT NULL
              AND cl.duration_seconds + greatest(10, cl.duration_seconds * 0.15) < cr.duration_ms / 1000.0)::int AS website_shorter_than_recording
       FROM anvatrix.call_logs cl
       JOIN anvatrix.call_recordings cr ON cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id
      WHERE ${WINDOW} AND cr.status = 'active'`);

  await q('[2] Biggest mismatches: website duration vs recording length (secs)',
    `SELECT u.name AS agent, ${IST('cl.occurred_at')} AS call_time_ist, cl.call_type, ${MASK} AS number,
            cl.duration_seconds AS website_secs, round(cr.duration_ms / 1000.0)::int AS recording_secs
       FROM anvatrix.call_logs cl
       JOIN anvatrix.call_recordings cr ON cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id
       LEFT JOIN anvatrix.users u ON u.id = cl.agent_user_id
      WHERE ${WINDOW} AND cr.status = 'active' AND cr.duration_ms IS NOT NULL
      ORDER BY abs(cl.duration_seconds - cr.duration_ms / 1000.0) DESC
      LIMIT 15`);

  await q(`[3] Phone timing (last ${days} days): website duration vs ended_at - started_at`,
    `SELECT cl.timing_source,
            count(*)::int AS calls_with_timing,
            count(*) FILTER (WHERE cl.duration_seconds > extract(epoch FROM cl.ended_at - cl.started_at) + 10)::int AS talk_longer_than_whole_call,
            count(*) FILTER (WHERE cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds > 0
              AND extract(epoch FROM cl.ended_at - cl.started_at) > cl.duration_seconds + 180)::int AS call_span_3min_longer_than_talk,
            count(*) FILTER (WHERE abs(extract(epoch FROM cl.occurred_at - cl.started_at)) > 600
              AND abs(extract(epoch FROM cl.occurred_at - cl.ended_at)) > 600)::int AS timing_10min_away_from_call
       FROM anvatrix.call_logs cl
      WHERE ${WINDOW} AND cl.started_at IS NOT NULL AND cl.ended_at IS NOT NULL
      GROUP BY cl.timing_source`);

  await q('[4] Examples: talk time longer than the whole call span (impossible)',
    `SELECT u.name AS agent, ${IST('cl.occurred_at')} AS call_time_ist, cl.call_type, ${MASK} AS number,
            cl.duration_seconds AS website_secs,
            round(extract(epoch FROM cl.ended_at - cl.started_at))::int AS span_secs,
            ${IST('cl.started_at')} AS started_ist, ${IST('cl.ended_at')} AS ended_ist
       FROM anvatrix.call_logs cl
       LEFT JOIN anvatrix.users u ON u.id = cl.agent_user_id
      WHERE ${WINDOW} AND cl.started_at IS NOT NULL AND cl.ended_at IS NOT NULL
        AND cl.duration_seconds > extract(epoch FROM cl.ended_at - cl.started_at) + 10
      ORDER BY cl.duration_seconds - extract(epoch FROM cl.ended_at - cl.started_at) DESC
      LIMIT 10`);

  await q(`[5] Suspicious durations (last ${days} days)`,
    `SELECT count(*) FILTER (WHERE cl.call_type NOT IN ('incoming','outgoing') AND cl.duration_seconds > 0)::int AS missed_or_rejected_with_duration,
            count(*) FILTER (WHERE cl.duration_seconds >= 7200)::int AS over_2_hours,
            count(*) FILTER (WHERE cl.call_type IN ('incoming','outgoing') AND cl.duration_seconds = 0)::int AS answered_type_zero_secs,
            count(*)::int AS all_calls
       FROM anvatrix.call_logs cl
      WHERE ${WINDOW}`);

  await q('[6] Possible duplicate rows: same agent + number within 2 minutes',
    `SELECT u.name AS agent, ${IST('a.occurred_at')} AS first_ist, ${IST('b.occurred_at')} AS second_ist,
            '…' || right(coalesce(a.phone_e164, a.raw_number, ''), 4) AS number,
            a.call_type AS type_1, b.call_type AS type_2,
            a.duration_seconds AS secs_1, b.duration_seconds AS secs_2
       FROM anvatrix.call_logs a
       JOIN anvatrix.call_logs b
         ON b.tenant_id = a.tenant_id AND b.agent_user_id = a.agent_user_id
        AND coalesce(b.phone_e164, b.raw_number) = coalesce(a.phone_e164, a.raw_number)
        AND b.id <> a.id AND b.occurred_at > a.occurred_at
        AND b.occurred_at - a.occurred_at < interval '2 minutes'
       LEFT JOIN anvatrix.users u ON u.id = a.agent_user_id
      WHERE a.occurred_at > now() - interval '${days} days'
      ORDER BY a.occurred_at DESC
      LIMIT 15`);

  await q('[7] Per agent (recorded calls): how often website duration matches the recording',
    `SELECT u.name AS agent,
            count(*)::int AS recorded,
            count(*) FILTER (WHERE abs(cl.duration_seconds - cr.duration_ms / 1000.0) <= greatest(10, cl.duration_seconds * 0.15))::int AS match,
            count(*) FILTER (WHERE abs(cl.duration_seconds - cr.duration_ms / 1000.0) > greatest(10, cl.duration_seconds * 0.15))::int AS mismatch
       FROM anvatrix.call_logs cl
       JOIN anvatrix.call_recordings cr ON cr.tenant_id = cl.tenant_id AND cr.call_log_id = cl.id
       LEFT JOIN anvatrix.users u ON u.id = cl.agent_user_id
      WHERE ${WINDOW} AND cr.status = 'active' AND cr.duration_ms IS NOT NULL
      GROUP BY u.name
      ORDER BY count(*) DESC
      LIMIT 25`);

  console.log(out.join('\n'));
  try { await db.pool.end(); await db.adminPool.end(); await db.metaSessionPool.end(); } catch { /* ignore */ }
  process.exit(0);
})().catch((e) => { console.error(e); process.exit(1); });
