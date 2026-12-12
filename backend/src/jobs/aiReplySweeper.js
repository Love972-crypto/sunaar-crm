'use strict';
// ============================================================================
// AI reply sweeper (owner ask 22-Aug-2026). Drains anvatrix.ai_reply_jobs — one job per inbound
// provider message, enqueued inside the inbound-log transaction by routes/webhooks.js (WhatsApp)
// and jobs/socialEventSweeper.js (Facebook / Instagram DMs) — and answers with the bound agent.
//
// Per job (never inside the webhook transaction):
//   claim (SKIP LOCKED, lease) → resolve agent → conversation state (ai | human | paused), human
//   takeover + loop guards → STOP / handoff keywords → compliance gate (WhatsApp: consentGate +
//   canSendWhatsApp service-reply mode) → budget → typing indicator → LLM (outside any txn) →
//   'sending' fence → provider send → log outbound row + cost + usage + conversation update → done.
// Failures back off (1m, 2m, 4m …) and dead-letter at AI_MAX_ATTEMPTS; auth / quota / model
// errors dead-letter immediately and surface on the agent (last_error) so the admin sees them.
// A job found stale in 'sending' is dead-lettered as send_interrupted_uncertain — never resent.
// ============================================================================
const { adminPool, withTenant } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const bsp = require('../services/bspClient');
const { getTenantCommsConfig } = require('../services/whatsapp');
const { canSendWhatsApp } = require('../services/whatsappPolicy');
const { consentGate } = require('../services/parentalConsent');
const { recordCost } = require('../services/messagingCosts');
const realtime = require('../services/realtime');
const aiAgents = require('../services/aiAgents');
const aiKnowledge = require('../services/aiKnowledge');
const aiActions = require('../services/aiActions');
const aiReplyGuards = require('../services/aiReplyGuards');
const { LlmError } = require('../services/llm');

let timer = null;
let running = false;
let active = null;
let kickTimer = null;
let socialRuntime = null; // installed by services/aiSocialReply.js when the social runtime exists

function setSocialRuntime(fn) { socialRuntime = fn; }

const DEAD_CODES = new Set(['auth', 'quota', 'model_not_found', 'bad_request', 'unsupported', 'network_disabled_in_test', 'llm_url_must_be_https', 'llm_private_address_blocked', 'llm_resolves_to_private_address', 'llm_invalid_url']);

function backoffMs(attempts) {
  return Math.min(60 * 60 * 1000, 60 * 1000 * 2 ** Math.max(0, attempts - 1));
}

// ---- claim ------------------------------------------------------------------------------------
// `force` (tests only — tenantId required): claim a tenant's pending jobs even before next_attempt_at.
async function claimOne(tenantId, { force = false } = {}) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const params = [config.ai.leaseMs];
    let tClause = '';
    if (tenantId) { params.push(tenantId); tClause = ` AND j.tenant_id = $${params.length}`; }
    const due = force && tenantId && config.isTest ? 'TRUE' : 'j.next_attempt_at <= now()';
    const { rows } = await client.query(
      `SELECT j.* FROM anvatrix.ai_reply_jobs j
        WHERE (
          (j.status IN ('pending','error') AND ${due})
          OR (j.status IN ('processing','sending') AND j.updated_at < now() - ($1::int * INTERVAL '1 millisecond'))
        )${tClause}
        ORDER BY j.next_attempt_at ASC
        LIMIT 1
        FOR UPDATE OF j SKIP LOCKED`,
      params,
    );
    if (!rows.length) { await client.query('ROLLBACK'); return null; }
    const job = rows[0];
    if (job.status === 'sending') {
      // The process died between the provider send and the ledger write — the reply may or may not
      // have gone out. Never resend; surface it for the admin instead.
      await client.query(
        `UPDATE anvatrix.ai_reply_jobs SET status = 'dead', last_error = 'send_interrupted_uncertain', updated_at = now() WHERE id = $1`,
        [job.id],
      );
      await client.query('COMMIT');
      return { ...job, status: 'dead', terminal: true };
    }
    if (Number(job.attempts) >= config.ai.maxAttempts) {
      await client.query(
        `UPDATE anvatrix.ai_reply_jobs SET status = 'dead', last_error = COALESCE(last_error, 'max_attempts'), updated_at = now() WHERE id = $1`,
        [job.id],
      );
      await client.query('COMMIT');
      return { ...job, status: 'dead', terminal: true };
    }
    const claimed = await client.query(
      `UPDATE anvatrix.ai_reply_jobs
          SET status = 'processing', attempts = attempts + 1, last_attempt_at = now(), updated_at = now()
        WHERE id = $1 RETURNING *`,
      [job.id],
    );
    await client.query('COMMIT');
    return { ...claimed.rows[0], terminal: false };
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    logger.error({ err: e.message }, '[ai-reply] claim failed');
    return null;
  } finally {
    client.release();
  }
}

async function finishJob(jobId, patch) {
  const sets = [];
  const params = [jobId];
  for (const [k, v] of Object.entries(patch)) {
    params.push(v);
    sets.push(`${k} = $${params.length}`);
  }
  sets.push('updated_at = now()');
  await adminPool.query(`UPDATE anvatrix.ai_reply_jobs SET ${sets.join(', ')} WHERE id = $1`, params);
}

async function skipJob(job, reason, extra = {}) {
  await finishJob(job.id, { status: 'skipped', skip_reason: reason, ...extra });
  return 'skipped';
}

// Reasons that are simply NOT YET. The customer's question is still unanswered and the block lifts
// on its own, so ending the job here loses the question for good — which is exactly what happened
// to three messages sent during one two-hour pause (23-Aug-2026 audit).
const DEFERRABLE = new Set([
  'human_replied', 'human_active', 'awaiting_human', 'cooldown', 'daily_reply_cap',
  'blocked:connection_not_ready',
  // P0-1: another job holds this conversation's lease. It lifts on its own in seconds.
  'conversation_busy',
]);
const MAX_DEFERS = 12;
// Past the channel's 24h service window we may not free-form reply at all, so waiting longer than
// that is not patience, it is a queue that never drains.
const DEFER_TTL_MS = 24 * 60 * 60 * 1000;

function isDeferrable(reason) {
  return DEFERRABLE.has(reason) || String(reason).startsWith('budget:');
}

// When does this particular block lift?
function deferUntil(reason, conv, agent) {
  const now = Date.now();
  if (reason === 'cooldown') {
    const base = conv && conv.last_ai_reply_at ? new Date(conv.last_ai_reply_at).getTime() : now;
    const gap = Math.max(30, Number(agent && agent.reply_cooldown_seconds) || 0) * 1000;
    return new Date(Math.max(now + 30 * 1000, base + gap));
  }
  if (reason === 'conversation_busy') return new Date(now + 20 * 1000);
  if (reason === 'daily_reply_cap' || String(reason).startsWith('budget:')) return new Date(now + 30 * 60 * 1000);
  if (reason === 'blocked:connection_not_ready') return new Date(now + 15 * 60 * 1000);
  // human_replied / human_active / awaiting_human — the conversation carries its own resume time.
  const resume = conv && conv.resume_at ? new Date(conv.resume_at).getTime() : 0;
  return new Date(Math.max(resume, now + 5 * 60 * 1000));
}

// Put the job back to wait. A deferral must never burn a delivery attempt — a two-hour pause would
// otherwise dead-letter the job against AI_MAX_ATTEMPTS — so the claim's increment is given back.
// Falls back to a plain skip when the column has not been migrated yet.
async function deferJob(job, reason, conv, agent, extra = {}) {
  const inboundAt = new Date(job.inbound_at || job.created_at || Date.now()).getTime();
  const until = deferUntil(reason, conv, agent);
  if (Number(job.defers || 0) >= MAX_DEFERS || until.getTime() > inboundAt + DEFER_TTL_MS) {
    return skipJob(job, `expired_waiting:${reason}`, extra);
  }
  try {
    await finishJob(job.id, {
      status: 'pending',
      skip_reason: reason,
      defers: Number(job.defers || 0) + 1,
      attempts: Math.max(0, Number(job.attempts || 1) - 1),
      next_attempt_at: until,
      ...extra,
    });
    return 'deferred';
  } catch (e) {
    logger.warn({ err: e.message, jobId: job.id }, '[ai-reply] cannot defer (migration pending?) — skipping');
    return skipJob(job, reason, extra);
  }
}

// One door for every "the bot stayed quiet" outcome: wait if it will lift, end it if it will not.
async function settleQuiet(job, reason, conv, agent, extra = {}) {
  return isDeferrable(reason) ? deferJob(job, reason, conv, agent, extra) : skipJob(job, reason, extra);
}

// A question that waited and has since been overtaken. The newer message's own job carries this
// text in its history, so answering both would send the customer two replies to one backlog.
async function supersededBy(db, job, conv) {
  if (!Number(job.defers || 0)) return false;
  const inboundAt = job.inbound_at || job.created_at;
  if (conv && conv.last_ai_reply_at && inboundAt
      && new Date(conv.last_ai_reply_at) > new Date(inboundAt)) return true;
  const { rows } = await db.query(
    `SELECT 1 FROM anvatrix.ai_reply_jobs
       WHERE tenant_id = $1 AND channel = $2 AND thread_key = $3 AND id <> $4
         AND inbound_at > $5 AND status IN ('pending','processing','sending','error')
       LIMIT 1`,
    [job.tenant_id, job.channel, job.thread_key, job.id, inboundAt],
  );
  return rows.length > 0;
}

async function failJob(job, err, { dead = false } = {}) {
  const message = String(err && err.message ? err.message : err).slice(0, 500);
  if (dead || Number(job.attempts) >= config.ai.maxAttempts) {
    await finishJob(job.id, { status: 'dead', last_error: message });
    return 'dead';
  }
  const wait = (err && err.retryAfterMs) || backoffMs(Number(job.attempts));
  // A job still in 'sending' here means the provider call may have gone out — never re-queue it.
  const { rows } = await adminPool.query(
    `UPDATE anvatrix.ai_reply_jobs
        SET status = CASE WHEN status = 'sending' THEN 'dead' ELSE 'error' END,
            last_error = CASE WHEN status = 'sending' THEN 'send_interrupted_uncertain: ' || $2 ELSE $2 END,
            next_attempt_at = now() + ($3::int * INTERVAL '1 millisecond'), updated_at = now()
      WHERE id = $1 RETURNING status`,
    [job.id, message, wait],
  );
  return rows[0] && rows[0].status === 'dead' ? 'dead' : 'error';
}

// Stored secrets cannot be decrypted (DB_ENCRYPTION_KEY unset / rotated): dead-letter with a stable
// code, flag the agent for the admin and log the real cause server-side only.
async function secretsUnavailable(job, agent, e) {
  const code = e && e.code === 'extra_headers_unreadable' ? 'extra_headers_unreadable' : 'encryption_unavailable';
  logger.error({ err: e && e.message, tenantId: job.tenant_id, agentId: agent.id, jobId: job.id }, '[ai-reply] cannot decrypt agent secrets');
  await markAgentError(job.tenant_id, agent.id, code);
  return failJob(job, code, { dead: true });
}

// Meta says "this token is no longer good" in several dialects: HTTP 401/403, Graph code 190, an
// OAuthException, or the session subcodes. All of them mean the same thing to the owner.
function isWhatsAppAuthFailure(e) {
  if (!e) return false;
  if (e.status === 401 || e.status === 403) return true;
  if (Number(e.code) === 190 || Number(e.metaCode) === 190) return true;
  if (String(e.fbType || e.type || '') === 'OAuthException') return true;
  return [463, 467, 492].includes(Number(e.subcode));
}

async function markAgentError(tenantId, agentId, message) {
  try {
    // Never over an automatic WhatsApp pause: that message is what tells the owner why WhatsApp is off.
    await adminPool.query(
      `UPDATE anvatrix.ai_agents SET last_error = $3, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND COALESCE(last_error, '') NOT LIKE 'WhatsApp replies paused automatically%'`,
      [tenantId, agentId, String(message).slice(0, 500)],
    );
    // A status stamp, not a configuration change: the model-health mark stays.
    aiAgents.invalidate(tenantId, { resetHealth: false });
  } catch (e) {
    logger.warn({ err: e.message }, '[ai-reply] could not stamp agent error');
  }
}

// Did the customer tell us to stop AFTER the message we are about to answer? Two messages in one
// webhook batch land with the same next_attempt_at and claim in undefined order, so the STOP may
// still be sitting in the queue while its sibling question is mid-flight. Cheap: one index hit on
// (tenant, channel, thread_key, inbound_at).
async function stoppedSince(db, job) {
  const since = job.inbound_at || job.created_at;
  if (!since) return false;
  const { rows } = await db.query(
    `SELECT inbound_type, inbound_text FROM anvatrix.ai_reply_jobs
       WHERE tenant_id = $1 AND channel = $2 AND thread_key = $3 AND id <> $4 AND inbound_at > $5
       ORDER BY inbound_at DESC LIMIT 10`,
    [job.tenant_id, job.channel, job.thread_key, job.id, since],
  );
  if (rows.some((r) => aiAgents.detectStopInbound(r.inbound_type, r.inbound_text))) return true;
  // A WhatsApp STOP never becomes a job (the webhook does not enqueue it), so also read the messages
  // logged after this one. The job and its message row are written in one transaction.
  if (job.channel === 'whatsapp' && job.customer_id) {
    const { rows: later } = await db.query(
      `SELECT metadata->>'type' AS type, content FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp' AND direction = 'inbound'
          AND created_at > (SELECT created_at FROM anvatrix.ai_reply_jobs WHERE id = $3)
        ORDER BY created_at DESC LIMIT 10`,
      [job.tenant_id, job.customer_id, job.id],
    );
    if (later.some((r) => aiAgents.detectStopInbound(r.type, r.content))) return true;
  }
  return false;
}

let replayReady = null;
async function replayColumnReady() {
  if (replayReady != null) return replayReady;
  try {
    const { rows } = await adminPool.query(
      `SELECT 1 FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'ai_reply_jobs' AND column_name = 'replay' LIMIT 1`,
    );
    replayReady = rows.length > 0;
  } catch { replayReady = false; }
  return replayReady;
}

// A finished answer from a previous attempt that died at the send. Replaying it is at-most-once
// safe: the send never succeeded (a success finishes the job), and the decision block re-runs in
// full before we get here. A template or captured details are deliberately NOT replayed — a billed
// template must never be re-attempted from a stale decision, so the retry sends the plain text.
function storedReply(job) {
  if (!job || !job.replay || !job.reply_text) return null;
  const r = typeof job.replay === 'string' ? JSON.parse(job.replay) : job.replay;
  return { text: String(job.reply_text), handoff: r.handoff === true, disclose: r.disclose === true, source: job.reply_source || 'model' };
}

// ---- conversation state (runs inside a tenant txn; row locked) -----------------------------------
async function lockConversation(db, { tenantId, channel, threadKey, customerId, agentId }) {
  // A thread key (a phone number, an IG handle) can end up on a DIFFERENT customer — a resold SIM, a
  // merge, a re-import. Details captured for the previous owner must not be quoted back to, or
  // filled into a paid template for, the new one.
  if (customerId && await aiAgents.actionColumnsReady(db)) {
    await db.query(
      `UPDATE anvatrix.ai_conversations SET captured = '{}'::jsonb, updated_at = now()
        WHERE tenant_id = $1 AND channel = $2 AND thread_key = $3
          AND customer_id IS NOT NULL AND customer_id <> $4 AND captured <> '{}'::jsonb`,
      [tenantId, channel, threadKey, customerId],
    );
  }
  await db.query(
    `INSERT INTO anvatrix.ai_conversations (tenant_id, channel, thread_key, customer_id, agent_id, last_inbound_at)
     VALUES ($1, $2, $3, $4, $5, now())
     ON CONFLICT (tenant_id, channel, thread_key) DO UPDATE
       SET customer_id = COALESCE(EXCLUDED.customer_id, anvatrix.ai_conversations.customer_id),
           agent_id = COALESCE(EXCLUDED.agent_id, anvatrix.ai_conversations.agent_id),
           last_inbound_at = now(), updated_at = now()`,
    [tenantId, channel, threadKey, customerId, agentId],
  );
  const { rows } = await db.query(
    `SELECT * FROM anvatrix.ai_conversations WHERE tenant_id = $1 AND channel = $2 AND thread_key = $3 FOR UPDATE`,
    [tenantId, channel, threadKey],
  );
  return rows[0];
}

// ---- conversation lease (audit 26-Aug-2026, P0-1) ------------------------------------------------
// claimOne locks the JOB row, and lockConversation's transaction commits BEFORE the LLM call - so
// nothing stopped two jobs on the SAME thread from both generating and both sending. This lease is
// the missing piece: one job owns a conversation from the decision block through the send.
// Positive-only probe (the repo's standard) so a server that pulled the code before migrate:all
// keeps its previous behaviour instead of throwing on a missing column.
let _leaseCols = false;
async function leaseColumnsReady(db) {
  if (_leaseCols === true && !config.isTest) return true;
  try {
    const { rows } = await db.query(
      `SELECT COUNT(*)::int AS n FROM information_schema.columns
        WHERE table_schema = 'anvatrix' AND table_name = 'ai_conversations'
          AND column_name IN ('processing_job_id', 'lease_expires_at')`,
    );
    _leaseCols = Number(rows[0].n) === 2;
  } catch { _leaseCols = false; }
  return _leaseCols;
}

// Take the thread, or report that somebody else holds it. Free, expired, or already ours all win;
// anything else means a sibling job is mid-generation and this one must wait rather than answer
// over it. Runs inside the decision transaction, on the row lockConversation already locked.
async function acquireConversationLease(db, conv, job) {
  if (!(await leaseColumnsReady(db))) return true; // pre-migration: previous behaviour
  const { rowCount } = await db.query(
    `UPDATE anvatrix.ai_conversations
        SET processing_job_id = $2,
            lease_expires_at = now() + ($3::int * INTERVAL '1 millisecond'),
            updated_at = now()
      WHERE id = $1
        AND (processing_job_id IS NULL OR processing_job_id = $2 OR lease_expires_at < now())`,
    [conv.id, job.id, config.ai.leaseMs],
  );
  return rowCount > 0;
}

// Give the thread back. Keyed on the HOLDER, so a worker whose lease already expired and was taken
// by someone else can never release the new holder's claim. Best-effort: lease_expires_at is the
// backstop for a process that dies before it gets here.
async function releaseConversationLease(job) {
  if (!job || !job.id) return;
  try {
    if (!(await leaseColumnsReady(adminPool))) return;
    await adminPool.query(
      `UPDATE anvatrix.ai_conversations
          SET processing_job_id = NULL, lease_expires_at = NULL, updated_at = now()
        WHERE tenant_id = $1 AND processing_job_id = $2`,
      [job.tenant_id, job.id],
    );
  } catch (e) {
    logger.warn({ err: e.message, jobId: job.id }, '[ai-reply] could not release conversation lease');
  }
}

// ---- budget claim, scoped to the job (audit 26-Aug-2026, P0-2) ----------------------------------
// The claim was originally released at each named exit, which covers every path the code TAKES but
// not the ones it is THROWN off: recordUsage is a database write, and if it raises, the release
// immediately after it never runs. The job then retries within seconds while its estimate keeps
// occupying headroom until expires_at - so a database blip could make an agent's cap bite when it
// is nowhere near spent. Parking the id on the job lets processOne's finally settle it no matter
// how the runtime leaves, and clearing the id first makes a double call a no-op.
async function claimBudget(job, agent, opts) {
  const reservation = await aiAgents.reserveBudget(adminPool, agent, opts);
  if (reservation.ok) job._budgetReservationId = reservation.id || null;
  return reservation;
}

async function settleBudget(job) {
  const id = job && job._budgetReservationId;
  if (!id) return;
  job._budgetReservationId = null;
  await aiAgents.releaseBudget(adminPool, id);
}

async function setConversationState(db, conv, state, reason, { resumeAt = null, by = null } = {}) {
  await db.query(
    `UPDATE anvatrix.ai_conversations
        SET state = $2, state_reason = $3, state_changed_at = now(), state_changed_by = $4, resume_at = $5, updated_at = now()
      WHERE id = $1`,
    [conv.id, state, reason, by, resumeAt],
  );
}

// Should the bot stay quiet? Returns a skip reason or null. May flip the conversation to 'human'.
// humanReplyConfident: TRUE when a CRM user pressed send. FALSE when we only INFERRED a person from
// an unattributable outbound message — those yield as soon as the customer writes again.
async function quietReason(db, conv, agent, { humanReplyAt, humanReplyConfident = true, inboundAt = null }) {
  if (conv.state === 'paused') return conv.state_reason === 'customer_stop' ? 'customer_stop' : 'paused_by_admin';
  const pauseMs = (agent.human_pause_minutes > 0 ? agent.human_pause_minutes : 0) * 60 * 1000;
  const humanAt = humanReplyAt ? new Date(humanReplyAt).getTime() : 0;
  const changedAt = conv.state_changed_at ? new Date(conv.state_changed_at).getTime() : 0;
  // THIS message's own arrival time. Never conv.last_inbound_at: lockConversation stamps that with
  // now() in this very transaction, which made every guess look overruled.
  const customerAt = inboundAt
    ? new Date(inboundAt).getTime()
    : (conv.last_inbound_at ? new Date(conv.last_inbound_at).getTime() : 0);
  // The customer has written since a reply we could not attribute to anybody → answer them.
  const guessOverruled = humanAt > 0 && humanReplyConfident === false && customerAt > humanAt;
  const resumeDue = !!(conv.resume_at && new Date(conv.resume_at) <= new Date());
  if (conv.state === 'human') {
    if (conv.state_reason === 'handoff') {
      // The bot promised a person. Stay quiet while that promise is still live — but it has a
      // deadline: resume_at, written by the ledger at handoff time. If nobody from the business
      // ever came, the customer must not be left on read forever, so the agent takes the floor back.
      if (humanAt && humanAt >= changedAt) {
        if (pauseMs && Date.now() - humanAt < pauseMs) return 'human_replied';
        await setConversationState(db, conv, 'ai', 'auto_resume_after_human');
      } else if (resumeDue) {
        await setConversationState(db, conv, 'ai', 'auto_resume_handoff_unclaimed');
      } else {
        return 'awaiting_human';
      }
    } else if (resumeDue) {
      await setConversationState(db, conv, 'ai', 'auto_resume');
    } else if (guessOverruled && conv.state_reason === 'human_replied_guess') {
      // The pause came from a guess and the customer is waiting — take the floor back.
      await setConversationState(db, conv, 'ai', 'auto_resume_customer_waiting');
    } else {
      return 'human_active';
    }
  }
  // A person from the business replied recently → the bot steps back for human_pause_minutes.
  // A manual "Resume AI" (state_reason manual:*) after that reply wins over it.
  const manualResumeAt = conv.state === 'ai' && String(conv.state_reason || '').startsWith('manual:') ? changedAt : 0;
  if (humanAt && pauseMs && humanAt > manualResumeAt && !guessOverruled) {
    const ageMs = Date.now() - humanAt;
    if (ageMs < pauseMs) {
      const resumeAt = new Date(humanAt + pauseMs);
      // Record HOW we know a person is here, so a guessed pause can be given up later.
      const reason = humanReplyConfident ? 'human_replied' : 'human_replied_guess';
      await setConversationState(db, conv, 'human', reason, { resumeAt });
      return 'human_replied';
    }
  }
  if (conv.last_ai_reply_at) {
    const since = Date.now() - new Date(conv.last_ai_reply_at).getTime();
    if (since < (agent.reply_cooldown_seconds || 0) * 1000) return 'cooldown';
  }
  return null;
}

async function repliesToday(db, conv) {
  const { rows } = await db.query(
    `SELECT COUNT(*)::int AS n FROM anvatrix.ai_reply_jobs
      WHERE tenant_id = $1 AND conversation_id = $2 AND status = 'done' AND created_at >= now() - INTERVAL '24 hours'`,
    [conv.tenant_id, conv.id],
  );
  return rows[0].n;
}

// ---- WhatsApp runtime -------------------------------------------------------------------------
// A genuine person typed this send (not the bot, not a broadcast / automation / template campaign).
function isHumanSend(r) {
  if (!r || r.direction !== 'outbound') return false;
  if (r.is_broadcast) return false;
  const by = r.sent_by || null;
  if (by === 'ai_agent' || by === 'automation' || by === 'system' || by === 'broadcast') return false;
  return true;
}

// Customer asked not to be messaged: persist it (conversation paused until an operator resumes; on
// WhatsApp also the consent/suppression opt-out) — skipping one message is not honouring it.
async function persistCustomerStop(job, agent, { whatsapp, ambiguous = false }) {
  try {
    await withTenant({ tenantId: job.tenant_id, role: 'super_admin' }, async (db) => {
      const conv = await lockConversation(db, { tenantId: job.tenant_id, channel: job.channel, threadKey: job.thread_key, customerId: job.customer_id || null, agentId: agent.id });
      await setConversationState(db, conv, 'paused', 'customer_stop');
      if (whatsapp && job.customer_id) {
        // eslint-disable-next-line global-require
        const consentManager = require('../services/consentManager');
        await db.query('SAVEPOINT ai_stop');
        try {
          await consentManager.applyStopOptOut(db, { tenantId: job.tenant_id, customerId: job.customer_id, phoneE164: job.thread_key, externalId: job.external_message_id });
          await db.query('RELEASE SAVEPOINT ai_stop');
        } catch (e) {
          await db.query('ROLLBACK TO SAVEPOINT ai_stop');
          logger.warn({ err: e.message, tenantId: job.tenant_id }, '[ai-reply] STOP opt-out not recorded (conversation still paused)');
        }
      }
    });
  } catch (e) {
    logger.warn({ err: e.message, tenantId: job.tenant_id, jobId: job.id }, '[ai-reply] could not persist customer stop');
  }
  // A phrase we could not read as a definite opt-out has just silenced the agent on this thread.
  // Somebody has to know, or the customer waits on a bot that will never speak again.
  if (ambiguous) await notifyUnclearStop(job).catch(() => {});
}

// "band karo", "cancel subscription" — the agent steps back, a person decides what it meant.
async function notifyUnclearStop(job) {
  const admins = await adminPool.query(
    `SELECT id FROM anvatrix.users WHERE tenant_id = $1 AND is_active = TRUE AND role IN ('super_admin','admin') LIMIT 5`,
    [job.tenant_id],
  );
  for (const u of admins.rows) {
    // eslint-disable-next-line no-await-in-loop
    await adminPool.query(
      `INSERT INTO anvatrix.notifications (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
       VALUES ($1, $2, 'ai.stop_unclear', $3, $4, $5, $6, 'HIGH')`,
      [job.tenant_id, u.id, 'Customer asked to stop — please check',
        `"${String(job.inbound_text || '').slice(0, 90)}" — the agent has paused this chat. Their consent has NOT been withdrawn; open the chat and decide.`,
        job.customer_id ? `anvatrix://customers/${job.customer_id}` : 'anvatrix://social/inbox',
        JSON.stringify({ customer_id: job.customer_id || null, channel: job.channel }), ],
    ).catch(() => {});
  }
}

async function whatsappHistory(db, tenantId, customerId, limit) {
  const { rows } = await db.query(
    `SELECT direction, content, metadata->>'type' AS msg_type, metadata->>'sent_by' AS sent_by, status, created_at,
            metadata->'ai'->>'read_upto' AS read_upto,
            (metadata ? 'broadcast_job_id' OR metadata ? 'broadcast_id' OR metadata ? 'campaign_id') AS is_broadcast
       FROM anvatrix.customer_communications
      WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp'
        AND (direction = 'inbound' OR status IN ('sent','delivered','read'))
        AND COALESCE(metadata->>'type', '') NOT IN ('reaction', 'system', 'unsupported')
      ORDER BY created_at DESC, id DESC
      LIMIT $3`,
    [tenantId, customerId, limit],
  );
  // rows are newest-first: find the LATEST human send before building the oldest-first turn list.
  let humanReply = rows.find((r) => r.direction === 'outbound' && isHumanSend(r));
  // …and if none is in view, ask separately. A colleague's reply must not stop counting just
  // because the customer has written past the context window since.
  if (!humanReply) {
    const { rows: recent } = await db.query(
      `SELECT created_at FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp' AND direction = 'outbound'
          AND status IN ('sent','delivered','read')
          AND created_at > now() - INTERVAL '7 days'
          AND COALESCE(metadata->>'sent_by', '') NOT IN ('ai_agent','automation','system','broadcast')
          AND NOT (metadata ? 'broadcast_job_id' OR metadata ? 'broadcast_id' OR metadata ? 'campaign_id')
        ORDER BY created_at DESC LIMIT 1`,
      [tenantId, customerId],
    );
    if (recent[0]) humanReply = { created_at: recent[0].created_at };
  }
  const turns = [...rows].reverse().map((r) => ({
    role: r.direction === 'inbound' ? 'user' : 'assistant',
    content: r.content && r.content.trim() ? r.content.trim() : `[customer sent a ${r.msg_type || 'message'}]`,
    // The raw text and type, for the burst guards (aiReplyGuards.analyzeBurst). Never sent to a model.
    text: r.content || null,
    type: r.msg_type || null,
    sentBy: r.sent_by || null,
    isBroadcast: !!r.is_broadcast,
    readUpto: r.read_upto || null,
    at: r.created_at,
  }));
  // A message typed while the model was writing is logged before that reply: put it after, where the
  // guards see it as unanswered and the model reads it last.
  return { turns: aiReplyGuards.inReadingOrder(turns), humanReplyAt: humanReply ? humanReply.created_at : null };
}

async function typingIndicator(tenantId, inboundMessageId) {
  if (!inboundMessageId) return;
  try {
    const cfg = await getTenantCommsConfig(tenantId);
    if (!cfg || !cfg.cloudAccessToken || !cfg.cloudPhoneNumberId) return;
    const controller = new AbortController();
    const t = setTimeout(() => controller.abort(), 4000);
    await fetch(`https://graph.facebook.com/${config.bsp.graphApiVersion}/${cfg.cloudPhoneNumberId}/messages`, {
      method: 'POST',
      headers: { authorization: `Bearer ${cfg.cloudAccessToken}`, 'content-type': 'application/json' },
      body: JSON.stringify({ messaging_product: 'whatsapp', status: 'read', message_id: inboundMessageId, typing_indicator: { type: 'text' } }),
      signal: controller.signal,
    }).catch(() => {});
    clearTimeout(t);
  } catch { /* best effort */ }
}

async function processWhatsApp(job) {
  const tenantId = job.tenant_id;
  const agent = await aiAgents.resolveAgent(tenantId, 'whatsapp', job.account_external_id);
  if (!agent) return skipJob(job, 'no_agent');
  if (!job.customer_id) return skipJob(job, 'no_customer', { agent_id: agent.id });
  if (aiAgents.detectStopInbound(job.inbound_type, job.inbound_text)) {
    // Only the unambiguous tier withdraws consent. Anything fuzzier pauses the conversation and
    // puts it in front of a person, because we cannot be sure what the customer meant to cancel.
    const optOut = aiAgents.detectStopOptOut(job.inbound_type, job.inbound_text);
    await persistCustomerStop(job, agent, { whatsapp: optOut, ambiguous: !optOut });
    return skipJob(job, optOut ? 'stop_keyword' : 'stop_keyword_unclear', { agent_id: agent.id });
  }

  // 1) Decide inside ONE tenant transaction (conversation row locked).
  const decision = await withTenant({ tenantId, role: 'super_admin' }, async (db) => {
    const conv = await lockConversation(db, { tenantId, channel: 'whatsapp', threadKey: job.thread_key, customerId: job.customer_id, agentId: agent.id });
    // 26-Sep-2026: one answer per burst. A newer message on this thread is answered (or will be) by
    // its own job, which reads the whole conversation - answering this one too means two replies.
    // Replaces the old `supersededBy` here. A message typed while the model was still writing is not
    // lost: the reply records what it read (read_upto), and whatsappHistory orders by that.
    if (await mergedIntoNewer(db, job)) return { skip: 'merged_into_newer', conv };
    // A sibling job is already generating on this thread - wait rather than answer over it.
    if (!(await acquireConversationLease(db, conv, job))) return { skip: 'conversation_busy', conv };
    const history = await whatsappHistory(db, tenantId, job.customer_id, Math.max(2, agent.max_context_messages || 20));
    const burst = aiReplyGuards.analyzeBurst(history.turns, { ownAt: job.created_at, isStop: aiAgents.detectStopInbound });
    // "msg mat karo" typed after the question, while the job waited out the burst window: honour it.
    if (burst.stopped) return { stop: burst.stopped, conv };
    // Nothing after the business's last answer: this message was already answered.
    if (burst.alreadyAnswered) return { skip: 'already_answered', conv };
    // "ok", "thanks", 👍 or a sticker: nothing to answer.
    if (burst.ackOnly) return { skip: 'ack_only', conv };
    const quiet = await quietReason(db, conv, agent, { humanReplyAt: history.humanReplyAt, inboundAt: job.inbound_at });
    if (quiet) return { skip: quiet, conv };
    // The platform ceiling (AI_MAX_REPLIES_PER_DAY_CEILING) is a loop safety net over the agent's own cap.
    if ((await repliesToday(db, conv)) >= aiReplyGuards.effectiveDailyCap(agent)) return { skip: 'daily_reply_cap', conv };

    const parental = await consentGate(db, tenantId, job.customer_id);
    if (parental) return { blocked: parental.reason, conv };
    const gate = await canSendWhatsApp(db, { tenantId, customerId: job.customer_id, messageType: 'transactional', templateName: null, serviceReply: true });
    if (!gate.allowed) return { blocked: gate.reason, conv, customer: gate.customer };

    // "Call me" / "talk to a person" always reaches a person, even with handover switched off: the
    // incident's customers asked for a call again and again and got more bot text.
    let handoff = !!burst.contact;
    if (!handoff && agent.handoff_enabled) {
      handoff = burst.texts.some((t) => aiAgents.detectHandoffKeyword(t, agent.handoff_keywords));
    }
    const { rows: crow } = await db.query('SELECT name, city, lifecycle_stage FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2', [tenantId, job.customer_id]);
    const detailAsks = await priorDetailAsks(db, tenantId, job.customer_id);
    // Everything this answer covers: the newest message the history held when the decision was made.
    const newest = history.turns.reduce((m, t) => (t && t.at && (!m || new Date(t.at) > m) ? new Date(t.at) : m), null);
    return {
      conv, history: history.turns, customer: gate.customer, customerFacts: crow[0] || null, handoff,
      contact: burst.contact, detailAsks, questionCount: burst.questionCount,
      latestQuestion: burst.latestQuestion || job.inbound_text, queryText: burst.queryText || job.inbound_text,
      readUpto: newest ? newest.toISOString() : null,
    };
  });

  if (decision.stop) {
    const s = decision.stop;
    const optOut = aiAgents.detectStopOptOut(s.type, s.text);
    // A definite STOP already withdrew consent in the webhook; an unclear one goes in front of a person.
    await persistCustomerStop({ ...job, inbound_type: s.type, inbound_text: s.text }, agent, { whatsapp: false, ambiguous: !optOut });
    return skipJob(job, 'stop_after_inbound', { agent_id: agent.id, conversation_id: decision.conv.id });
  }
  if (decision.skip) return settleQuiet(job, decision.skip, decision.conv, agent, { agent_id: agent.id, conversation_id: decision.conv.id });
  if (decision.blocked) {
    await withTenant({ tenantId, role: 'super_admin' }, async (db) => {
      await db.query(
        `INSERT INTO anvatrix.customer_communications (tenant_id, customer_id, channel, direction, status, content, metadata)
         VALUES ($1, $2, 'whatsapp', 'outbound', 'blocked', NULL, $3)`,
        [tenantId, job.customer_id, JSON.stringify({ reason: decision.blocked, sent_by: 'ai_agent', ai: { agent_id: agent.id, job_id: job.id } })],
      ).catch(() => {});
    });
    return skipJob(job, `blocked:${decision.blocked}`, { agent_id: agent.id, conversation_id: decision.conv.id });
  }

  const conv = decision.conv;
  // Do not pay for a reply we cannot deliver. Inbound webhooks keep arriving after the tenant's
  // Cloud API token expires or is rotated, and every one of them used to run a full paid generation
  // before failing at the send. Mirrors the social runtime's connection_not_ready check.
  const wa = await getTenantCommsConfig(tenantId).catch(() => null);
  if (!wa || !wa.cloudAccessToken || !wa.cloudPhoneNumberId) {
    return settleQuiet(job, 'blocked:connection_not_ready', conv, agent, { agent_id: agent.id, conversation_id: conv.id });
  }
  const business = agent.business_name || null;
  let replyText;
  let handoff = decision.handoff;
  let usageId = null;
  let model = agent.model;
  let provider = agent.provider;
  let replySource = 'model';
  let faq = null;
  let modelCalled = false;
  let capture = {};          // what the model picked out of the customer's message
  let templateAction = null; // a ready-made template the model asked for
  let llmFailure = null;     // the model could not answer; a holding line went out instead
  let handoffReason = null;  // why this reply hands over, for the staff notification
  // The FAQ and knowledge lookups search the customer's newest real question in this burst, not
  // blindly the newest message (which may be "ok" after the question). The model still reads the
  // whole conversation.
  const queryText = decision.queryText || job.inbound_text;
  const faqQuestion = decision.latestQuestion || job.inbound_text;
  // A verbatim FAQ answer covers ONE question. Two questions in one burst go to the model, which reads both.
  const singleQuestion = !(Number(decision.questionCount) > 1);

  const stored = storedReply(job);
  if (stored) {
    // Paid for on a previous attempt; the send is what failed. Reuse it verbatim.
    replyText = stored.text;
    handoff = stored.handoff;
    replySource = stored.source;
    usageId = job.usage_event_id || null;
    logger.info({ tenantId, jobId: job.id, attempts: job.attempts }, '[ai-reply] replaying the reply this job already paid for');
  } else if (handoff) {
    // A call request gets the promise the customer asked for; anything else the handover line.
    replyText = decision.contact === 'call'
      ? aiReplyGuards.callbackText(business)
      : (agent.handoff_message && agent.handoff_message.trim()) || aiAgents.defaultHandoffMessage(business);
  } else {
    const budget = await aiAgents.budgetStatus(adminPool, agent);
    // FREE PATH FIRST — a question the owner already answered in an FAQ is sent verbatim, with no
    // model call at all (and still works when the spend cap is reached, because it costs nothing).
    if (agent.faq_direct_answer && agent.knowledge_enabled && faqQuestion && singleQuestion) {
      const disclosureLen = agent.disclosure_enabled && !conv.disclosure_sent_at
        ? ((agent.disclosure_text && agent.disclosure_text.trim()) || aiAgents.defaultDisclosure(business)).length + 2
        : 0;
      faq = await aiKnowledge.directAnswer(adminPool, {
        tenantId, agentId: agent.id, question: faqQuestion, allowEmbedding: !budget.blocked,
        maxAnswerChars: 4000 - disclosureLen, // WhatsApp text limit — never send a cut-off answer
        usage: { conversationId: conv.id, customerId: job.customer_id, jobId: job.id },
      }).catch((e) => { logger.warn({ err: e.message, tenantId }, '[ai-reply] FAQ match failed'); return null; });
    }
    if (faq) {
      replyText = faq.answer;
      replySource = 'faq';
      const usage = await aiAgents.recordUsage(adminPool, {
        tenantId, agentId: agent.id, conversationId: conv.id, customerId: job.customer_id, jobId: job.id,
        feature: 'reply', provider, model, usage: {}, answerSource: 'faq',
      });
      usageId = usage.id;
    } else {
      // Audit 26-Aug-2026 (P0-2). RESERVE the headroom before spending it. budgetStatus alone is a
      // read whose result is already stale by the time the provider answers, so two workers could
      // both pass it and jointly cross the cap. The reservation is visible to everyone the moment
      // it commits, and is released on every path below.
      const reservation = await claimBudget(job, agent, {
        feature: 'reply',
        jobId: job.id,
        // A rough prompt allowance alongside the agent's own output ceiling; over-reserving can only
        // make the cap bite slightly early, under-reserving would let it be passed.
        estTokensIn: Math.min(8000, Math.round(String(queryText || '').length / 3) + 600),
      });
      if (!reservation.ok) {
        return settleQuiet(job, `budget:${reservation.blocked}`, conv, agent, { agent_id: agent.id, conversation_id: conv.id });
      }
      await typingIndicator(tenantId, job.external_message_id);
      let secrets;
      try {
        secrets = await aiAgents.agentSecrets(tenantId, agent.id);
      } catch (e) {
        // Nothing was spent - give the headroom straight back rather than parking it until expiry.
        await settleBudget(job);
        return secretsUnavailable(job, agent, e);
      }
      const knowledge = agent.knowledge_enabled && faqQuestion
        ? await aiKnowledge.retrieve(adminPool, { tenantId, agentId: agent.id, query: faqQuestion }).catch(() => [])
        : [];
      let reply = null;
      try {
        // The model failed moments ago (tunnel down, server overloaded): do not make this customer,
        // and everyone queued behind them, wait out two more timeouts - go to the holding line.
        if (aiAgents.llmRecentlyDown(agent.id)) throw new LlmError('the model failed moments ago', { code: 'llm_down', retryable: false });
        reply = await aiAgents.generateReply({
          agent, secrets,
          history: decision.history.length ? decision.history : [{ role: 'user', content: job.inbound_text || '[message]' }],
          context: {
            channel: 'whatsapp', businessName: business, customer: decision.customerFacts, summary: conv.summary, knowledge, now: new Date(),
            // 26-Sep-2026: what the customer already told us, and how often we already asked.
            captured: conv.captured || null, detailAsks: decision.detailAsks, detailAsksSoft: config.ai.detailsAskSoft,
          },
        });
      } catch (e) {
        const err = e instanceof LlmError ? e : new LlmError(e.message, { code: typeof e.code === 'string' ? e.code : 'provider', retryable: false });
        const errText = `${err.code}: ${err.detail || err.message}`;
        // No model was called for 'llm_down', so there is nothing to meter.
        if (err.code !== 'llm_down') {
          await aiAgents.recordUsage(adminPool, { tenantId, agentId: agent.id, conversationId: conv.id, customerId: job.customer_id, jobId: job.id, feature: 'reply', provider, model, status: 'error', error: errText });
        }
        // The error row above IS the spend record for this attempt; holding the claim too would
        // double-count it against the cap.
        await settleBudget(job);
        // 26-Sep-2026. A broken key, a model the server rejects, or a model that is still
        // unreachable after a retry (a timed-out generation was still billed, and the Cloudflare
        // tunnel of the incident stayed down for days): stop retrying. Before, the customer got
        // silence, or a stale answer an hour later. Now they get ONE holding line and a person.
        const final = DEAD_CODES.has(err.code) || err.code === 'llm_down'
          || Number(job.attempts) >= Math.min(config.ai.llmFallbackAfterAttempts, config.ai.maxAttempts);
        if (!final) return failJob(job, errText);
        if (err.code !== 'llm_down') {
          await markAgentError(tenantId, agent.id, `LLM not answering - ${errText}`);
          // Only a failure of the endpoint itself sends everyone else to the holding line. One
          // customer's request being refused (too long, a policy block) says nothing about the model.
          if (ENDPOINT_DOWN_CODES.has(err.code)) aiAgents.markLlmDown(tenantId, agent.id);
        }
        if (await llmFallbackSentRecently(tenantId, job.customer_id)) {
          // This customer already has a holding line. Keep trying their message on the normal backoff
          // (the model may be back by then); only when the attempts run out does a person take it.
          if (Number(job.attempts) < config.ai.maxAttempts) return failJob(job, errText);
          await handToStaffAfterLlmFailure(tenantId, conv, agent, job, decision.customer);
          return failJob(job, errText, { dead: true });
        }
        llmFailure = errText;
      }
      if (reply) {
        modelCalled = true;
        model = reply.model || model;
        provider = reply.provider || provider;
        const usage = await aiAgents.recordUsage(adminPool, { tenantId, agentId: agent.id, conversationId: conv.id, customerId: job.customer_id, jobId: job.id, feature: 'reply', provider, model, usage: reply.usage, latencyMs: reply.latencyMs });
        usageId = usage.id;
        // The real cost is now in the ledger - the estimate must stop occupying headroom.
        await settleBudget(job);
        // The model answers again: a passing "LLM not answering" on the agent card is stale now.
        if (String(agent.last_error || '').startsWith('LLM not answering - ')) await clearLlmError(tenantId, agent.id);
        handoff = agent.handoff_enabled !== false && reply.handoff;
        capture = reply.capture || {};
        templateAction = reply.templateAction || null;
        replyText = reply.text;
        // 26-Sep-2026: never a fourth request for the same details. From the hard limit on, any
        // sentence asking for name/city/budget/number is removed; a reply that was nothing but the
        // request becomes a handover, because a person should take it from here.
        if (replyText && Number(decision.detailAsks) >= config.ai.detailsAskHard && aiReplyGuards.asksForDetails(replyText)) {
          replyText = aiReplyGuards.stripDetailAsks(replyText);
          logger.info({ tenantId, jobId: job.id, asks: decision.detailAsks }, '[ai-reply] removed a repeated request for details');
          // "Hello Biswajit!" or an emoji on its own is not an answer either.
          if (!aiReplyGuards.hasSubstance(replyText)) {
            replyText = '';
            if (!handoff) handoffReason = 'details';
            handoff = true;
          }
        }
        if (!replyText) {
          if (!handoff) return aiAgents.emptyReplySkip(job, agent, conv, usageId, reply, skipJob, markAgentError);
          replyText = (agent.handoff_message && agent.handoff_message.trim()) || aiAgents.defaultHandoffMessage(business);
        } else if (handoff) {
          replyText = `${replyText}\n\n${(agent.handoff_message && agent.handoff_message.trim()) || aiAgents.defaultHandoffMessage(business)}`;
        }
      } else {
        // The model could not answer: one holding line, and the chat goes to a person (handoff).
        replySource = 'llm_fallback';
        handoff = true;
        handoffReason = 'llm_down';
        replyText = aiReplyGuards.holdingText(agent, business);
      }
    }
  }

  // A holding line is the business speaking, not the assistant: no AI disclosure on it.
  const disclose = stored ? stored.disclose : (replySource !== 'llm_fallback' && agent.disclosure_enabled && !conv.disclosure_sent_at);
  if (disclose && !stored) replyText = `${(agent.disclosure_text && agent.disclosure_text.trim()) || aiAgents.defaultDisclosure(business)}\n\n${replyText}`;
  replyText = replyText.slice(0, 4000);

  // P0-7: the answer is final and already paid for - make it durable NOW, before the template
  // resolution and the send fence, so a crash in between cannot make the retry buy it again.
  if (!stored && modelCalled) {
    await checkpointGeneratedReply(job, {
      replyText, agentId: agent.id, conversationId: conv.id, usageId, replySource, handoff, disclose,
    });
  }

  // A template the agent asked for: it must be approved, fully fillable from what we already know,
  // and pass the SAME consent gate a human template send passes. Anything short of that → plain text.
  let templateOutcome = null;
  if (templateAction && handoff) {
    templateOutcome = { ok: false, reason: 'handoff' };
  } else if (templateAction && disclose) {
    // The "you are chatting with an AI" line rides on the TEXT reply. A template would replace that
    // text, so the disclosure would be recorded as sent without the customer ever seeing it.
    templateOutcome = { ok: false, reason: 'disclosure_due' };
  } else if (templateAction) {
    templateOutcome = await withTenant({ tenantId, role: 'super_admin' }, async (db) => {
      const resolved = await aiActions.resolveTemplate(db, {
        tenantId, action: templateAction, customer: decision.customer, customerId: job.customer_id,
        captured: { ...(conv.captured || {}), ...capture },
      });
      if (!resolved.ok) return resolved;
      const gate = await canSendWhatsApp(db, {
        tenantId,
        customerId: job.customer_id,
        messageType: resolved.category === 'MARKETING' ? 'promo' : 'transactional',
        templateName: resolved.name,
        // The customer is chatting right now: a UTILITY answer skips quiet hours / the daily cap,
        // a MARKETING one does not (see whatsappPolicy.canSendWhatsApp).
        serviceReply: true,
      });
      return gate.allowed ? resolved : { ok: false, reason: `blocked: ${gate.reason}` };
    }).catch((e) => {
      logger.warn({ err: e.message, tenantId }, '[ai-reply] template action skipped');
      return { ok: false, reason: `error: ${e.message}` };
    });
  }

  let templateSend = templateOutcome && templateOutcome.ok ? templateOutcome : null;

  // 2) Fence (this claim generation only, and only while the conversation is still the bot's),
  //    then send outside any transaction.
  const fenced = await fenceJob(job, { replyText, agentId: agent.id, conversationId: conv.id, usageId, replySource, handoff, disclose });
  if (fenced === 'paused') return skipJob(job, 'paused_before_send', { agent_id: agent.id, conversation_id: conv.id });
  // The agent was switched off, or unbound from this channel, while the model was writing.
  if (fenced === 'agent_disabled') return skipJob(job, 'agent_disabled_before_send', { agent_id: agent.id, conversation_id: conv.id });
  if (fenced !== 'ok') return 'skipped';

  // NOTHING has been sent yet, so this is the last safe moment to change our mind — and consent can
  // have changed while the model was writing. Re-read it for real; a stale 'allowed' from before the
  // model call is not permission.
  const cleared = await withTenant({ tenantId, role: 'super_admin' }, async (db) => {
    if (await stoppedSince(db, job)) return { allowed: false, reason: 'stop_after_inbound' };
    const parental = await consentGate(db, tenantId, job.customer_id);
    if (parental) return { allowed: false, reason: parental.reason };
    // The agent's own words first: this is the reply, and it must not be lost because an OPTIONAL
    // template no longer qualifies.
    const words = await canSendWhatsApp(db, {
      tenantId, customerId: job.customer_id, messageType: 'transactional', templateName: null, serviceReply: true,
    });
    if (!words.allowed || !templateSend) return words;
    const withTemplate = await canSendWhatsApp(db, {
      tenantId,
      customerId: job.customer_id,
      messageType: String(templateSend.category || '').toUpperCase() === 'MARKETING' ? 'promo' : 'transactional',
      templateName: templateSend.name,
      serviceReply: true,
    });
    return withTemplate.allowed ? withTemplate : { ...words, dropTemplate: withTemplate.reason || 'blocked' };
  }).catch((e) => {
    logger.warn({ err: e.message, tenantId, jobId: job.id }, '[ai-reply] pre-send re-check failed — not sending');
    return { allowed: false, reason: 'recheck_failed' };
  });
  if (!cleared.allowed) {
    if (cleared.reason === 'stop_after_inbound') await persistCustomerStop(job, agent, { whatsapp: false, ambiguous: false });
    return skipJob(job, `blocked:${cleared.reason}`, { agent_id: agent.id, conversation_id: conv.id });
  }
  if (cleared.dropTemplate) {
    logger.info({ tenantId, jobId: job.id, template: templateSend.name, reason: cleared.dropTemplate }, '[ai-reply] template no longer allowed at send time — sending the text reply');
    templateOutcome = { ok: false, reason: `blocked: ${cleared.dropTemplate}` };
    templateSend = null;
  }
  // A number changed between the decision and now goes to the number we just verified, not the old one.
  const to = String((cleared.customer && cleared.customer.phone_e164) || decision.customer.phone_e164).replace(/^\+/, '');
  let sent;
  try {
    sent = templateSend
      ? await bsp.send(tenantId, {
        messaging_product: 'whatsapp',
        to,
        type: 'template',
        template: { name: templateSend.name, language: { code: templateSend.language }, components: templateSend.components },
      })
      : await bsp.send(tenantId, { messaging_product: 'whatsapp', to, type: 'text', text: { body: replyText, preview_url: false } });
  } catch (e) {
    const code = e && e.code ? e.code : 'bsp_error';
    // A credential failure is not this customer's problem, it is the connection's — and it will kill
    // every reply until someone reconnects. Put it where the owner looks: on the agent card.
    if (isWhatsAppAuthFailure(e)) {
      await markAgentError(tenantId, agent.id, `whatsapp_send_auth: ${code}: ${String(e.message || '').slice(0, 200)} — reconnect WhatsApp in Integrations`);
    }
    // 26-Sep-2026: Meta says the ACCOUNT is blocked (368 restricted, 131031 locked, 131048 spam rate
    // limit, 131064 messaging limit). Every later reply would fail the same way, and trying again keeps
    // adding to the account's record - switch the tenant's WhatsApp replies off now.
    const accountBlocked = aiReplyGuards.isAccountBlockCode(e && e.code);
    if (accountBlocked) {
      await aiAgents.pauseWhatsAppReplies(tenantId, {
        reason: `Meta send error ${e.code}`,
        detail: String((e && (e.detail || e.message)) || '').slice(0, 160) || null,
      });
    }
    // REFUSED — a definitive 4xx answer (a 429 throttle included): nothing was delivered, nothing
    // was charged, so the customer can still be answered and the job can still be retried.
    // Everything else is read by uncertainSend/retryableSend — the same rules for BOTH send attempts.
    const refused = !uncertainSend(e) && !!(e && e.status >= 400 && e.status < 500);
    let recovered = false;
    let fallbackError = '';
    let failure = e; // the LAST attempt's error decides retry-vs-dead, not the first's
    // A template Meta REFUSED (paused template, parameter mismatch, quality block) must not swallow
    // the answer: the agent's own words go instead — exactly what the model was told would happen.
    // Not to a blocked account, though: that would be one more refused send on its record.
    if (templateSend && refused && !accountBlocked) {
      try {
        sent = await bsp.send(tenantId, { messaging_product: 'whatsapp', to, type: 'text', text: { body: replyText, preview_url: false } });
        logger.warn({ tenantId, jobId: job.id, template: templateSend.name, err: e.message }, '[ai-reply] template refused by Meta — sent the text reply instead');
        templateOutcome = { ok: false, reason: `refused: ${e.message}`.slice(0, 200) };
        templateSend = null;
        recovered = true;
      } catch (e2) {
        const code2 = e2 && e2.code ? e2.code : 'bsp_error';
        failure = e2; // the fallback's OWN outcome decides what happens next
        fallbackError = `then text:${code2}: ${e2.message}`; // report BOTH failures, not just the first
        if (aiReplyGuards.isAccountBlockCode(e2 && e2.code)) {
          await aiAgents.pauseWhatsAppReplies(tenantId, {
            reason: `Meta send error ${e2.code}`,
            detail: String(e2.detail || e2.message || '').slice(0, 160) || null,
          });
        }
      }
    }
    if (!recovered) {
      if (uncertainSend(failure)) {
        // It may already be out — never send it again. Record what happened to the template too: a
        // REFUSED one was never charged, an uncertain one may have been. The Activity feed only
        // lists delivered replies, so the job row and last_error are where an admin can see this.
        if (templateSend && await aiAgents.actionColumnsReady(adminPool)) {
          await adminPool.query(
            'UPDATE anvatrix.ai_reply_jobs SET action = $2::jsonb WHERE id = $1',
            [job.id, JSON.stringify({
              type: 'template', name: templateSend.name, language: templateSend.language,
              status: refused ? 'skipped' : 'uncertain',
              reason: `${refused ? 'refused' : code}: ${e.message}`.slice(0, 200),
            })],
          ).catch(() => {});
        }
        const label = templateSend && !refused ? `template_send_uncertain [${templateSend.name}]` : 'send_outcome_uncertain';
        await finishJob(job.id, { status: 'dead', last_error: `${label}: ${code}: ${e.message} ${fallbackError}`.trim().slice(0, 500) });
        return 'dead';
      }
      // Nothing was delivered and nothing was charged, so this is safe to retry — for a template
      // exactly as for text.
      await adminPool.query(`UPDATE anvatrix.ai_reply_jobs SET status = 'processing', updated_at = now() WHERE id = $1`, [job.id]);
      return failJob(job, `send:${code}: ${e.message} ${fallbackError}`.trim(), { dead: !retryableSend(failure) });
    }
  }

  // 3) Ledger + conversation + job, in one tenant transaction. The reply is already out: a failure
  //    here dead-letters (ledger_failed_after_send) so the job can never be retried into a duplicate.
  try {
    // A replayed reply was written from an earlier read of the chat, so it claims no read_upto.
    await ledgerWhatsAppReply({ tenantId, job, agent, conv, sent, replyText, provider, model, handoff, disclose, replySource, faq, capture, templateSend, templateAction, templateOutcome, readUpto: stored ? null : decision.readUpto });
  } catch (e) {
    logger.error({ err: e.message, tenantId, jobId: job.id }, '[ai-reply] reply sent but ledger write failed');
    await finishJob(job.id, { status: 'dead', last_error: `ledger_failed_after_send: ${e.message}`.slice(0, 500), reply_external_id: sent.messageId || null }).catch(() => {});
    return 'dead';
  }
  await finishJob(job.id, {
    status: 'done',
    reply_external_id: sent.messageId || null,
    ...(llmFailure ? { last_error: `llm_fallback: ${llmFailure}`.slice(0, 500) } : {}),
  });
  // Only a real model call keeps the prompt cache warm — a FAQ or canned handoff must not make the
  // next call pay for a cache write.
  if (modelCalled) aiAgents.markReplied(tenantId, agent.id, 'whatsapp');
  realtime.emit(tenantId, 'customers');
  if (handoff) {
    const reason = replySource === 'llm_fallback' ? 'llm_down' : (handoffReason || (decision.contact === 'call' ? 'call' : 'human'));
    notifyHandoff(tenantId, job.customer_id, decision.customer, { reason }).catch((e) => logger.warn({ err: e.message }, '[ai-reply] handoff notify failed'));
  }
  return 'done';
}

// ---- anti-spam helpers (26-Sep-2026) -------------------------------------------------------------
// A newer message on the same thread is waiting to be answered, or has been: its job reads the whole
// conversation, so answering this one as well would send two replies. "Newer" is ARRIVAL order
// (created_at, the job and its message row share one transaction), not Meta's timestamp: a message
// Meta redelivers late must not be merged into a job that answered before it existed. The id breaks
// ties inside one webhook batch, so exactly one of them survives. Both sides are compared in the
// database, at full precision.
async function mergedIntoNewer(db, job) {
  const { rows } = await db.query(
    `SELECT 1 FROM anvatrix.ai_reply_jobs n
       JOIN anvatrix.ai_reply_jobs me ON me.id = $4 AND me.tenant_id = n.tenant_id
      WHERE n.tenant_id = $1 AND n.channel = $2 AND n.thread_key = $3 AND n.id <> me.id
        AND (n.created_at, n.id) > (me.created_at, me.id)
        AND n.status IN ('pending','processing','sending','error','done')
      LIMIT 1`,
    [job.tenant_id, job.channel, job.thread_key, job.id],
  );
  return rows.length > 0;
}

// Failures of the endpoint itself (unreachable, too slow, overloaded, wrong key or model), as opposed
// to one request the provider refused. Only these send the other queued customers to the holding line.
const ENDPOINT_DOWN_CODES = new Set(['network', 'timeout', 'provider', 'rate_limited', 'auth', 'quota', 'model_not_found',
  'llm_url_must_be_https', 'llm_private_address_blocked', 'llm_resolves_to_private_address', 'llm_invalid_url']);

// The model is still not answering and this customer already has their holding line: a person has to
// see this message. The chat goes to staff (as the holding line did), and staff are told again.
async function handToStaffAfterLlmFailure(tenantId, conv, agent, job, customer) {
  try {
    await adminPool.query(
      `UPDATE anvatrix.ai_conversations
          SET state = 'human', state_reason = 'handoff', state_changed_at = now(),
              resume_at = now() + ($3::int * INTERVAL '1 minute'), updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND state = 'ai'`,
      [tenantId, conv.id, Math.max(agent.human_pause_minutes || 120, 60)],
    );
  } catch (e) {
    logger.warn({ err: e.message, tenantId, jobId: job.id }, '[ai-reply] could not hand the chat to staff after an LLM failure');
  }
  await notifyHandoff(tenantId, job.customer_id, customer, { reason: 'llm_down' })
    .catch((e) => logger.warn({ err: e.message }, '[ai-reply] handoff notify failed'));
}

// Clear a passing "LLM not answering" stamp once the model answers again (never another message).
async function clearLlmError(tenantId, agentId) {
  try {
    await adminPool.query(
      `UPDATE anvatrix.ai_agents SET last_error = NULL, updated_at = now()
        WHERE tenant_id = $1 AND id = $2 AND last_error LIKE 'LLM not answering - %'`,
      [tenantId, agentId],
    );
    aiAgents.invalidate(tenantId, { resetHealth: false });
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[ai-reply] could not clear the agent error');
  }
}

// How many of the bot's recent WhatsApp messages to this customer asked for their details.
async function priorDetailAsks(db, tenantId, customerId) {
  const { rows } = await db.query(
    `SELECT content FROM anvatrix.customer_communications
      WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp' AND direction = 'outbound'
        AND metadata->>'sent_by' = 'ai_agent' AND status IN ('sent','delivered','read')
        AND created_at >= now() - INTERVAL '30 days'
      ORDER BY created_at DESC LIMIT 60`,
    [tenantId, customerId],
  );
  return aiReplyGuards.countDetailAsks(rows.map((r) => r.content));
}

// At most one holding line per conversation per AI_LLM_FALLBACK_COOLDOWN_HOURS. Unsure → stay quiet.
async function llmFallbackSentRecently(tenantId, customerId) {
  if (!customerId) return true;
  try {
    const { rows } = await adminPool.query(
      `SELECT 1 FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND channel = 'whatsapp' AND direction = 'outbound'
          AND metadata->>'sent_by' = 'ai_agent' AND metadata->'ai'->>'source' = 'llm_fallback'
          AND created_at >= now() - ($3::int * INTERVAL '1 hour')
        LIMIT 1`,
      [tenantId, customerId, config.ai.llmFallbackCooldownHours],
    );
    return rows.length > 0;
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[ai-reply] could not check for a recent holding message');
    return true;
  }
}

// How a send failure is read — the SAME rules for the first attempt and for the text fallback.
// uncertainSend: it may already be with Meta (our own deadline, a 408/5xx, a 2xx with no message id,
//   a socket that died after the request left) → never send it again.
// retryableSend: it provably never got there (a connect-phase reject, a 429 throttle, a 5xx, or an
//   error that never reached the provider at all: no code and no status) → retry.
function uncertainSend(err) {
  const code = err && err.code ? err.code : '';
  return code === 'timeout' || code === 'missing_message_id' || !!(err && err.outcomeUnknown);
}

function retryableSend(err) {
  if (!err || uncertainSend(err)) return false;
  if (err.code === 'network') return true;
  if (err.status && (err.status >= 500 || err.status === 429)) return true;
  return !err.code && !err.status; // never reached the provider (config / DB hiccup)
}

// 'sending' fence shared by every channel runtime: only this claim generation (attempts) may pass,
// and only while ai_conversations.state is still 'ai' (an operator may have pressed Pause AI or
// taken over during the LLM call). Returns 'ok' | 'paused' | 'stale'.
// Audit 26-Aug-2026 (P0-7). The `replay` proof used to be written only by fenceJob - i.e. AFTER the
// template resolution, which itself does database work. A process that died anywhere between the
// provider answering and that fence lost a reply the tenant had already been billed for, and the
// retry bought a second one. This checkpoint persists the finished answer as soon as it exists, so
// the retry replays instead of regenerating.
//
// Deliberately does NOT flip the status: the job stays 'processing' and every decision gate below
// still re-runs. It only records "this answer is already paid for". fenceJob writes the same values
// again when it claims the send, which is idempotent.
//
// Residual window (documented, not closed): a crash between the provider returning and THIS write.
// Closing it entirely would need a two-phase protocol with the provider, which none of them offer.
async function checkpointGeneratedReply(job, { replyText, agentId, conversationId, usageId, replySource = 'model', handoff = false, disclose = false }) {
  if (!(await replayColumnReady())) return; // pre-migration: fenceJob remains the only proof
  const params = [job.id, replyText, agentId, conversationId, usageId, Number(job.attempts)];
  let extra = '';
  if (await aiAgents.savingsColumnsReady(adminPool)) {
    params.push(replySource);
    extra = `, reply_source = $${params.length}`;
  }
  params.push(JSON.stringify({ handoff: !!handoff, disclose: !!disclose }));
  extra += `, replay = $${params.length}::jsonb`;
  try {
    await adminPool.query(
      `UPDATE anvatrix.ai_reply_jobs
          SET reply_text = $2, agent_id = $3, conversation_id = $4, usage_event_id = $5, updated_at = now()${extra}
        WHERE id = $1 AND status = 'processing' AND attempts = $6`,
      params,
    );
  } catch (e) {
    logger.warn({ err: e.message, jobId: job.id }, '[ai-reply] could not checkpoint the generated reply');
  }
}


async function fenceJob(job, { replyText, agentId, conversationId, usageId, replySource = 'model', handoff = false, disclose = false }) {
  const params = [job.id, replyText, agentId, conversationId, usageId, Number(job.attempts), job.channel, job.account_external_id || null];
  // P0-1: a job that lost (or never held) the conversation lease must not deliver, even if it has a
  // finished answer in hand. Skipped before the columns exist so the pre-migration path is unchanged.
  const leaseClause = (await leaseColumnsReady(adminPool))
    ? " AND c.processing_job_id = j.id AND c.lease_expires_at > now()"
    : '';
  let sourceSet = '';
  if (await aiAgents.savingsColumnsReady(adminPool)) {
    params.push(replySource);
    sourceSet = `, reply_source = $${params.length}`;
  }
  // Proof, written with the reply itself, that a finished answer is about to go out. A retry reads
  // this instead of buying the answer a second time.
  if (await replayColumnReady()) {
    params.push(JSON.stringify({ handoff: !!handoff, disclose: !!disclose }));
    sourceSet += `, replay = $${params.length}::jsonb`;
  }
  // Audit 26-Aug-2026 (P0-3). The fence used to verify only the CONVERSATION state, so an agent
  // switched off (or unbound from its channel) while the model was writing still sent its answer:
  // the decision block had read the agent from a 60s per-process cache and nothing re-checked it.
  // The authoritative DB row is re-read HERE, in the same atomic statement that claims the send.
  const fence = await adminPool.query(
    `UPDATE anvatrix.ai_reply_jobs j
        SET status = 'sending', reply_text = $2, agent_id = $3, conversation_id = $4, usage_event_id = $5, updated_at = now()${sourceSet}
       FROM anvatrix.ai_conversations c, anvatrix.ai_agents a
      WHERE j.id = $1 AND j.status = 'processing' AND j.attempts = $6
        AND c.id = $4 AND c.tenant_id = j.tenant_id AND c.state = 'ai'
        AND a.id = $3 AND a.tenant_id = j.tenant_id AND a.enabled = TRUE
        AND EXISTS (
          SELECT 1 FROM anvatrix.ai_agent_channels ch
           WHERE ch.agent_id = a.id AND ch.tenant_id = a.tenant_id
             AND ch.channel = $7 AND ch.enabled = TRUE
             AND (ch.account_external_id IS NULL OR ch.account_external_id = $8::text)
        )${leaseClause}`,
    params,
  );
  if (fence.rowCount > 0) return 'ok';
  // Say WHICH gate closed, so the skip reason an admin reads is the truth rather than a guess.
  const { rows } = await adminPool.query(
    `SELECT j.status, j.attempts,
            (a.id IS NOT NULL AND a.enabled) AS agent_live,
            EXISTS (
              SELECT 1 FROM anvatrix.ai_agent_channels ch
               WHERE ch.agent_id = $2 AND ch.tenant_id = j.tenant_id
                 AND ch.channel = $3 AND ch.enabled = TRUE
                 AND (ch.account_external_id IS NULL OR ch.account_external_id = $4::text)
            ) AS channel_live
       FROM anvatrix.ai_reply_jobs j
       LEFT JOIN anvatrix.ai_agents a ON a.id = $2 AND a.tenant_id = j.tenant_id
      WHERE j.id = $1`,
    [job.id, agentId, job.channel, job.account_external_id || null],
  );
  const j = rows[0];
  if (!j || j.status !== 'processing' || Number(j.attempts) !== Number(job.attempts)) return 'stale';
  if (j.agent_live !== true || j.channel_live !== true) return 'agent_disabled';
  if (leaseClause) {
    const held = await adminPool.query(
      `SELECT 1 FROM anvatrix.ai_conversations
        WHERE id = $1 AND processing_job_id = $2 AND lease_expires_at > now()`,
      [conversationId, job.id],
    );
    if (!held.rows.length) return 'stale'; // somebody else owns the thread now
  }
  return 'paused';
}

async function ledgerWhatsAppReply({ tenantId, job, agent, conv, sent, replyText, provider, model, handoff, disclose, replySource = 'model', faq = null, capture = {}, templateSend = null, templateAction = null, templateOutcome = null, readUpto = null }) {
  await withTenant({ tenantId, role: 'super_admin' }, async (db) => {
    // Details the customer stated go onto the CRM record (only where it is still blank).
    // SAVEPOINT-isolated: the reply is ALREADY OUT, and in Postgres one failing statement aborts the
    // whole transaction — without this, a bad capture value would dead-letter a delivered message.
    let written = {};
    await db.query('SAVEPOINT ai_capture');
    try {
      written = await aiActions.applyCapture(db, { tenantId, customerId: job.customer_id, agent, capture });
      if (Object.keys(capture).length) {
        await db.query(
          `UPDATE anvatrix.ai_conversations SET captured = COALESCE(captured, '{}'::jsonb) || $2::jsonb, updated_at = now() WHERE id = $1`,
          [conv.id, JSON.stringify(capture)],
        );
      }
      await db.query('RELEASE SAVEPOINT ai_capture');
    } catch (e) {
      await db.query('ROLLBACK TO SAVEPOINT ai_capture').catch(() => {});
      written = {};
      logger.warn({ err: e.message, tenantId, jobId: job.id }, '[ai-reply] capture not written');
    }
    // OUTSIDE that savepoint: this row is the only proof in ai_reply_jobs that a paid template went
    // out, so a failed capture must never take it down with itself. Guarded, because a missing column
    // here would abort the ledger of a message that is already delivered.
    if (await aiAgents.actionColumnsReady(db)) await db.query(
      'UPDATE anvatrix.ai_reply_jobs SET captured = $2::jsonb, action = $3::jsonb WHERE id = $1',
      [job.id, JSON.stringify({ ...capture, ...(Object.keys(written).length ? { _saved: Object.keys(written) } : {}) }),
        templateSend ? JSON.stringify({ type: 'template', name: templateSend.name, language: templateSend.language, status: 'sent' })
          : (templateAction ? JSON.stringify({ type: 'template', name: templateAction.name, status: 'skipped', reason: (templateOutcome && templateOutcome.reason) || 'unknown' }) : null)],
    );
    const { rows } = await db.query(
      `INSERT INTO anvatrix.customer_communications (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
       VALUES ($1, $2, 'whatsapp', 'outbound', 'sent', $3, $4, $5) RETURNING id, created_at`,
      [tenantId, job.customer_id, templateSend ? templateSend.rendered || replyText : replyText, sent.messageId || null,
        JSON.stringify({
          sent_by: 'ai_agent',
          ...(templateSend ? { template_name: templateSend.name, template_language: templateSend.language } : {}),
          ai: {
            agent_id: agent.id, job_id: job.id, provider, model, handoff, disclosure: disclose, source: replySource,
            // The newest message this reply had read (aiReplyGuards.inReadingOrder).
            ...(readUpto ? { read_upto: readUpto } : {}),
            ...(Object.keys(capture).length ? { capture } : {}),
            ...(faq ? { faq: { doc_id: faq.docId, title: faq.title, question: faq.question, method: faq.method, score: Math.round(faq.score * 1000) / 1000 } } : {}),
          },
        })],
    );
    const logged = rows[0];
    // Meta bills a template under ITS category (Day 77) — free-form inside the service window is
    // 'service'. Mirrors routes/messages.js so an agent's send lands in the same cost ledger.
    const costCategory = templateSend ? (String(templateSend.category || '').toLowerCase() || 'service') : 'service';
    await recordCost(db, { tenantId, customerId: job.customer_id, commId: logged.id, commCreatedAt: logged.created_at, category: costCategory, provider: sent.provider || 'cloud_api' });
    await db.query(
      `UPDATE anvatrix.ai_conversations
          SET last_ai_reply_at = now(), ai_reply_count = ai_reply_count + 1,
              disclosure_sent_at = COALESCE(disclosure_sent_at, CASE WHEN $2::boolean THEN now() ELSE NULL END),
              state = CASE WHEN $3::boolean THEN 'human' ELSE state END,
              state_reason = CASE WHEN $3::boolean THEN 'handoff' ELSE state_reason END,
              state_changed_at = CASE WHEN $3::boolean THEN now() ELSE state_changed_at END,
              resume_at = CASE WHEN $3::boolean THEN now() + ($4::int * INTERVAL '1 minute') ELSE resume_at END,
              updated_at = now()
        WHERE id = $1`,
      [conv.id, disclose, handoff, Math.max(agent.human_pause_minutes || 120, 60)],
    );
  });
}

// Handoff → in-app notification for the assigned agent (or every admin). Best effort, post-commit.
// reason: 'human' (asked for a person), 'call' (asked for a call), 'llm_down' (the model could not
// answer), 'details' (the agent may not ask for the customer's details again and had nothing else).
const HANDOFF_COPY = {
  human: { title: 'Customer wants a human', body: (n) => `${n} asked to talk to a person on WhatsApp — the AI agent has paused.` },
  call: { title: 'Customer asked for a call', body: (n) => `${n} asked for a call on WhatsApp. Please call them — the AI agent has paused this chat.` },
  llm_down: { title: 'AI agent could not answer', body: (n) => `${n} is waiting on WhatsApp and the AI model is not answering. The agent sent a holding message and paused this chat — please reply.` },
  details: { title: 'AI agent needs a person', body: (n) => `The AI agent needs a person to take ${n}'s details on WhatsApp — it has paused this chat.` },
};
async function notifyHandoff(tenantId, customerId, customer, { reason = 'human' } = {}) {
  const { rows } = await adminPool.query('SELECT assigned_agent_id FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2', [tenantId, customerId]);
  let userIds = rows[0] && rows[0].assigned_agent_id ? [rows[0].assigned_agent_id] : [];
  if (!userIds.length) {
    const admins = await adminPool.query(`SELECT id FROM anvatrix.users WHERE tenant_id = $1 AND is_active = TRUE AND role IN ('super_admin','admin') LIMIT 5`, [tenantId]);
    userIds = admins.rows.map((r) => r.id);
  }
  const name = (customer && customer.name) || 'A customer';
  const copy = HANDOFF_COPY[reason] || HANDOFF_COPY.human;
  for (const userId of userIds) {
    // eslint-disable-next-line no-await-in-loop
    await adminPool.query(
      `INSERT INTO anvatrix.notifications (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
       VALUES ($1, $2, 'ai.handoff', $3, $4, $5, $6, 'HIGH')`,
      [tenantId, userId, copy.title, copy.body(name),
        `anvatrix://customers/${customerId}`, JSON.stringify({ customer_id: customerId, channel: 'whatsapp', reason })],
    ).catch(() => {});
  }
}

// ---- loop --------------------------------------------------------------------------------------
async function processOne(job) {
  if (job.terminal) return job.status;
  try {
    return await runJob(job);
  } finally {
    // P0-1: hand the thread back whatever happened - done, skipped, deferred, dead or thrown.
    // lease_expires_at is only the backstop for a process that dies before reaching here.
    await releaseConversationLease(job);
    // P0-2: and give back any headroom the runtime was thrown off before it could release.
    // A no-op on every path that already settled its own claim.
    await settleBudget(job).catch(() => {});
  }
}

async function runJob(job) {
  try {
    if (job.channel === 'whatsapp') return await processWhatsApp(job);
    if (socialRuntime) return await socialRuntime(job, { skipJob, settleQuiet, supersededBy, stoppedSince, storedReply, failJob, finishJob, fenceJob, checkpointGeneratedReply, lockConversation, acquireConversationLease, claimBudget, settleBudget, quietReason, repliesToday, setConversationState, markAgentError, secretsUnavailable, persistCustomerStop, DEAD_CODES });
    return await skipJob(job, 'channel_runtime_unavailable');
  } catch (e) {
    logger.error({ err: e.message, jobId: job.id, tenantId: job.tenant_id }, '[ai-reply] job crashed');
    return failJob(job, e);
  }
}

async function tick(opts = {}) {
  if (running) return 0;
  running = true;
  let handled = 0;
  try {
    if (!(await aiAgents.tablesReady(adminPool))) return 0;
    for (let i = 0; i < (opts.limit || config.ai.batchLimit); i += 1) {
      // eslint-disable-next-line no-await-in-loop
      const job = await claimOne(opts.tenantId, { force: opts.force === true });
      if (!job) break;
      // eslint-disable-next-line no-await-in-loop
      await processOne(job);
      handled += 1;
    }
    return handled;
  } finally {
    running = false;
  }
}

// Post-commit wake from the inbound path: run a drain right away instead of waiting for the interval.
function kick() {
  if (!timer || kickTimer) return;
  kickTimer = setTimeout(() => {
    kickTimer = null;
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[ai-reply] kick tick crash'));
    active.finally(() => { active = null; });
  }, 50);
  kickTimer.unref();
}

function start() {
  if (timer || !config.ai.enabled) return;
  timer = setInterval(() => {
    if (running) return;
    active = tick().catch((e) => logger.error({ err: e.message }, '[ai-reply] tick crash'));
    active.finally(() => { active = null; });
  }, config.ai.sweepIntervalMs);
  timer.unref();
  logger.info({ everyMs: config.ai.sweepIntervalMs, batchLimit: config.ai.batchLimit }, '[ai-reply] sweeper started');
}

async function stop() {
  if (timer) { clearInterval(timer); timer = null; }
  if (kickTimer) { clearTimeout(kickTimer); kickTimer = null; }
  const inFlight = active;
  if (inFlight) { try { await inFlight; } catch { /* logged */ } }
  running = false;
}

module.exports = {
  tick, start, stop, kick, claimOne, processOne, setSocialRuntime, lockConversation, setConversationState,
  // exposed for tests
  quietReason, whatsappHistory, isHumanSend, fenceJob, checkpointGeneratedReply, deferUntil, isDeferrable, settleQuiet, storedReply,
  acquireConversationLease, releaseConversationLease, leaseColumnsReady, claimBudget, settleBudget,
};
