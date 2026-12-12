'use strict';
// ============================================================================
// AI agents — Facebook Messenger / Instagram DM runtime (22-Aug-2026). Registered with
// jobs/aiReplySweeper.js (setSocialRuntime) so the ONE reply queue drains every channel.
// Per job: thread (scope-free select) → connection → socialThreadCapabilities (24h standard
// messaging window, permissions, token) → conversation state / human takeover / caps → STOP /
// handover words → budget → LLM (outside any txn) → socialOutbound.claim fence (idempotency key
// `ai:<provider mid>`) → Graph send (messaging_type RESPONSE) → markSent + materializeReply +
// stamp raw_payload.sent_by = 'ai_agent' → usage + conversation + job done.
// Echo events for the AI reply are consumed by socialEventSweeper (same external id) — never
// re-enqueued (materialize only enqueues inbound DMs).
// ============================================================================
const { adminPool } = require('../db');
const logger = require('../logger');
const realtime = require('./realtime');
const socialOutbound = require('./socialOutbound');
const channelConnections = require('./channelConnections');
const metaGraph = require('./metaGraph');
const aiAgents = require('./aiAgents');
const aiKnowledge = require('./aiKnowledge');
const aiActions = require('./aiActions');
const aiReplyGuards = require('./aiReplyGuards');
const { LlmError } = require('./llm');
const aiReplySweeper = require('../jobs/aiReplySweeper');

// routes/social.js owns socialThreadCapabilities; required lazily to avoid a module cycle.
function capabilitiesFor(thread, connectionStatus) {
  // eslint-disable-next-line global-require
  const social = require('../routes/social');
  return social.socialThreadCapabilities(thread, connectionStatus);
}

async function threadForReply(tenantId, threadId) {
  const { rows } = await adminPool.query(
    `SELECT t.id,t.platform,t.channel_kind,t.external_thread_key,t.context,t.customer_id,
            i.external_user_id,i.display_name AS identity_name,inbound_activity.last_inbound_at,
            COALESCE(cc.external_account_id,t.context->>'account_external_id') AS external_account_id,
            cc.status AS connection_status,
            cc.scopes AS connection_scopes,
            cc.subscribed_fields AS connection_subscribed_fields,
            cc.capabilities AS connection_capabilities,
            cc.last_error AS connection_last_error,
            (cc.page_token_enc IS NOT NULL) AS connection_token_set
       FROM anvatrix.social_threads t
       JOIN anvatrix.social_identities i ON i.id=t.identity_id AND i.tenant_id=t.tenant_id
       LEFT JOIN anvatrix.channel_connections cc
         ON cc.tenant_id=t.tenant_id AND cc.platform=t.platform
        AND cc.external_account_id=t.context->>'account_external_id'
       LEFT JOIN LATERAL (
         SELECT MAX(sm.occurred_at) AS last_inbound_at
           FROM anvatrix.social_messages sm
          WHERE sm.tenant_id=t.tenant_id AND sm.thread_id=t.id AND sm.direction='inbound'
       ) inbound_activity ON TRUE
      WHERE t.tenant_id=$1 AND t.id=$2`,
    [tenantId, threadId],
  );
  return rows[0] || null;
}

// Meta's send limits are not the same on both platforms: Instagram caps message.text at 1000,
// Messenger at 2000. Sending 1400 characters to Instagram is a hard 400, not a truncation.
function textBudgetFor(platform) { return platform === 'instagram' ? 1000 : 2000; }

// Trim on a word boundary and never in the middle of an emoji: Array.from walks code points, where
// String.slice would split a surrogate pair and produce invalid UTF-8.
function trimTo(text, budget) {
  const chars = Array.from(String(text || ''));
  if (chars.length <= budget) return String(text || '');
  const cut = chars.slice(0, budget).join('');
  const lastSpace = cut.lastIndexOf(' ');
  return (lastSpace > budget * 0.6 ? cut.slice(0, lastSpace) : cut).trimEnd();
}

async function socialHistory(tenantId, threadId, limit) {
  const { rows } = await adminPool.query(
    `SELECT sm.direction, sm.body, sm.message_type, sm.occurred_at,
            COALESCE(sm.raw_payload->>'sent_by', o.request_payload->>'sent_by') AS sent_by,
            -- WHO sent it. The webhook echo can win the ON CONFLICT race and leave sm.sent_by_user_id
            -- NULL, so the operation is the authority on a person having pressed send.
            COALESCE(sm.sent_by_user_id, o.sent_by_user_id) AS human_user_id,
            -- our own AUTOMATED message coming back to us: we created the operation and no CRM user
            -- was behind it. A person's reply typed in the Anvatrix inbox is an operation too, and
            -- must NOT be filtered out here — that is what muted every handed-off thread.
            (o.request_payload IS NOT NULL AND o.sent_by_user_id IS NULL) AS ours,
            -- an edit / unsend event, not a reply (the sender is usually the CUSTOMER)
            (sm.raw_payload ? 'mutation') AS is_mutation
       FROM anvatrix.social_messages sm
       LEFT JOIN LATERAL (
         SELECT op.request_payload, op.sent_by_user_id FROM anvatrix.social_outbound_operations op
          WHERE op.tenant_id = sm.tenant_id AND op.external_message_id = sm.external_message_id
            AND sm.direction = 'outbound' AND sm.external_message_id IS NOT NULL
          ORDER BY op.created_at DESC LIMIT 1
       ) o ON TRUE
      WHERE sm.tenant_id=$1 AND sm.thread_id=$2
        AND sm.message_type IN ('text','media','postback','story_reply','mention','system')
        AND COALESCE(sm.raw_payload->>'is_deleted','false') <> 'true'
      ORDER BY sm.occurred_at DESC, sm.id DESC
      LIMIT $3`,
    [tenantId, threadId, limit],
  );
  // rows are newest-first: pick the LATEST send a PERSON actually made. Never our own agent, never
  // our own echo, never an edit/unsend event, and never an unattributable empty body — Instagram
  // and Messenger put all of those on the business side of the thread, and treating them as a human
  // takeover is what muted the agent for two hours after its first reply (23-Aug-2026).
  // CONFIRMED = a CRM user pressed send. Anything else is a guess, and guesses yield (see below).
  const human = rows.find((r) => r.direction === 'outbound'
    && r.sent_by !== 'ai_agent'
    && r.ours !== true
    && r.is_mutation !== true
    && (r.human_user_id != null || String(r.body || '').trim() !== ''));
  const turns = [...rows].reverse().map((r) => ({
    role: r.direction === 'inbound' ? 'user' : 'assistant',
    content: r.body && r.body.trim() ? r.body.trim()
      : (r.message_type === 'mention' ? '[customer mentioned you in their Instagram story]'
        : `[customer sent a ${r.message_type === 'media' ? 'photo or file' : r.message_type}]`),
  }));
  // The context window is about what the MODEL reads. Whether a colleague is in this chat is a
  // different question, and must not fall out of view because the customer wrote twenty more lines.
  if (!human) {
    const { rows: recent } = await adminPool.query(
      `SELECT sm.occurred_at, COALESCE(sm.sent_by_user_id, o.sent_by_user_id) AS human_user_id
         FROM anvatrix.social_messages sm
         LEFT JOIN LATERAL (
           SELECT op.request_payload, op.sent_by_user_id FROM anvatrix.social_outbound_operations op
            WHERE op.tenant_id = sm.tenant_id AND op.external_message_id = sm.external_message_id
              AND sm.external_message_id IS NOT NULL
            ORDER BY op.created_at DESC LIMIT 1
         ) o ON TRUE
        WHERE sm.tenant_id = $1 AND sm.thread_id = $2 AND sm.direction = 'outbound'
          AND sm.occurred_at > now() - INTERVAL '7 days'
          AND COALESCE(sm.raw_payload->>'sent_by', o.request_payload->>'sent_by') IS DISTINCT FROM 'ai_agent'
          AND NOT (sm.raw_payload ? 'mutation')
          AND NOT (o.request_payload IS NOT NULL AND o.sent_by_user_id IS NULL)
          AND (sm.sent_by_user_id IS NOT NULL OR o.sent_by_user_id IS NOT NULL OR COALESCE(sm.body, '') <> '')
        ORDER BY sm.occurred_at DESC LIMIT 1`,
      [tenantId, threadId],
    );
    if (recent[0]) {
      return { turns, humanReplyAt: recent[0].occurred_at, humanReplyConfident: recent[0].human_user_id != null };
    }
  }
  return {
    turns,
    humanReplyAt: human ? human.occurred_at : null,
    humanReplyConfident: !!(human && human.human_user_id),
  };
}

async function withAdminTxn(fn) {
  const client = await adminPool.connect();
  try {
    await client.query('BEGIN');
    const out = await fn(client);
    await client.query('COMMIT');
    return out;
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    throw e;
  } finally {
    client.release();
  }
}

async function notifyHandoff(tenantId, thread, agent) {
  const { rows } = await adminPool.query(
    `SELECT id FROM anvatrix.users WHERE tenant_id = $1 AND is_active = TRUE AND role IN ('super_admin','admin') LIMIT 5`,
    [tenantId],
  );
  const name = thread.identity_name || 'A customer';
  const platform = thread.platform === 'instagram' ? 'Instagram' : 'Facebook';
  for (const u of rows) {
    // eslint-disable-next-line no-await-in-loop
    await adminPool.query(
      `INSERT INTO anvatrix.notifications (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
       VALUES ($1, $2, 'ai.handoff', $3, $4, $5, $6, 'HIGH')`,
      [tenantId, u.id, 'Customer wants a human', `${name} asked to talk to a person on ${platform} — ${agent.name} has paused.`,
        `anvatrix://social/inbox/${thread.id}`, JSON.stringify({ thread_id: thread.id, channel: thread.platform })],
    ).catch(() => {});
  }
}

async function processSocial(job, h) {
  const tenantId = job.tenant_id;
  const agent = await aiAgents.resolveAgent(tenantId, job.channel, job.account_external_id);
  if (!agent) return h.skipJob(job, 'no_agent');
  if (!job.social_thread_id) return h.skipJob(job, 'no_thread', { agent_id: agent.id });
  if (aiAgents.detectStopInbound(job.inbound_type, job.inbound_text)) {
    // No WhatsApp consent to withdraw here — a DM stop pauses the conversation, and an unclear one
    // also puts it in front of a person.
    const clear = aiAgents.detectStopOptOut(job.inbound_type, job.inbound_text);
    await h.persistCustomerStop(job, agent, { whatsapp: false, ambiguous: !clear });
    return h.skipJob(job, clear ? 'stop_keyword' : 'stop_keyword_unclear', { agent_id: agent.id });
  }

  const thread = await threadForReply(tenantId, job.social_thread_id);
  if (!thread) return h.skipJob(job, 'thread_missing', { agent_id: agent.id });
  const conn = await channelConnections.resolveByAccount(thread.platform, thread.external_account_id);
  if (!conn || conn.tenantId !== tenantId || !conn.connectionId || !conn.pageToken || conn.status !== 'active') {
    return h.settleQuiet(job, 'blocked:connection_not_ready', null, agent, { agent_id: agent.id });
  }
  const capabilities = capabilitiesFor(thread, conn.status);
  if (!capabilities.canReply || !capabilities.messagingSurface) {
    return h.skipJob(job, `blocked:${capabilities.replyBlocker || 'reply_not_supported'}`, { agent_id: agent.id });
  }

  const history = await socialHistory(tenantId, thread.id, Math.max(2, agent.max_context_messages || 20));
  const decision = await withAdminTxn(async (db) => {
    const conv = await h.lockConversation(db, { tenantId, channel: job.channel, threadKey: String(thread.id), customerId: thread.customer_id || null, agentId: agent.id });
    if (await h.supersededBy(db, job, conv)) return { skip: 'superseded', conv };
    // Audit 26-Aug-2026 (P0-1): Messenger and Instagram threads take the SAME conversation lease as
    // WhatsApp - one job generates and sends per thread, the rest wait their turn.
    if (!(await h.acquireConversationLease(db, conv, job))) return { skip: 'conversation_busy', conv };
    const quiet = await h.quietReason(db, conv, agent, {
      humanReplyAt: history.humanReplyAt,
      humanReplyConfident: history.humanReplyConfident,
      inboundAt: job.inbound_at,
    });
    if (quiet) return { skip: quiet, conv };
    // The platform ceiling (AI_MAX_REPLIES_PER_DAY_CEILING) caps every agent: a loop safety net.
    if ((await h.repliesToday(db, conv)) >= aiReplyGuards.effectiveDailyCap(agent)) return { skip: 'daily_reply_cap', conv };
    const handoff = agent.handoff_enabled && aiAgents.detectHandoffKeyword(job.inbound_text, agent.handoff_keywords);
    return { conv, handoff };
  });
  if (decision.skip) return h.settleQuiet(job, decision.skip, decision.conv, agent, { agent_id: agent.id, conversation_id: decision.conv.id });

  const conv = decision.conv;
  const textBudget = textBudgetFor(thread.platform);
  const business = agent.business_name || null;
  let replyText;
  let handoff = decision.handoff;
  let usageId = null;
  let model = agent.model;
  let provider = agent.provider;
  let replySource = 'model';
  let faq = null;
  let modelCalled = false;
  let capture = {};
  const stored = h.storedReply(job);
  if (stored) {
    // Already generated and already billed on a previous attempt; only the send failed.
    replyText = stored.text;
    handoff = stored.handoff;
    replySource = stored.source;
    usageId = job.usage_event_id || null;
    logger.info({ tenantId, jobId: job.id, attempts: job.attempts }, '[ai-social] replaying the reply this job already paid for');
  } else if (handoff) {
    replyText = (agent.handoff_message && agent.handoff_message.trim()) || aiAgents.defaultHandoffMessage(business);
  } else {
    const budget = await aiAgents.budgetStatus(adminPool, agent);
    // FREE PATH FIRST — see jobs/aiReplySweeper.js: a matching FAQ is answered without any model call.
    if (agent.faq_direct_answer && agent.knowledge_enabled && job.inbound_text) {
      const disclosureLen = agent.disclosure_enabled && !conv.disclosure_sent_at
        ? ((agent.disclosure_text && agent.disclosure_text.trim()) || aiAgents.defaultDisclosure(business)).length + 2
        : 0;
      faq = await aiKnowledge.directAnswer(adminPool, {
        tenantId, agentId: agent.id, question: job.inbound_text, allowEmbedding: !budget.blocked,
        maxAnswerChars: textBudget - disclosureLen, // Instagram 1000 / Messenger 2000
        usage: { conversationId: conv.id, customerId: thread.customer_id || null, jobId: job.id },
      }).catch((e) => { logger.warn({ err: e.message, tenantId }, '[ai-social] FAQ match failed'); return null; });
    }
    if (faq) {
      replyText = faq.answer;
      replySource = 'faq';
      const usage = await aiAgents.recordUsage(adminPool, {
        tenantId, agentId: agent.id, conversationId: conv.id, customerId: thread.customer_id || null, jobId: job.id,
        feature: 'reply', provider, model, usage: {}, answerSource: 'faq',
      });
      usageId = usage.id;
    } else {
      // Audit 26-Aug-2026 (P0-2): Messenger and Instagram reserve headroom exactly like WhatsApp -
      // the cap is per AGENT, and an agent bound to all three channels must not be able to cross it
      // by answering on two of them at once.
      const reservation = await h.claimBudget(job, agent, {
        feature: 'reply',
        jobId: job.id,
        estTokensIn: Math.min(8000, Math.round(String(job.inbound_text || '').length / 3) + 600),
      });
      if (!reservation.ok) {
        return h.settleQuiet(job, `budget:${reservation.blocked}`, conv, agent, { agent_id: agent.id, conversation_id: conv.id });
      }
      let secrets;
      try {
        secrets = await aiAgents.agentSecrets(tenantId, agent.id);
      } catch (e) {
        await h.settleBudget(job);
        return h.secretsUnavailable(job, agent, e);
      }
      const knowledge = agent.knowledge_enabled && job.inbound_text
        ? await aiKnowledge.retrieve(adminPool, { tenantId, agentId: agent.id, query: job.inbound_text }).catch(() => [])
        : [];
      let reply;
      try {
        reply = await aiAgents.generateReply({
          agent, secrets,
          history: history.turns.length ? history.turns : [{ role: 'user', content: job.inbound_text || '[message]' }],
          context: { channel: job.channel, businessName: business, customer: thread.identity_name ? { name: thread.identity_name } : null, summary: conv.summary, knowledge, now: new Date() },
        });
      } catch (e) {
        const err = e instanceof LlmError ? e : new LlmError(e.message, { code: typeof e.code === 'string' ? e.code : 'provider', retryable: false });
        const dead = h.DEAD_CODES.has(err.code) || (err.code === 'timeout' && Number(job.attempts) >= 2);
        await aiAgents.recordUsage(adminPool, { tenantId, agentId: agent.id, conversationId: conv.id, customerId: thread.customer_id || null, jobId: job.id, feature: 'reply', provider, model, status: 'error', error: `${err.code}: ${err.detail || err.message}` });
        await h.settleBudget(job);
        if (dead) await h.markAgentError(tenantId, agent.id, `${err.code}: ${err.detail || err.message}`);
        return h.failJob(job, `${err.code}: ${err.detail || err.message}`, { dead });
      }
      modelCalled = true;
      model = reply.model || model;
      provider = reply.provider || provider;
      const usage = await aiAgents.recordUsage(adminPool, { tenantId, agentId: agent.id, conversationId: conv.id, customerId: thread.customer_id || null, jobId: job.id, feature: 'reply', provider, model, usage: reply.usage, latencyMs: reply.latencyMs });
      await h.settleBudget(job);
      usageId = usage.id;
      handoff = agent.handoff_enabled !== false && reply.handoff;
      capture = reply.capture || {};
      replyText = reply.text;
      if (!replyText) {
        if (!handoff) return aiAgents.emptyReplySkip(job, agent, conv, usageId, reply, h.skipJob, h.markAgentError);
        replyText = (agent.handoff_message && agent.handoff_message.trim()) || aiAgents.defaultHandoffMessage(business);
      } else if (handoff) {
        replyText = `${replyText}\n\n${(agent.handoff_message && agent.handoff_message.trim()) || aiAgents.defaultHandoffMessage(business)}`;
      }
    }
  }
  const disclose = stored ? stored.disclose : (agent.disclosure_enabled && !conv.disclosure_sent_at);
  if (disclose && !stored) replyText = `${(agent.disclosure_text && agent.disclosure_text.trim()) || aiAgents.defaultDisclosure(business)}\n\n${replyText}`;
  replyText = trimTo(replyText, textBudget);

  // Audit 26-Aug-2026 (P0-7): Messenger and Instagram checkpoint the finished answer too - the
  // provider was already billed, so a crash before the fence must not buy a second one.
  if (!stored && modelCalled) {
    await h.checkpointGeneratedReply(job, {
      replyText, agentId: agent.id, conversationId: conv.id, usageId, replySource, handoff, disclose,
    });
  }

  // Fence the job (this claim generation, conversation still 'ai'), then claim the durable outbound
  // operation. The key carries the attempt: a definite rejection (rate limit) leaves a terminal op
  // behind, and the retry must be able to claim a fresh one; uncertain outcomes never retry.
  const fenced = await h.fenceJob(job, { replyText, agentId: agent.id, conversationId: conv.id, usageId, replySource, handoff, disclose });
  if (fenced === 'paused') return h.skipJob(job, 'paused_before_send', { agent_id: agent.id, conversation_id: conv.id });
  // Audit 26-Aug-2026 (P0-3): the agent was switched off, or unbound from this Page/IG account,
  // while the model was writing. Messenger and Instagram must fail closed exactly like WhatsApp.
  if (fenced === 'agent_disabled') return h.skipJob(job, 'agent_disabled_before_send', { agent_id: agent.id, conversation_id: conv.id });
  if (fenced !== 'ok') return 'skipped';
  // A STOP that arrived while the model was writing is still only a queued job — answering over it
  // would be the last thing this customer hears from us.
  if (await h.stoppedSince(adminPool, job)) {
    await h.persistCustomerStop(job, agent, { whatsapp: false, ambiguous: false });
    return h.skipJob(job, 'blocked:stop_after_inbound', { agent_id: agent.id, conversation_id: conv.id });
  }
  const idempotencyKey = `ai:${String(job.external_message_id).replace(/[^A-Za-z0-9._:-]/g, '_')}:a${Number(job.attempts)}`.slice(0, 255).padEnd(8, '0');
  const claimed = await socialOutbound.claim({
    tenantId, threadId: thread.id, idempotencyKey, requestHash: 'ai-reply', actionKind: 'reply', sentByUserId: null,
    requestPayload: {
      connection_id: conn.connectionId, platform: thread.platform, channel_kind: thread.channel_kind, messaging_surface: true,
      message_type: 'text', body: replyText, sender_external_id: thread.external_account_id, recipient_external_id: thread.external_user_id,
      parent_external_id: null, target_external_id: thread.external_user_id, target_message_id: null, sent_by: 'ai_agent', ai_agent_id: agent.id, ai_source: replySource,
    },
  });
  if (!claimed || claimed.kind !== 'execute') {
    const replayedSent = claimed && claimed.operation && claimed.operation.status === 'sent';
    if (replayedSent) {
      await h.finishJob(job.id, { status: 'done', reply_external_id: claimed.operation.external_message_id || null });
      return 'done';
    }
    await adminPool.query(`UPDATE anvatrix.ai_reply_jobs SET status = 'processing', updated_at = now() WHERE id = $1`, [job.id]);
    return h.failJob(job, `outbound_${claimed ? claimed.kind : 'claim_missing'}`);
  }
  const operation = claimed.operation;
  let result;
  try {
    result = thread.platform === 'facebook'
      ? await metaGraph.sendFacebookMessage(thread.external_account_id, thread.external_user_id, replyText, conn.pageToken)
      : await metaGraph.sendInstagramMessage(thread.external_account_id, thread.external_user_id, replyText, conn.pageToken, {
        authVariant: conn.authVariant,
        facebookPageId: (conn.capabilities && conn.capabilities.facebook_page_id) || null,
      });
  } catch (error) {
    if (error && (error.outcomeUnknown === true || error.code === 'timeout')) {
      // Meta may have delivered the DM after our deadline: record the op as uncertain (the echo
      // consumer correlates it) and never send again.
      await socialOutbound.markUncertain({ tenantId, operationId: operation.id, providerResponse: { error: String(error.message || 'outcome_unknown').slice(0, 300) }, lastError: 'send_outcome_uncertain' }).catch(() => {});
      await h.finishJob(job.id, { status: 'dead', last_error: `send_outcome_uncertain: ${String(error.message || '').slice(0, 200)}` });
      return 'dead';
    }
    const tokenError = metaGraph.isTokenError(error);
    const rateLimited = error.status === 429 || error.isTransient === true || [1, 2, 4, 17, 32, 613].includes(error.code);
    const windowClosed = error.code === 10 && error.subcode === 2018278;
    const body = tokenError ? { error: 'social_token_expired' } : rateLimited ? { error: 'social_provider_rate_limited' } : windowClosed ? { error: 'messaging_window_closed' } : { error: 'social_provider_rejected' };
    await socialOutbound.markRejected({ tenantId, operationId: operation.id, responseCode: rateLimited ? 429 : 409, responseBody: body, lastError: String(error.message || body.error).slice(0, 300) }).catch(() => {});
    if (tokenError && thread.external_account_id) {
      await channelConnections.markStatusByAccount(thread.platform, thread.external_account_id, 'token_expired', error.message, { tenantId, connectionId: conn.connectionId, tokenGeneration: conn.tokenGeneration }).catch(() => {});
    }
    await adminPool.query(`UPDATE anvatrix.ai_reply_jobs SET status = 'processing', updated_at = now() WHERE id = $1`, [job.id]);
    if (windowClosed) return h.skipJob(job, 'blocked:messaging_window_closed', { agent_id: agent.id, conversation_id: conv.id });
    return h.failJob(job, `send:${body.error}: ${error.message}`, { dead: !rateLimited });
  }
  const providerId = result && (result.message_id || result.id);
  if (!providerId) {
    await socialOutbound.markUncertain({ tenantId, operationId: operation.id, providerResponse: result || {}, lastError: 'provider_message_id_missing' }).catch(() => {});
    await h.finishJob(job.id, { status: 'dead', last_error: 'send_outcome_uncertain' });
    return 'dead';
  }
  const externalId = String(providerId);
  await socialOutbound.markSent({ tenantId, operationId: operation.id, responseCode: 201, responseBody: { id: externalId, sent: true, sent_by: 'ai_agent' }, providerResponse: result, externalMessageId: externalId });
  const materialized = await socialOutbound.materializeReply(operation.id).catch((e) => {
    logger.warn({ err: e.message, operationId: operation.id, tenantId }, '[ai-social] reply sent; local reconciliation deferred');
    return null;
  });
  await adminPool.query(
    `UPDATE anvatrix.social_messages SET raw_payload = COALESCE(raw_payload, '{}'::jsonb) || $3::jsonb
      WHERE tenant_id = $1 AND platform = $2 AND external_message_id = $4`,
    [tenantId, thread.platform, JSON.stringify({
      sent_by: 'ai_agent',
      ai: {
        agent_id: agent.id, job_id: job.id, provider, model, handoff, disclosure: disclose, source: replySource,
        ...(faq ? { faq: { doc_id: faq.docId, title: faq.title, method: faq.method } } : {}),
      },
    }), externalId],
  ).catch(() => {});
  await adminPool.query(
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
  if (Object.keys(capture).length) {
    // Same as WhatsApp: details the customer stated land on the CRM record (blank fields only).
    await withAdminTxn(async (db) => {
      const written = await aiActions.applyCapture(db, { tenantId, customerId: thread.customer_id || null, agent, capture });
      await db.query(
        `UPDATE anvatrix.ai_conversations SET captured = COALESCE(captured, '{}'::jsonb) || $2::jsonb, updated_at = now() WHERE id = $1`,
        [conv.id, JSON.stringify(capture)],
      );
      await db.query('UPDATE anvatrix.ai_reply_jobs SET captured = $2::jsonb WHERE id = $1',
        [job.id, JSON.stringify({ ...capture, ...(Object.keys(written || {}).length ? { _saved: Object.keys(written) } : {}) })]);
    }).catch((e) => logger.warn({ err: e.message, tenantId }, '[ai-social] capture not written'));
  }
  await h.finishJob(job.id, { status: 'done', reply_external_id: externalId });
  if (modelCalled) aiAgents.markReplied(tenantId, agent.id, job.channel);
  if (materialized && materialized.inserted) realtime.emit(tenantId, 'social_inbox');
  if (handoff) notifyHandoff(tenantId, thread, agent).catch((e) => logger.warn({ err: e.message }, '[ai-social] handoff notify failed'));
  return 'done';
}

aiReplySweeper.setSocialRuntime(processSocial);

module.exports = { processSocial, threadForReply, socialHistory };
