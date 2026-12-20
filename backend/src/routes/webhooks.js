'use strict';
// ============================================================================
// Public BSP webhooks (§7.6, Day 71) — mounted at /v1/webhooks. NO JWT/tenantContext:
// the provider can't send an Anvatrix token, so each request is secured by a per-tenant
// HMAC over the RAW body (req.rawBody, captured globally in server.js). The tenant is named
// in the URL path. Mirrors the Razorpay webhook pattern (routes/billing.js).
// ============================================================================
const express = require('express');
const { Webhook } = require('svix');
const { withTenant, adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const emailSuppression = require('../services/emailSuppression');
const {
  verifyMetaSignature,
  pendingEmbeddedSignupVerifierMatches,
  getTenantCloudWebhookConfig,
  parseInbound,
  parseTemplateStatusEvents,
  parseStatuses,
} = require('../services/whatsapp');
const { templateTableReady, applyTemplateEvent } = require('../services/whatsappTemplates');
const {
  broadcastOutcomeColumnsReady,
  applyBroadcastDeliveryStatus,
  refreshJobOutcomeCounters,
} = require('../services/whatsappBroadcasts');
const { normalizePhone } = require('../services/normalize');
const { upsertCustomerByPhone } = require('../services/dedup');
const leadRouter = require('../services/leadRouter');
const { assertLeadCapacity, PlanLimitError } = require('../services/planLimits');
const { sendToTokens } = require('../firebase');
const realtime = require('../services/realtime');
const consentManager = require('../services/consentManager');
const aiAgents = require('../services/aiAgents');
const aiReplyGuards = require('../services/aiReplyGuards');
const { applyMetaAccountSignals } = require('../services/whatsappAccountSignals');
// Inbound types an AI agent may answer. Reactions, number-change notices and unsupported payloads
// are logged but never replied to (and never re-open the service window for the bot).
const AI_REPLY_TYPES = new Set(['text', 'button', 'interactive', 'image', 'video', 'document', 'audio', 'sticker', 'location', 'contacts', 'request_welcome']);
const aiReplySweeper = require('../jobs/aiReplySweeper');

const router = express.Router();
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

async function applyWhatsAppWebhookPayload(tenantId, payload) {
  // 26-Sep-2026: Meta warned, then restricted, a tenant's number for spam, and nothing in the CRM
  // noticed. An account_update that flags, restricts or disables the account now switches the
  // tenant's WhatsApp AI replies off (the webhook field must be subscribed in the Meta App). It runs
  // first, and throws only when the pause itself failed, so Meta redelivers rather than losing it.
  await applyMetaAccountSignals(tenantId, payload);
  const templateEvents = parseTemplateStatusEvents(payload);
  const messages = parseInbound(payload);
  const statuses = parseStatuses(payload);
  // Day 76: a status-only payload (delivery/read receipts) has empty template + message arrays.
  if (!templateEvents.length && !messages.length && !statuses.length) {
    return { ok: true, templates: 0, logged: 0, status_updates: 0 };
  }

  // Day 79: reject over-large payloads before opening a tenant-scoped DB transaction.
  const itemCount = templateEvents.length + messages.length + statuses.length;
  if (itemCount > config.bsp.maxWebhookItems) {
    const err = new Error('payload_too_large');
    err.status = 413;
    err.payload = { error: 'payload_too_large', max: config.bsp.maxWebhookItems };
    err.itemCount = itemCount;
    throw err;
  }

  let applied = 0;
  let logged = 0;
  let updated = 0;
  // Leads this batch created → their agents are notified once the transaction has committed.
  const newLeads = [];
  await withTenant({ tenantId }, async (client) => {
    // One readiness probe per webhook batch. Before the additive outcome migration this is a
    // deliberate no-op; customer_communications remains the legacy source of delivery state.
    const broadcastOutcomesReady = statuses.length
      ? await broadcastOutcomeColumnsReady(client)
      : false;
    const touchedBroadcastJobs = new Set();
    if (templateEvents.length && (await templateTableReady(client))) {
      for (const ev of templateEvents) {
        // eslint-disable-next-line no-await-in-loop
        if (await applyTemplateEvent(client, tenantId, ev)) applied += 1;
      }
    }
    for (const msg of messages) {
      // eslint-disable-next-line no-await-in-loop
      if (await logInbound(client, tenantId, msg, newLeads)) logged += 1;
    }
    for (const st of statuses) {
      // eslint-disable-next-line no-await-in-loop
      const communicationUpdated = await applyStatuses(client, tenantId, st);
      // eslint-disable-next-line no-await-in-loop
      const broadcastUpdated = await applyBroadcastDeliveryStatus(client, tenantId, st, {
        ready: broadcastOutcomesReady,
        refreshCounters: false,
        touchedJobIds: touchedBroadcastJobs,
      });
      if (communicationUpdated || broadcastUpdated) updated += 1;
    }
    for (const jobId of touchedBroadcastJobs) {
      // eslint-disable-next-line no-await-in-loop
      await refreshJobOutcomeCounters(client, tenantId, jobId);
    }
  });

  // Real-time: an inbound message may have created/updated a lead → ping the Lead inbox + Pipeline.
  if (logged > 0) realtime.emit(tenantId, 'customers');
  // New WhatsApp leads → tell the assigned agent, exactly like the Facebook / website-form / webhook
  // sources. Isolated: the lead is already committed, and a non-2xx here would make Meta redeliver.
  for (const lead of newLeads) {
    // eslint-disable-next-line no-await-in-loop
    await notifyAgentBg(tenantId, lead.agentId, lead.customerId, lead.leadName)
      .catch((e) => logger.warn({ err: e.message, tenantId }, '[wa-webhook] new-lead agent notification failed (lead still created)'));
  }
  // AI agents: the job rows are committed now → drain immediately instead of waiting for the interval.
  if (aiEnqueued.delete(tenantId)) aiReplySweeper.kick();
  // A delivery receipt that says the ACCOUNT is blocked (368 restricted, 131031 locked, 131048 spam
  // rate limit, 131064 messaging limit) stops the WhatsApp bot too, not just that one message - when
  // the receipt is about this tenant's own number (a WABA can hold other numbers).
  const blockedIn = statuses.filter((st) => (st.errors || []).some((e) => e && aiReplyGuards.isAccountBlockCode(e.code)));
  if (blockedIn.length) {
    const cfg = await getTenantCloudWebhookConfig(tenantId).catch(() => null);
    const own = cfg && cfg.phoneNumberId ? String(cfg.phoneNumberId) : null;
    const st = blockedIn.find((s) => !own || !s.phoneNumberId || s.phoneNumberId === own);
    if (st) {
      const blocked = st.errors.find((e) => e && aiReplyGuards.isAccountBlockCode(e.code));
      await aiAgents.pauseWhatsAppReplies(tenantId, {
        reason: `Meta delivery error ${blocked.code}`,
        detail: String(blocked.title || blocked.message || '').slice(0, 160) || null,
      });
    } else {
      logger.warn({ tenantId }, '[wa-webhook] account-level delivery error on another number of the WABA - ignored');
    }
  }

  return { ok: true, templates: applied, logged, status_updates: updated };
}

// (Day 92: the POST /whatsapp/360dialog/:tenantId route was removed — Meta Cloud API is the
// only provider now, per docs/WHATSAPP-PROVIDER-DECISION.md. Inbound messages + delivery/read
// receipts arrive via the /whatsapp/cloud/:tenantId routes below, which reuse the shared
// applyWhatsAppWebhookPayload() above.)

// GET /v1/webhooks/whatsapp/cloud/:tenantId
// Meta Cloud API webhook verification challenge. Meta calls this once when the callback URL is
// added in the Meta App dashboard. The verify token is tenant-specific and encrypted at rest.
router.get('/whatsapp/cloud/:tenantId', async (req, res) => {
  const { tenantId } = req.params;
  if (!UUID_RE.test(tenantId)) return res.status(400).json({ error: 'invalid_tenant' });
  const mode = req.query['hub.mode'];
  const token = req.query['hub.verify_token'];
  const challenge = req.query['hub.challenge'];
  let cfg;
  try {
    cfg = await getTenantCloudWebhookConfig(tenantId);
  } catch (e) {
    logger.error({ err: e.message, tenantId }, '[wa-cloud-webhook] config lookup failed');
    return res.status(500).json({ error: 'config_error' });
  }
  const pendingTokenMatches = pendingEmbeddedSignupVerifierMatches(tenantId, token);
  if ((!cfg || !cfg.verifyToken) && !pendingTokenMatches) {
    return res.status(404).json({ error: 'not_configured' });
  }

  const tokenMatches = token === (cfg && cfg.verifyToken) || pendingTokenMatches;
  if (mode === 'subscribe' && tokenMatches && challenge != null) {
    return res.status(200).type('text/plain').send(String(challenge));
  }
  return res.status(403).json({ error: 'invalid_verify_token' });
});

// POST /v1/webhooks/whatsapp/cloud/:tenantId
// Meta Cloud API inbound messages, template status events, and delivery/read receipts. The payload
// shape is the same Cloud API shape already parsed by parseInbound/parseStatuses; only the signature
// mechanism differs from 360Dialog.
router.post('/whatsapp/cloud/:tenantId', async (req, res) => {
  const { tenantId } = req.params;
  if (!UUID_RE.test(tenantId)) return res.status(400).json({ error: 'invalid_tenant' });
  let cfg;
  try {
    cfg = await getTenantCloudWebhookConfig(tenantId);
  } catch (e) {
    logger.error({ err: e.message, tenantId }, '[wa-cloud-webhook] config lookup failed');
    return res.status(500).json({ error: 'config_error' });
  }
  if (!cfg || !cfg.appSecret) return res.status(404).json({ error: 'not_configured' });

  const signature = req.get('X-Hub-Signature-256') || req.get('x-hub-signature-256');
  if (!verifyMetaSignature(req.rawBody, signature, cfg.appSecret)) {
    return res.status(401).json({ error: 'invalid_signature' });
  }

  try {
    return res.json(await applyWhatsAppWebhookPayload(tenantId, req.body));
  } catch (e) {
    if (e.status === 413) {
      logger.warn({ tenantId, itemCount: e.itemCount, max: config.bsp.maxWebhookItems }, '[wa-cloud-webhook] payload exceeds item cap - rejected');
      return res.status(413).json(e.payload);
    }
    logger.error({ err: e.message, tenantId }, '[wa-cloud-webhook] webhook apply failed');
    return res.status(500).json({ error: 'apply_failed' });
  }
});

// Log ONE inbound message -> customer_communications, matched to an existing customer by phone
// when possible. Best-effort dedup on the provider message id. A lead this call creates is pushed
// onto `newLeads` (when given) so the caller can notify its agent after the commit.
async function logInbound(client, tenantId, msg, newLeads = null) {
  if (msg.messageId) {
    // Serialize concurrent retries of the SAME message BEFORE the dedup probe — the partitioned
    // table can't carry a UNIQUE on external_id (it omits the partition key), so a txn-scoped
    // advisory lock closes the probe-then-insert race: two simultaneous deliveries log exactly once.
    await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1, 0))', [`${tenantId}:${msg.messageId}`]);
    const dup = await client.query(
      // created_at lower bound BOUNDS THE SCAN (ix_cc_tenant_external omits created_at). NOTE: only the
      // DEFAULT partition exists today — real partition pruning starts once monthly partitions are
      // created (dormant-by-design pre-launch; see docs/QUERY-PERF-D203.md §partitions);
      // webhook retries arrive within minutes-to-hours, so 35d is safe. [Day 76 partition-prune]
      `SELECT 1 FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND external_id = $2 AND created_at >= now() - INTERVAL '35 days' LIMIT 1`,
      [tenantId, msg.messageId],
    );
    if (dup.rows.length) return false; // already logged this delivery
  }

  // Match the sender's number to an existing customer (RLS scopes this to the tenant).
  let customerId = null;
  const norm = msg.from ? normalizePhone(`+${String(msg.from).replace(/^\+/, '')}`) : null;
  if (norm && norm.e164) {
    const cust = await client.query(
      `SELECT id FROM anvatrix.customers
         WHERE tenant_id = $1 AND phone_e164 = $2 AND deleted_at IS NULL
         ORDER BY created_at ASC LIMIT 1`,
      [tenantId, norm.e164],
    );
    if (cust.rows.length) customerId = cust.rows[0].id;
  }

  // Day 75: unknown number → auto-create a lead (source 'whatsapp_inbound'; consent_whatsapp_txn
  // defaults TRUE = the implied 24h service window). Respect the plan's lead cap — at cap we still
  // LOG the message (customer_id stays null) and skip the create (captured once there's room).
  // Day-78 D3: suppress-first, create-never — a phone that previously sent STOP must NOT be
  // re-created as a lead (the suppression survives soft-delete + re-import). Honor it before create.
  // 14-Sep-2026: the new lead is ROUTED like every other inbound source (Facebook Lead Ads, website
  // form, lead webhook, Google Sheets) — services/leadRouter picks the branch + agent. WhatsApp
  // carries no city, so the branch is the Default Lead Branch setting, else Head Office.
  if (!customerId && norm && norm.e164
      && !(await consentManager.isPhoneSuppressed(client, tenantId, norm.e164))) {
    try {
      await assertLeadCapacity(client, tenantId);
      const name = (msg.profileName && msg.profileName.trim()) || `WA +${norm.e164.slice(-4)}`;
      const { branchId, agentId } = await leadRouter.assignLead(client, { tenantId, city: null, source: 'whatsapp_inbound' });
      const { customer, inserted } = await upsertCustomerByPhone(client, {
        tenantId,
        name,
        phoneE164: norm.e164,
        phoneType: norm.type,
        assignedAgentId: agentId,
        branchId,
        consentSource: 'whatsapp_inbound',
      });
      customerId = customer.id;
      // Lead-source attribution — ONLY for a genuinely NEW lead. On a concurrent ON-CONFLICT
      // loser (inserted=false) the winner already wrote the source row; writing again would
      // corrupt the first/last-touch history. A brand-new lead has no prior source rows, so this
      // single first+last-touch INSERT is sufficient (no prior-last_touch clear needed).
      if (inserted) {
        await client.query(
          `INSERT INTO anvatrix.customer_sources
             (tenant_id, customer_id, source, is_first_touch, is_last_touch, captured_at)
           VALUES ($1, $2, 'whatsapp_inbound', TRUE, TRUE, now())`,
          [tenantId, customerId],
        );
        // Only the winner notifies (a concurrent loser is inserted=false), so an agent hears once.
        if (newLeads && customer.assigned_agent_id) {
          newLeads.push({ agentId: customer.assigned_agent_id, customerId, leadName: customer.name });
        }
      }
    } catch (e) {
      if (!(e instanceof PlanLimitError)) throw e;
      // The message is still logged and still queued for the agent — but with no customer row the
      // agent cannot answer it, so this must be loud enough to find. See the 'no_customer' skip.
      logger.warn({ tenantId, phone: norm.e164 }, '[wa-webhook] inbound lead NOT created — plan lead cap reached (message logged; AI cannot answer this number)');
    }
  }

  const inserted = await client.query(
    `INSERT INTO anvatrix.customer_communications
       (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
     VALUES ($1, $2, 'whatsapp', 'inbound', 'received', $3, $4, $5)
     RETURNING id`,
    [
      tenantId,
      customerId,
      msg.text != null ? msg.text : (msg.readableText || null),
      msg.messageId,
      JSON.stringify({ from: msg.from, type: msg.type, timestamp: msg.timestamp }),
    ],
  );
  const inboundCommId = inserted.rows[0] ? inserted.rows[0].id : null;

  // Day-78 T3: STOP keyword → full WhatsApp opt-out (promo + txn; do_not_contact untouched).
  // Runs AFTER the message INSERT (the STOP itself is a legitimate logged inbound) and inside this
  // advisory-lock scope — a webhook retry returns early at the dedup probe (L107), so the opt-out +
  // audit are written exactly once. SAVEPOINT-isolated: a consent/audit failure (e.g. a not-yet-run
  // migration) must NEVER roll back the message log or the whole withTenant batch (→ retry storm).
  // msg.text is NULL for a tapped quick reply — the label lands in readableText, and Meta's own
  // marketing opt-out button ("Stop promotions") is exactly that shape. Recorded HERE, in the
  // webhook, so it works whether or not the tenant runs an AI agent (see aiAgents.detectStopOptOut).
  if (norm && norm.e164
      && aiAgents.detectStopOptOut(msg.type, msg.text != null ? msg.text : msg.readableText)) {
    try {
      await client.query('SAVEPOINT wa_stop');
      await consentManager.applyStopOptOut(client, {
        tenantId,
        customerId,
        phoneE164: norm && norm.e164 ? norm.e164 : null,
        externalId: msg.messageId,
      });
      await client.query('RELEASE SAVEPOINT wa_stop');
    } catch (e) {
      try { await client.query('ROLLBACK TO SAVEPOINT wa_stop'); } catch (_) { /* txn already gone */ }
      logger.warn({ err: e.message, tenantId }, '[wa-webhook] STOP opt-out failed (message still logged)');
    }
  }

  // 22-Aug-2026 — AI agents: enqueue ONE durable reply job per inbound message (UNIQUE on the wamid,
  // so a redelivery is a no-op). Decided + drained out-of-band by jobs/aiReplySweeper.js; NEVER call
  // an LLM or Meta here. SAVEPOINT-isolated so a queue hiccup can never fail the message log. Runs
  // AFTER the STOP block so an opt-out message is never answered; skipped when no enabled agent is
  // bound to WhatsApp, when the number is unknown (customer_id NULL) or when the text was STOP.
  // No customerId gate: a message we cannot attribute to a lead (plan cap reached, unparseable
  // number) still gets a job, so it shows up in Activity with a reason instead of vanishing.
  if (config.ai.enabled && msg.messageId && norm && norm.e164
      && !aiAgents.detectStopInbound(msg.type, msg.text != null ? msg.text : msg.readableText)
      && AI_REPLY_TYPES.has(String(msg.type || ''))) {
    try {
      await client.query('SAVEPOINT wa_ai');
      // to_regclass returns NULL for a missing table and can never abort a transaction, so it is
      // safe to ask first. resolveAgent's SELECT is not — it runs INSIDE the savepoint, and its
      // error must reach the rollback below instead of being swallowed.
      const agent = (await aiAgents.tablesReady(client))
        ? await aiAgents.resolveAgent(tenantId, 'whatsapp', null, { db: client })
        : null;
      if (agent) {
        await client.query(
          `INSERT INTO anvatrix.ai_reply_jobs
             (tenant_id, channel, thread_key, external_message_id, customer_id, inbound_comm_id, inbound_type, inbound_text, inbound_at, agent_id, next_attempt_at)
           VALUES ($1, 'whatsapp', $2, $3, $4, $5, $6, $7, $8, $9, now() + ($10::int * INTERVAL '1 millisecond'))
           ON CONFLICT (tenant_id, channel, external_message_id) DO NOTHING`,
          [tenantId, norm.e164, msg.messageId, customerId, inboundCommId, msg.type || 'unknown',
            (msg.text != null ? msg.text : msg.readableText) || null,
            msg.timestamp && /^\d+$/.test(String(msg.timestamp)) ? new Date(Number(msg.timestamp) * 1000) : new Date(), agent.id,
            // 26-Sep-2026: wait out the burst window, so a customer who sends three quick messages
            // gets ONE answer from the newest job (aiReplySweeper merges the older ones into it).
            Math.max(config.ai.enqueueDelayMs, config.ai.burstWindowMs)],
        );
        aiEnqueued.add(tenantId);
      }
      await client.query('RELEASE SAVEPOINT wa_ai');
    } catch (e) {
      try {
        await client.query('ROLLBACK TO SAVEPOINT wa_ai');
        await client.query('RELEASE SAVEPOINT wa_ai');
      } catch (_) { /* txn already gone */ }
      logger.warn({ err: e.message, tenantId }, '[wa-webhook] AI reply enqueue failed (message still logged)');
    }
  }
  return true;
}

// Tenants that enqueued an AI job in the current batch → woken post-commit (see applyWhatsAppWebhookPayload).
const aiEnqueued = new Set();

// Req-less agent notification for a NEW WhatsApp lead (post-commit, isolated — mirrors
// leadWebhooks.notifyAgentBg, WhatsApp copy).
async function notifyAgentBg(tenantId, agentId, customerId, leadName) {
  const title = 'New WhatsApp lead';
  const body = `${leadName || 'A lead'} messaged on WhatsApp and is now assigned to you`;
  const deepLink = `anvatrix://customers/${customerId}`;
  await adminPool.query(
    `INSERT INTO anvatrix.notifications
       (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
     VALUES ($1, $2, 'lead.assigned', $3, $4, $5, $6, 'HIGH')`,
    [tenantId, agentId, title, body, deepLink, JSON.stringify({ customer_id: customerId, source: 'whatsapp_inbound' })],
  );
  const tk = await adminPool.query(
    `SELECT fcm_token FROM anvatrix.device_tokens WHERE tenant_id = $1 AND user_id = $2 AND is_active = TRUE`,
    [tenantId, agentId],
  );
  const tokens = tk.rows.map((x) => x.fcm_token);
  if (tokens.length) {
    const r = await sendToTokens({ tokens, title, body, data: { type: 'lead.assigned', customer_id: customerId, deep_link: deepLink } });
    if (r && r.dead && r.dead.length) {
      await adminPool.query(`UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`, [r.dead]);
    }
  }
}

// Apply ONE delivery/read receipt → advance the matching OUTBOUND row's status (matched by wamid =
// external_id). The guard is a single MONOTONIC SQL CASE (atomic, no TOCTOU): only sent<delivered<read
// may advance; an incoming 'failed' lands ONLY on a not-yet-delivered row (queued/sent) so a late
// 'failed' can never regress a Meta-confirmed 'delivered'/'read', and an out-of-order 'delivered'
// after 'read' matches 0 rows. direction='outbound' keeps a (pathological) shared wamid from
// clobbering an inbound 'received' row. created_at bound limits the scan (partition pruning only
// once monthly partitions exist — today only DEFAULT does). Unknown statuses are
// skipped. rowCount 0 is NORMAL (out-of-order/duplicate receipt, a never-logged send, or > window)
// → not an error. Idempotent by construction, so no advisory lock is needed. [Day 76]
const RECEIPT_STATUSES = new Set(['sent', 'delivered', 'read', 'failed']);
async function applyStatuses(client, tenantId, st) {
  if (!st || !st.messageId || !RECEIPT_STATUSES.has(st.status)) return false;
  const patch = JSON.stringify({
    status_at: st.timestamp || null,
    ...(st.errors ? { errors: st.errors } : {}),
  });
  const r = await client.query(
    `UPDATE anvatrix.customer_communications
        SET status = $3::anvatrix.comm_status,
            metadata = COALESCE(metadata, '{}'::jsonb) || $4::jsonb
      WHERE tenant_id = $1 AND external_id = $2 AND direction = 'outbound'
        -- wider than the 35d inbound-dedup bound: a 'read' can arrive weeks after a template send.
        AND created_at >= now() - INTERVAL '95 days'
        AND (CASE status WHEN 'queued' THEN 0 WHEN 'sent' THEN 1
                         WHEN 'delivered' THEN 2 WHEN 'read' THEN 3 ELSE 99 END)
          < (CASE $3::text WHEN 'sent' THEN 1 WHEN 'delivered' THEN 2
                           WHEN 'read' THEN 3 WHEN 'failed' THEN 2 ELSE 99 END)`,
    [tenantId, st.messageId, st.status, patch],
  );
  return r.rowCount > 0;
}

// ============================================================================
// Resend email-event webhook (Day 106 · T5) — bounce/complaint → suppression.
// ============================================================================

// Map a verified Resend event to { type, recipient, resendEmailId, suppressKind }. Only a
// PERMANENT (hard) bounce suppresses ALL mail; a complaint suppresses MARKETING only; everything
// else (delivered/opened/clicked/SOFT-bounce/…) is recorded for idempotency but suppresses nothing —
// a soft/transient bounce or a mis-classified event must NEVER lock a real user out of their OTP.
// Pure + exported for unit testing the classification without a live webhook.
function classifyResendEvent(evt) {
  const type = (evt && evt.type) || 'unknown';
  const data = (evt && evt.data) || {};
  const recipient = Array.isArray(data.to) ? data.to[0] : (data.to || data.email || null);
  const resendEmailId = data.email_id || data.id || null;
  let suppressKind = null;
  if (type === 'email.bounced') {
    const bt = String((data.bounce && (data.bounce.type || data.bounce.subType)) || '');
    if (/permanent|hard/i.test(bt)) suppressKind = 'hard_bounce';
  } else if (type === 'email.complained') {
    suppressKind = 'complaint';
  }
  return { type, recipient, resendEmailId, suppressKind };
}

// POST /v1/webhooks/resend — Resend email events (svix-signed). PLATFORM-LEVEL: one Resend account,
// not per-tenant, so NO :tenantId in the path. Verified with the svix library over the RAW body using
// RESEND_WEBHOOK_SECRET — NOT the per-tenant HMAC scheme the WhatsApp/Razorpay webhooks use. A
// bounce/complaint → email_suppression so mail.send() stops mailing a dead/abusive address. The whole
// unit of work is ONE adminPool txn gated on the unique svix_id, so a redelivery is a no-op.
router.post('/resend', async (req, res) => {
  const secret = config.email.webhookSecret;
  if (!secret) {
    // Missing secret must 503 (NOT 4xx) so Resend keeps retrying once it's set — a 4xx is treated as
    // permanent and would silently drop every bounce/complaint. Mirrors the Razorpay webhook.
    logger.error('[resend-webhook] RESEND_WEBHOOK_SECRET unset — returning 503 so Resend retries (events not dropped)');
    return res.status(503).json({ error: 'webhook_not_configured' });
  }
  let evt;
  try {
    // svix.verify accepts the raw Buffer (req.rawBody, captured globally in server.js) + the 3 svix
    // headers. It throws on a bad/missing/replayed signature.
    evt = new Webhook(secret).verify(req.rawBody, {
      'svix-id': req.get('svix-id'),
      'svix-timestamp': req.get('svix-timestamp'),
      'svix-signature': req.get('svix-signature'),
    });
  } catch (e) {
    return res.status(400).json({ error: 'invalid_signature' });
  }

  const svixId = req.get('svix-id');
  const { type, recipient, resendEmailId, suppressKind } = classifyResendEvent(evt);
  const normRecipient = recipient ? emailSuppression.normEmail(recipient) : null;

  let client;
  try {
    client = await adminPool.connect();
    await client.query('BEGIN');
    // The unique svix_id makes the WHOLE unit of work idempotent: a redelivery inserts 0 rows → we
    // COMMIT and ack WITHOUT re-applying the suppression side effect.
    const ins = await client.query(
      `INSERT INTO anvatrix.email_events (svix_id, event_type, resend_email_id, recipient, payload)
         VALUES ($1, $2, $3, $4, $5::jsonb) ON CONFLICT (svix_id) DO NOTHING RETURNING svix_id`,
      [svixId || `noid:${resendEmailId || ''}:${type}`, type, resendEmailId, normRecipient, JSON.stringify(evt)],
    );
    if (ins.rowCount === 0) {
      await client.query('COMMIT');
      return res.json({ ok: true, duplicate: true });
    }
    if (suppressKind && normRecipient) {
      await emailSuppression.record(client, {
        email: normRecipient, kind: suppressKind, reason: type, resendEmailId,
      });
    }
    await client.query('COMMIT');
  } catch (e) {
    if (client) { try { await client.query('ROLLBACK'); } catch (_) { /* txn already gone */ } }
    // 42P01 = tables not created yet (owner hasn't run migrate-resend-suppression.sql). ACK 200 so
    // Resend doesn't retry-storm for ~72h then disable the endpoint — mirrors the drip-sweeper
    // self-skip. Any OTHER error → 503 so a transient DB blip is retried (a lost bounce would keep
    // mailing a dead address forever).
    if (e.code === '42P01') {
      logger.warn('[resend-webhook] email_* tables missing — run migrate-resend-suppression.sql; acking to avoid a retry storm');
      return res.json({ ok: true, skipped: 'migration_pending' });
    }
    logger.error({ err: e.message, svixId }, '[resend-webhook] handler failed — 503 for retry');
    return res.status(503).json({ error: 'handler_failed' });
  } finally {
    if (client) client.release();
  }
  return res.json({ ok: true, type, suppressed: !!(suppressKind && normRecipient) });
});

module.exports = router;
// Exposed for tests (the STOP/SAVEPOINT/ordering invariants live here, not in applyStopOptOut).
// server.js still mounts the router itself (app.use('/v1/webhooks', require('./routes/webhooks'))).
module.exports.logInbound = logInbound;
module.exports.notifyAgentBg = notifyAgentBg; // 14-Sep-2026 — new WhatsApp lead → its agent (unit test)
module.exports.classifyResendEvent = classifyResendEvent; // Day 106 — pure event classifier (unit test)
