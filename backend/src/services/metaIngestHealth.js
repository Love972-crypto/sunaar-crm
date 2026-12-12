'use strict';

// Sanitized, generation-scoped health for Meta's durable lead and Social Inbox
// queues. Counts are derived only from the tenant's current active/token-expired
// connection rows. Provider errors, Page ids, job ids and retry timestamps never
// leave this service.
const { adminPool } = require('../db');

const LEAD_OWNERSHIP_CHANGED = "COALESCE(j.last_error,'') LIKE 'ownership_changed%'";

const LEAD_HEALTH_SQL = `SELECT
  (COUNT(*) FILTER (WHERE
    (j.status='pending' AND j.attempts=0)
    OR (j.status='processing' AND j.attempts<=1)
  ))::int AS pending,
  (COUNT(*) FILTER (WHERE
    (j.status='pending' AND j.attempts>0)
    OR (j.status='processing' AND j.attempts>1)
    OR (j.status='error'
      AND NOT (${LEAD_OWNERSHIP_CHANGED})
      AND (
        COALESCE(j.last_error,'') NOT LIKE 'token:%'
        OR (c.status='active' AND c.updated_at>j.updated_at)
      ))
  ))::int AS retrying,
  (COUNT(*) FILTER (WHERE
    j.status='error'
    AND (
      ${LEAD_OWNERSHIP_CHANGED}
      OR (COALESCE(j.last_error,'') LIKE 'token:%'
        AND NOT (c.status='active' AND c.updated_at>j.updated_at))
    )
  ))::int AS blocked,
  (COUNT(*) FILTER (WHERE j.status='dead'))::int AS failed,
  (COUNT(*) FILTER (WHERE
    j.status='dead' AND NOT (${LEAD_OWNERSHIP_CHANGED})
  ))::int AS retryable
 FROM anvatrix.ai_inbound_jobs j
 JOIN anvatrix.channel_connections c
   ON c.id=j.connection_id AND c.tenant_id=j.tenant_id
 WHERE j.tenant_id=$1
   AND j.platform='facebook' AND j.kind='leadgen'
   AND j.status IN ('pending','processing','error','dead')
   AND c.platform='facebook'
   AND c.status IN ('active','token_expired')`;

const SOCIAL_HEALTH_SQL = `SELECT
  (COUNT(*) FILTER (WHERE
    (e.status='pending' AND e.attempts=0)
    OR (e.status='processing' AND e.attempts<=1)
  ))::int AS pending,
  (COUNT(*) FILTER (WHERE
    (e.status='pending' AND e.attempts>0)
    OR (e.status='processing' AND e.attempts>1)
  ))::int AS retrying,
  0::int AS blocked,
  (COUNT(*) FILTER (WHERE e.status IN ('failed','dead')))::int AS failed,
  (COUNT(*) FILTER (WHERE
    e.status IN ('failed','dead')
    AND COALESCE(e.last_error,'') NOT LIKE 'ownership_changed%'
  ))::int AS retryable
 FROM anvatrix.social_inbound_events e
 JOIN anvatrix.channel_connections c
   ON c.id=e.connection_id AND c.tenant_id=e.tenant_id
 WHERE e.tenant_id=$1
   AND ($2::text IS NULL OR e.platform=$2)
   AND e.status IN ('pending','processing','failed','dead')
   AND c.platform=e.platform
   AND c.status IN ('active','token_expired')`;

function safeCount(value) {
  const parsed = Number(value);
  if (!Number.isFinite(parsed) || parsed <= 0) return 0;
  return Math.min(Math.floor(parsed), Number.MAX_SAFE_INTEGER);
}

function bucket(row = {}) {
  return {
    pending: safeCount(row.pending),
    retrying: safeCount(row.retrying),
    blocked: safeCount(row.blocked),
    failed: safeCount(row.failed),
    retryable: safeCount(row.retryable),
  };
}

function combine(lead, social, available = true) {
  const total = {
    pending: safeCount(lead.pending + social.pending),
    retrying: safeCount(lead.retrying + social.retrying),
    blocked: safeCount(lead.blocked + social.blocked),
    failed: safeCount(lead.failed + social.failed),
    retryable: safeCount(lead.retryable + social.retryable),
  };
  return {
    available: available === true,
    needs_action: total.blocked > 0 || total.failed > 0,
    lead,
    social,
    total,
  };
}

function emptyHealth(available = false) {
  return combine(bucket(), bucket(), available);
}

async function getHealth(tenantId, queryable = adminPool, { platform = null } = {}) {
  const selectedPlatform = ['facebook', 'instagram'].includes(platform) ? platform : null;
  const leadResult = selectedPlatform === 'instagram'
    ? { rows: [bucket()] }
    : await queryable.query(LEAD_HEALTH_SQL, [tenantId]);
  const socialResult = await queryable.query(
    SOCIAL_HEALTH_SQL,
    [tenantId, selectedPlatform],
  );
  return combine(
    bucket(leadResult.rows[0]),
    bucket(socialResult.rows[0]),
  );
}

async function retryFailed(
  tenantId, pool = adminPool, { platform = 'facebook' } = {},
) {
  const selectedPlatform = platform === 'instagram' ? 'instagram' : 'facebook';
  const client = await pool.connect();
  let transactionOpen = false;
  try {
    await client.query('BEGIN');
    transactionOpen = true;
    const current = await client.query(
      `SELECT id
         FROM anvatrix.channel_connections
        WHERE tenant_id=$1
          AND platform=$2
          AND status IN ('active','token_expired')
        ORDER BY id
        FOR SHARE`,
      [tenantId, selectedPlatform],
    );
    const connectionIds = current.rows.map((row) => row.id);

    const lead = selectedPlatform === 'facebook' ? await client.query(
      `UPDATE anvatrix.ai_inbound_jobs
          SET status='pending',attempts=0,next_attempt_at=now(),last_error=NULL,updated_at=now()
        WHERE tenant_id=$1
          AND connection_id=ANY($2::uuid[])
          AND platform='facebook' AND kind='leadgen'
          AND status='dead'
          AND COALESCE(last_error,'') NOT LIKE 'ownership_changed%'`,
      [tenantId, connectionIds],
    ) : { rowCount: 0 };
    const social = await client.query(
      `UPDATE anvatrix.social_inbound_events
          SET status='pending',attempts=0,available_at=now(),processing_started_at=NULL,
              processed_at=NULL,last_error=NULL,updated_at=now()
        WHERE tenant_id=$1
          AND connection_id=ANY($2::uuid[])
          AND platform=$3
          AND status IN ('failed','dead')
          AND COALESCE(last_error,'') NOT LIKE 'ownership_changed%'`,
      [tenantId, connectionIds, selectedPlatform],
    );
    const ingestHealth = await getHealth(
      tenantId, client, { platform: selectedPlatform },
    );
    await client.query('COMMIT');
    transactionOpen = false;
    const leadCount = safeCount(lead.rowCount);
    const socialCount = safeCount(social.rowCount);
    return {
      requeued: {
        lead: leadCount,
        social: socialCount,
        total: leadCount + socialCount,
      },
      ingest_health: ingestHealth,
    };
  } catch (error) {
    if (transactionOpen) await client.query('ROLLBACK').catch(() => {});
    throw error;
  } finally {
    client.release();
  }
}

module.exports = {
  emptyHealth,
  getHealth,
  retryFailed,
};
