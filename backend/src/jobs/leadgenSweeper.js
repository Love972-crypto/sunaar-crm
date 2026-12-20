'use strict';
// ============================================================================
// Facebook Lead Ads — leadgen sweeper (Day 111). Drains anvatrix.ai_inbound_jobs: for each enqueued
// leadgen it Graph-fetches the full lead, maps fields → customers, dedups, routes (leadRouter), and
// creates the lead. Mirrors slaSweeper.js: in-process setInterval, adminPool, claim-with-FOR-UPDATE-
// SKIP-LOCKED, post-commit side effects. EVERY query carries an explicit WHERE tenant_id = $1.
//
// Ordering (review-locked): claim (short txn, COMMIT to release the lock) → Graph fetch OUTSIDE any
// txn (Meta p99 is multi-second; never hold a pool conn across it) → ONE create txn (advisory lock +
// suppression + lead-cap + assign + insert + consent + source). Consent: an FB lead has NOT opted
// into WhatsApp → consent_whatsapp_txn/promo forced FALSE via applyConsent(source='system'). Token
// death (Graph 190) → flip channel_connections.status='token_expired'. Idempotent: job UNIQUE
// absorbs Meta redelivery; an advisory lock + a customer_sources(source_subtype=leadgen_id) probe
// guard the stale-reclaim double-create.
// ============================================================================
const { adminPool } = require('../db');
const { sendToTokens } = require('../firebase');
const { config } = require('../config');
const logger = require('../logger');
const realtime = require('../services/realtime');
const channelConnections = require('../services/channelConnections');
const metaGraph = require('../services/metaGraph');
const { mapLeadFields } = require('../services/leadgenMapper');
const leadRouter = require('../services/leadRouter');
const { upsertCustomerByPhone, dedupCustomer } = require('../services/dedup');
const consentManager = require('../services/consentManager');
const { assertLeadCapacity, PlanLimitError } = require('../services/planLimits');

let timer = null;
let running = false;
let active = null;
let readinessWarningLogged = false;

const REQUIRED_JOB_COLUMNS = Object.freeze([
  'id', 'tenant_id', 'connection_id', 'platform', 'kind', 'external_id', 'page_id', 'form_id',
  'ad_id', 'status', 'attempts', 'next_attempt_at', 'last_error', 'customer_id', 'created_at',
  'updated_at',
]);
let tableReadyMemo = false;

async function tableReady(queryable = adminPool) {
  if (queryable === adminPool && tableReadyMemo) return true;
  const { rows } = await queryable.query(
    `SELECT to_regclass('anvatrix.ai_inbound_jobs') AS table_name,
      (SELECT count(*)::int FROM information_schema.columns
        WHERE table_schema='anvatrix' AND table_name='ai_inbound_jobs'
          AND column_name=ANY($1::text[])) AS required_columns,
      EXISTS (
        SELECT 1 FROM pg_constraint
         WHERE conrelid=to_regclass('anvatrix.ai_inbound_jobs')
           AND contype='f'
           AND confrelid=to_regclass('anvatrix.channel_connections')
           AND confdeltype='c'
           AND pg_get_constraintdef(oid) ILIKE '%FOREIGN KEY (connection_id)%'
      ) AS connection_fk,
      EXISTS (
        SELECT 1 FROM pg_indexes
         WHERE schemaname='anvatrix' AND indexname='ux_ai_jobs_platform_external'
           AND indexdef ILIKE '%UNIQUE INDEX%USING btree (platform, external_id)%'
      ) AS delivery_unique,
      EXISTS (
        SELECT 1 FROM pg_indexes
         WHERE schemaname='anvatrix' AND indexname='ix_ai_jobs_claim'
           AND indexdef ILIKE '%USING btree (status, next_attempt_at)%'
      ) AS claim_index,
      EXISTS (
        SELECT 1 FROM pg_indexes
         WHERE schemaname='anvatrix' AND indexname='ix_ai_jobs_connection'
           AND indexdef ILIKE '%USING btree (connection_id)%'
           AND indexdef ILIKE '%connection_id IS NOT NULL%'
      ) AS connection_index`,
    [REQUIRED_JOB_COLUMNS],
  );
  const row = rows[0] || {};
  const ready = !!row.table_name
    && row.required_columns === REQUIRED_JOB_COLUMNS.length
    && !!row.connection_fk
    && !!row.delivery_unique
    && !!row.claim_index
    && !!row.connection_index;
  if (ready && queryable === adminPool) tableReadyMemo = true;
  return ready;
}

const STALE_PROCESSING = "interval '10 minutes'";
const RETRY_BASE_MS = 60 * 1000;
const RETRY_MAX_MS = 6 * 60 * 60 * 1000;
const TOKEN_REAUTHORIZED = `EXISTS (
  SELECT 1
    FROM anvatrix.channel_connections cc
   WHERE cc.tenant_id = j.tenant_id
     AND cc.platform = 'facebook'
     AND cc.external_account_id = j.page_id
     AND (j.connection_id IS NULL OR cc.id = j.connection_id)
     AND cc.status = 'active'
     AND (
       (
         COALESCE(j.last_error, '') ~ '^token:[0-9a-f]{32}:'
         AND cc.page_token_enc IS NOT NULL
         AND md5(cc.page_token_enc) <> substring(j.last_error FROM 7 FOR 32)
       )
       OR (
         COALESCE(j.last_error, '') !~ '^token:[0-9a-f]{32}:'
         AND cc.updated_at > j.updated_at
       )
     )
)`;

function cfg() {
  return config.leadgen || {};
}

function normalizedMaxAttempts(value = cfg().maxAttempts) {
  const parsed = Number(value);
  return Number.isFinite(parsed) && parsed >= 1 ? Math.floor(parsed) : 5;
}

// Attempt 1 waits 1 minute, then 2m, 4m, 8m... with a hard six-hour ceiling. Keeping this
// deterministic makes next_attempt_at durable across restarts and prevents a bad tenant/Page from
// hot-looping while still giving transient Graph/DB failures a bounded recovery window.
function retryBackoffMs(attempts) {
  const used = Math.max(1, Math.floor(Number(attempts) || 1));
  const exponent = Math.min(30, used - 1);
  return Math.min(RETRY_MAX_MS, RETRY_BASE_MS * (2 ** exponent));
}

function retryDisposition(attempts, maxAttempts = normalizedMaxAttempts()) {
  const used = Math.max(1, Math.floor(Number(attempts) || 1));
  const limit = normalizedMaxAttempts(maxAttempts);
  if (used >= limit) return { status: 'dead', backoffMs: 0 };
  return { status: 'error', backoffMs: retryBackoffMs(used) };
}

class LeadgenOwnershipError extends Error {
  constructor(message = 'queued Page ownership changed') {
    super(message);
    this.name = 'LeadgenOwnershipError';
  }
}

function connectionMatchesJob(conn, job) {
  if (!conn || !conn.pageToken) return false;
  if (String(conn.tenantId) !== String(job.tenant_id)) return false;
  return !job.connection_id || String(conn.connectionId) === String(job.connection_id);
}

// Claim ONE pending/retryable-error (or stale-processing) job in a short txn, flip it to
// 'processing', and release the lock fast. Returns the persisted post-increment row or null.
async function claimOne(tenantId, maxAttempts = normalizedMaxAttempts()) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const params = [];
    let tClause = '';
    if (tenantId) {
      params.push(tenantId);
      tClause = ` AND j.tenant_id = $${params.length}`;
    }
    const { rows } = await client.query(
      `SELECT j.id, j.tenant_id, j.connection_id, j.platform, j.external_id, j.page_id,
              j.form_id, j.ad_id,
              j.status, j.attempts, j.last_error, j.customer_id,
              (${TOKEN_REAUTHORIZED}) AS token_reauthorized
         FROM anvatrix.ai_inbound_jobs j
        WHERE j.kind = 'leadgen'
          AND (
            (j.status = 'pending' AND j.next_attempt_at <= now())
            OR (j.status = 'error' AND (
              (COALESCE(j.last_error, '') NOT LIKE 'token:%' AND j.next_attempt_at <= now())
              OR (COALESCE(j.last_error, '') LIKE 'token:%' AND ${TOKEN_REAUTHORIZED})
            ))
            OR (j.status = 'processing'
                AND j.updated_at < now() - ${STALE_PROCESSING}
                AND j.next_attempt_at <= now())
          )${tClause}
        ORDER BY j.next_attempt_at ASC
        LIMIT 1
        FOR UPDATE OF j SKIP LOCKED`,
      params,
    );
    if (rows.length === 0) {
      await client.query('ROLLBACK');
      return null;
    }
    const job = rows[0];
    const tokenReauthorized = job.token_reauthorized === true;

    // Heal rows stranded by the old state machine (status='error' with an exhausted budget), and
    // stale final attempts after a worker crash. If the create transaction committed before the
    // crash, customer_sources is the durable idempotency ledger: reconcile to done without another
    // Graph fetch or customer insert. Otherwise this row is terminally dead.
    if (!tokenReauthorized && Number(job.attempts) >= normalizedMaxAttempts(maxAttempts)) {
      const existing = await client.query(
        `SELECT customer_id FROM anvatrix.customer_sources
          WHERE tenant_id = $1 AND source = 'fb_lead_ads' AND source_subtype = $2
          LIMIT 1`,
        [job.tenant_id, job.external_id],
      );
      const customerId = existing.rows.length ? existing.rows[0].customer_id : null;
      const terminalStatus = customerId ? 'done' : 'dead';
      await client.query(
        `UPDATE anvatrix.ai_inbound_jobs
            SET status = $2,
                customer_id = COALESCE($3, customer_id),
                last_error = CASE WHEN $2 = 'done' THEN NULL ELSE last_error END,
                updated_at = now()
          WHERE id = $1`,
        [job.id, terminalStatus, customerId],
      );
      await client.query('COMMIT');
      return {
        ...job,
        status: terminalStatus,
        customer_id: customerId || job.customer_id || null,
        terminal: true,
      };
    }

    const claimed = await client.query(
      `UPDATE anvatrix.ai_inbound_jobs
          SET status = 'processing',
              attempts = CASE WHEN $2::boolean THEN 1 ELSE attempts + 1 END,
              last_error = CASE WHEN $2::boolean THEN NULL ELSE last_error END,
              updated_at = now()
        WHERE id = $1
        RETURNING id, tenant_id, connection_id, platform, external_id, page_id, form_id, ad_id,
                  status, attempts, last_error, customer_id`,
      [job.id, tokenReauthorized],
    );
    await client.query('COMMIT');
    return { ...claimed.rows[0], terminal: false };
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[leadgen] claim failed');
    return null;
  } finally {
    client.release();
  }
}

// Mark a job done/error/dead (short adminPool statement; tenant-safe by id PK).
async function markJob(id, { status, lastError = null, customerId = null, backoffMs = 0 }) {
  await adminPool.query(
    `UPDATE anvatrix.ai_inbound_jobs
        SET status = $2,
            last_error = $3,
            customer_id = COALESCE($4, customer_id),
            next_attempt_at = now() + ($5::int * interval '1 millisecond'),
            updated_at = now()
      WHERE id = $1`,
    [id, status, lastError, customerId, backoffMs],
  );
}

// A code-190 response may arrive after OAuth replaced the token that was used for the
// request. That stale provider attempt must neither expire the replacement credential nor
// leave the job behind the token: reconnect gate. Give the current token generation a fresh
// bounded budget; ownership is re-resolved before the next provider call.
async function retryAfterTokenGenerationChange(id, tenantId, lastError) {
  await adminPool.query(
    `UPDATE anvatrix.ai_inbound_jobs
        SET status = 'pending',
            attempts = 0,
            last_error = $3,
            next_attempt_at = now() + ($4::int * interval '1 millisecond'),
            updated_at = now()
      WHERE id = $1 AND tenant_id = $2 AND status = 'processing'`,
    [id, tenantId, lastError, RETRY_BASE_MS],
  );
}

// Create (or merge) the customer for one fetched lead, inside ONE txn on the sweeper client.
// Returns { customerId, inserted, skipped }. skipped=true → suppressed/at-cap/already-created.
async function createLead(client, {
  tenantId, connectionId, leadgenId, adId, formId, pageId, mapped,
}) {
  await client.query('BEGIN');
  try {
    // pg_trgm is installed in the anvatrix schema. This background transaction does not pass
    // through tenantContext(), so pin the same transaction-local search path before dedupCustomer
    // calls the unqualified similarity() extension function. SET LOCAL is pool/pgBouncer-safe and
    // is automatically discarded by COMMIT/ROLLBACK.
    await client.query('SET LOCAL search_path = anvatrix, public');
    // Serialize a stale-reclaim race for this exact leadgen within the create window.
    await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [`${tenantId}:fblead:${leadgenId}`]);

    // Freeze ownership through the customer/source commit. A Page switch must
    // update this exact row, so FOR SHARE either observes the queued generation
    // or makes the switch wait until this old-tenant lead is durably committed.
    if (!connectionId) throw new LeadgenOwnershipError('queued connection generation missing');
    const ownership = await client.query(
      `SELECT 1
         FROM anvatrix.channel_connections
        WHERE id=$1 AND tenant_id=$2 AND platform='facebook'
          AND external_account_id=$3 AND status IN ('active','token_expired')
        FOR SHARE`,
      [connectionId, tenantId, pageId],
    );
    if (!ownership.rows.length) throw new LeadgenOwnershipError();

    // Durable idempotency for ALL paths (incl. phone-less which has no unique key): if we already
    // wrote a source row for this leadgen, the lead exists — no-op.
    const dup = await client.query(
      `SELECT customer_id FROM anvatrix.customer_sources
        WHERE tenant_id = $1 AND source = 'fb_lead_ads' AND source_subtype = $2 LIMIT 1`,
      [tenantId, leadgenId],
    );
    if (dup.rows.length) {
      await client.query('COMMIT');
      return { customerId: dup.rows[0].customer_id, inserted: false, skipped: true };
    }

    // Suppress-first: a phone that sent STOP must never be re-created as a lead.
    if (mapped.phoneE164 && (await consentManager.isPhoneSuppressed(client, tenantId, mapped.phoneE164))) {
      await client.query('COMMIT');
      logger.info({ tenantId, leadgenId }, '[leadgen] phone suppressed — lead not created');
      return { customerId: null, inserted: false, skipped: true };
    }

    // Plan lead cap (same txn as the insert → the anti-TOCTOU advisory lock holds).
    try {
      await assertLeadCapacity(client, tenantId);
    } catch (e) {
      if (e instanceof PlanLimitError) {
        await client.query('COMMIT');
        logger.info({ tenantId, leadgenId }, '[leadgen] plan lead cap reached — lead not created');
        return { customerId: null, inserted: false, skipped: true };
      }
      throw e;
    }

    // Route → branch + agent (guaranteed non-null agent unless tenant has no users).
    const { branchId, agentId } = await leadRouter.assignLead(client, { tenantId, city: mapped.city, source: 'fb_lead_ads' });

    let customerId;
    let inserted;
    if (mapped.phoneE164) {
      const r = await upsertCustomerByPhone(client, {
        tenantId,
        name: mapped.name,
        phoneE164: mapped.phoneE164,
        phoneType: mapped.phoneType,
        email: mapped.email,
        emailNormalized: mapped.emailNormalized,
        assignedAgentId: agentId,
        branchId,
        consentSource: 'fb_lead_ads',
      });
      customerId = r.customer.id;
      inserted = r.inserted;
    } else {
      // Phone-less FB lead (very common): dedup on email/name, else INSERT directly.
      const match = await dedupCustomer(client, {
        tenantId,
        emailNormalized: mapped.emailNormalized,
        name: mapped.name,
        city: mapped.city,
      });
      if (match && (match.action === 'auto_merge')) {
        customerId = match.customer.id;
        inserted = false;
      } else {
        const ins = await client.query(
          `INSERT INTO anvatrix.customers
             (tenant_id, name, email, email_normalized, city, assigned_agent_id, branch_id,
              lifecycle_stage, consent_source, consent_whatsapp_txn, consent_whatsapp_promo,
              custom_fields, first_contacted_at, last_contacted_at, last_engaged_at)
           VALUES ($1,$2,$3,$4,$5,$6,$7,'lead','fb_lead_ads',FALSE,FALSE,$8::jsonb,now(),now(),now())
           RETURNING id`,
          [tenantId, mapped.name, mapped.email, mapped.emailNormalized, mapped.city,
            agentId, branchId, JSON.stringify(mapped.customFields || {})],
        );
        customerId = ins.rows[0].id;
        inserted = true;
      }
    }

    // Consent: FB form ≠ WhatsApp opt-in → force txn + promo FALSE (DPDP). applyConsent is the single
    // writer (boolean + consent_status + audit). source MUST be 'system' (CHECK), NOT 'fb_lead_ads'.
    // Only on a genuinely-new row (don't regress an existing customer's real consent).
    if (inserted) {
      if (await consentManager.auditReady(client)) {
        await consentManager.applyConsent(client, { tenantId, customerId, channel: 'whatsapp_txn', granted: false, source: 'system' });
        await consentManager.applyConsent(client, { tenantId, customerId, channel: 'whatsapp_promo', granted: false, source: 'system' });
      } else {
        await client.query(
          `UPDATE anvatrix.customers SET consent_whatsapp_txn = FALSE, consent_whatsapp_promo = FALSE, updated_at = now()
            WHERE tenant_id = $1 AND id = $2`,
          [tenantId, customerId],
        );
      }
      // For an email-only / custom-field lead created via upsertCustomerByPhone, persist custom_fields too.
      if (mapped.phoneE164 && mapped.customFields && Object.keys(mapped.customFields).length) {
        await client.query(
          `UPDATE anvatrix.customers
              SET custom_fields = COALESCE(custom_fields, '{}'::jsonb) || $3::jsonb, updated_at = now()
            WHERE tenant_id = $1 AND id = $2`,
          [tenantId, customerId, JSON.stringify(mapped.customFields)],
        );
      }
    }

    // Source attribution (inline recordSource pattern — it's private in routes/customers.js).
    // source_subtype = leadgen_id doubles as the idempotency key probed above.
    await client.query(
      `UPDATE anvatrix.customer_sources SET is_last_touch = FALSE
        WHERE tenant_id = $1 AND customer_id = $2 AND is_last_touch = TRUE`,
      [tenantId, customerId],
    );
    await client.query(
      `INSERT INTO anvatrix.customer_sources
         (tenant_id, customer_id, source, source_subtype, campaign_id, is_first_touch, is_last_touch, captured_at, metadata)
       VALUES ($1, $2, 'fb_lead_ads', $3, $4, $5, TRUE, now(), $6::jsonb)`,
      [tenantId, customerId, leadgenId, adId || null, inserted,
        JSON.stringify({ leadgen_id: leadgenId, form_id: formId || null, ad_id: adId || null, page_id: pageId || null })],
    );

    await client.query('COMMIT');
    return { customerId, inserted, skipped: false, agentId, leadName: mapped.name };
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  }
}

// Req-less agent notification (the sweeper has NO req → notify.js dispatch THROWS by design). Mirrors
// slaSweeper: a durable in-app notifications row + best-effort FCM. Runs POST-commit, fully isolated
// (caller wraps in try/catch) so a notify failure can NEVER affect the already-created lead.
async function notifyAgentBg(tenantId, agentId, customerId, leadName) {
  const title = 'New Facebook lead';
  const body = `${leadName || 'A lead'} aapko assign hua (Facebook Lead Ads)`;
  const deepLink = `anvatrix://customers/${customerId}`;
  await adminPool.query(
    `INSERT INTO anvatrix.notifications
       (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
     VALUES ($1, $2, 'lead.assigned', $3, $4, $5, $6, 'HIGH')`,
    [tenantId, agentId, title, body, deepLink, JSON.stringify({ customer_id: customerId, source: 'fb_lead_ads' })],
  );
  const tk = await adminPool.query(
    `SELECT fcm_token FROM anvatrix.device_tokens WHERE tenant_id = $1 AND user_id = $2 AND is_active = TRUE`,
    [tenantId, agentId],
  );
  const tokens = tk.rows.map((x) => x.fcm_token);
  if (tokens.length) {
    const result = await sendToTokens({
      tokens, title, body,
      data: { type: 'lead.assigned', customer_id: customerId, deep_link: deepLink },
    });
    if (result && result.dead && result.dead.length) {
      await adminPool.query(
        `UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`,
        [result.dead],
      );
    }
  }
}

// Process exactly one job. Returns 'handled' | 'empty' | 'error'.
async function processOne(opts = {}) {
  const maxAttempts = normalizedMaxAttempts();
  const job = await claimOne(opts.tenantId, maxAttempts);
  if (!job) return 'empty';
  if (job.terminal) {
    if (job.status === 'done') realtime.emit(job.tenant_id, 'customers');
    return 'handled';
  }

  try {
    // Resolve the page token (pre-auth, adminPool + cache).
    const conn = await channelConnections.resolveByAccount(
      'facebook', job.page_id, adminPool, { fresh: true },
    );
    if (!conn || !conn.pageToken) {
      await markJob(job.id, { status: 'dead', lastError: 'no active connection / page token for page_id' });
      logger.warn({ pageId: job.page_id, jobId: job.id }, '[leadgen] no page token — dead');
      return 'handled';
    }
    if (!connectionMatchesJob(conn, job)) {
      await markJob(job.id, {
        status: 'dead',
        lastError: 'ownership_changed: queued tenant/connection no longer owns page_id',
      });
      logger.warn(
        {
          pageId: job.page_id,
          jobId: job.id,
          queuedTenantId: job.tenant_id,
          currentTenantId: conn.tenantId,
          queuedConnectionId: job.connection_id,
          currentConnectionId: conn.connectionId,
        },
        '[leadgen] queued Page ownership changed — dead',
      );
      return 'handled';
    }

    // Graph fetch — OUTSIDE any DB txn.
    if (conn.status !== 'active') {
      // A dead credential is an operator-action state, not a provider retry.
      // Hold the job without another Graph call; TOKEN_REAUTHORIZED releases it
      // only after a newer active reconnect updates this same generation.
      await markJob(job.id, {
        status: 'error',
        lastError: 'token: Page connection requires Facebook reconnect',
      });
      return 'handled';
    }

    let lead;
    try {
      lead = await metaGraph.fetchLead(job.external_id, conn.pageToken);
    } catch (e) {
      if (metaGraph.isTokenError(e)) {
        // Fence the status write to the exact tenant, connection row, and encrypted-token
        // generation used by fetchLead. A late response from a pre-reconnect token must not
        // expire the replacement token (or a later tenant's claimed Page row). Block this job
        // in the same transaction, while that connection generation is locked. The job stores a
        // one-way fingerprint of the encrypted envelope (never the token); a reconnect changes
        // that envelope and becomes the durable TOKEN_REAUTHORIZED release signal without relying
        // on transaction timestamps or commit order.
        let expired;
        try {
          expired = await channelConnections.markStatusByAccount(
            'facebook',
            job.page_id,
            'token_expired',
            `leadgen_token_expired:${e.message}`,
            {
              tenantId: job.tenant_id,
              connectionId: conn.connectionId,
              tokenGeneration: conn.tokenGeneration,
              afterUpdate: async (client, lockedConnection) => {
                if (!lockedConnection || !lockedConnection.page_token_enc) {
                  throw new Error('leadgen token fence missing locked credential envelope');
                }
                const blocked = await client.query(
                  `UPDATE anvatrix.ai_inbound_jobs
                      SET status = 'error',
                          last_error = 'token:' || md5($3::text) || ':' || $4,
                          next_attempt_at = now(),
                          updated_at = now()
                    WHERE id = $1 AND tenant_id = $2 AND status = 'processing'`,
                  [job.id, job.tenant_id, lockedConnection.page_token_enc, e.message],
                );
                if (blocked.rowCount !== 1) {
                  throw new Error('leadgen job token fence lost before durable block');
                }
              },
            },
            adminPool,
          );
        } catch (statusError) {
          logger.error(
            { err: statusError.message, tenantId: job.tenant_id, jobId: job.id },
            '[leadgen] failed to persist token-expired status',
          );
          const retry = retryDisposition(job.attempts, maxAttempts);
          await markJob(job.id, {
            ...retry,
            lastError: `token_status_write_failed: ${statusError.message}`,
          });
          return 'error';
        }

        if (!expired || !expired.ok) {
          await retryAfterTokenGenerationChange(
            job.id,
            job.tenant_id,
            'token_generation_changed: retrying with the current Page credential',
          );
          logger.info(
            { tenantId: job.tenant_id, jobId: job.id, pageId: job.page_id },
            '[leadgen] ignored code-190 from a stale Page token generation',
          );
          return 'error';
        }
        // Token death requires user action, so leave the job durably blocked as error. claimOne
        // only releases it after a newer active connection proves that OAuth reconnect completed;
        // until then it cannot consume attempts or hammer Graph.
        logger.warn({ tenantId: job.tenant_id, jobId: job.id }, '[leadgen] page token expired/revoked');
        return 'handled';
      }
      const retry = retryDisposition(job.attempts, maxAttempts);
      await markJob(job.id, { ...retry, lastError: e.message });
      return 'error';
    }

    const mapped = mapLeadFields(lead.fieldData);
    const client = await adminPool.connect();
    let result;
    try {
      result = await createLead(client, {
        tenantId: job.tenant_id,
        connectionId: conn.connectionId,
        leadgenId: job.external_id,
        adId: lead.adId || job.ad_id,
        formId: lead.formId || job.form_id,
        pageId: job.page_id,
        mapped,
      });
    } finally {
      client.release();
    }

    await markJob(job.id, { status: 'done', customerId: result.customerId, lastError: result.skipped ? 'skipped (suppressed/at-cap/dup)' : null });

    // Post-commit side effects (isolated — never affect the committed lead):
    if (result.customerId && !result.skipped) {
      // Ping the Lead inbox + Pipeline so the new lead appears live (matches the WA path).
      realtime.emit(job.tenant_id, 'customers');
      // Notify the assigned agent (in-app + FCM). Soft: a failure here is logged, not fatal.
      if (result.inserted && result.agentId) {
        await notifyAgentBg(job.tenant_id, result.agentId, result.customerId, result.leadName)
          .catch((e) => logger.warn({ err: e.message }, '[leadgen] agent notify failed (soft)'));
      }
    }
    return 'handled';
  } catch (e) {
    if (e instanceof LeadgenOwnershipError) {
      await markJob(job.id, {
        status: 'dead',
        lastError: `ownership_changed: ${e.message}`,
      }).catch(() => {});
      logger.warn({ jobId: job.id, pageId: job.page_id }, '[leadgen] ownership changed before create — dead');
      return 'handled';
    }
    const retry = retryDisposition(job.attempts, maxAttempts);
    await markJob(job.id, { ...retry, lastError: e.message }).catch(() => {});
    logger.error({ err: e.message, jobId: job.id }, '[leadgen] processOne failed');
    return 'error';
  }
}

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let processed = 0;
  try {
    if (!(await tableReady())) {
      if (!readinessWarningLogged) {
        logger.error('[leadgen] AI inbound queue migration missing; sweeper paused');
        readinessWarningLogged = true;
      }
      return 0;
    }
    readinessWarningLogged = false;
    const batch = cfg().batchLimit || 25;
    for (let i = 0; i < batch; i += 1) {
      // eslint-disable-next-line no-await-in-loop
      const outcome = await processOne(opts);
      if (outcome === 'empty') break;
      if (outcome === 'handled') processed += 1;
    }
  } finally {
    running = false;
  }
  return processed;
}

function start() {
  if (timer || cfg().sweeperEnabled === false) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[leadgen] tick crash'));
    active.finally(() => { active = null; });
  }, cfg().sweepIntervalMs || 20000);
  timer.unref();
  logger.info({ everyMs: cfg().sweepIntervalMs || 20000 }, '[leadgen] sweeper started');
}

async function stop() {
  if (timer) {
    clearInterval(timer);
    timer = null;
  }
  const inFlight = active;
  if (inFlight) {
    try { await inFlight; } catch { /* logged in interval .catch */ }
  }
  running = false;
}

module.exports = {
  tableReady,
  tick,
  processOne,
  claimOne,
  createLead,
  retryBackoffMs,
  retryDisposition,
  retryAfterTokenGenerationChange,
  connectionMatchesJob,
  LeadgenOwnershipError,
  start,
  stop,
};
