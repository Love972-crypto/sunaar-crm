'use strict';

// ============================================================================
// Action executor (Day 124 · §7.11) — runs a matched rule's actions, idempotently + retried.
//
// TRANSACTION MODEL (locked by the Day-124 review — the claim runs on adminPool, withTenant is a
// SEPARATE pool+txn, so actions are NOT atomic with the status flip; everything is at-least-once):
//   Phase 1 — DB-mutating actions (assign_lead/create_task/tag_add/move_stage/escalate-notif) run
//             in ONE per-event withTenant txn, each fenced by automation_action_log written IN that
//             same txn (so a retry skips a committed action). The txn commits when phase 1 ends.
//   Between — child events emitted by phase-1 actions (move_stage/assign_lead) are NOTIFY'd, and
//             escalate's FCM push fires (fire-once, post-commit — the durable notifications row is
//             the contract, exactly like reminderSweeper).
//   Phase 2 — external/irreversible actions (send_template/webhook_call) run post-commit, each
//             fenced by automation_action_log written on adminPool AUTOCOMMIT (so the fence SURVIVES
//             a claim-txn rollback and a retry never re-sends). A transient external failure is
//             recorded 'failed' and RETHROWN → processOne retries the whole event (done actions
//             skip via the log). A terminal outcome (consent-blocked, missing entity) is recorded
//             'blocked'/'skipped' and does NOT retry.
//
// ANTI-LOOP: every child event emitted by an action goes through emitChild() which ALWAYS sets
// source='automation', generation = parent.generation + 1. processOne enforces the generation cap
// (config.automation.maxGeneration) BEFORE calling this, so a cascade can never run unbounded.
//
// DPDP: send_template goes through the SAME canSendWhatsApp gate as the manual send — an automation
// NEVER bypasses consent / do_not_contact / quiet-hours / template-approval.
const dns = require('node:dns').promises;
const net = require('node:net');
const https = require('node:https');
const ipaddr = require('ipaddr.js');

const { withTenant, adminPool } = require('../db');
const { config } = require('../config');
const logger = require('../logger');
const eventBus = require('./eventBus');
const leadRouter = require('./leadRouter');
const reminders = require('./reminders');
const { syncNextFollowUp } = require('./followUpSync');
const { canSendWhatsApp } = require('./whatsappPolicy');
const { consentGate } = require('./parentalConsent');
const bsp = require('./bspClient');
const { buildSendComponents } = require('./whatsappTemplates');
const { sendToTokens } = require('../firebase');
const { pushAllowed } = require('./notifyPrefs');

const DB_ACTIONS = new Set(['assign_lead', 'create_task', 'tag_add', 'move_stage', 'escalate']);
const EXTERNAL_ACTIONS = new Set(['send_template', 'webhook_call']);
const ALL_ACTION_TYPES = new Set([...DB_ACTIONS, ...EXTERNAL_ACTIONS]);

// ── anti-loop child emit (always automation / parent+1) ──────────────────────────
function emitChild(client, parentEvent, { eventType, entityType, entityId, payload }) {
  return eventBus.insertEvent(client, {
    tenantId: parentEvent.tenant_id,
    eventType, entityType, entityId, actorUserId: null, payload,
    source: 'automation',
    generation: (parentEvent.generation || 0) + 1,
  });
}

// ── idempotency fence (automation_action_log) ────────────────────────────────────
async function alreadyDone(queryable, ev, ruleId, idx) {
  const { rows } = await queryable.query(
    `SELECT 1 FROM anvatrix.automation_action_log
      WHERE tenant_id = $1 AND event_id = $2 AND automation_id = $3 AND action_index = $4 AND status = 'done'`,
    [ev.tenant_id, ev.id, ruleId, idx]
  );
  return rows.length > 0;
}
async function recordLog(queryable, ev, ruleId, idx, type, status, error) {
  await queryable.query(
    `INSERT INTO anvatrix.automation_action_log
       (tenant_id, event_id, automation_id, action_index, action_type, status, last_error)
     VALUES ($1, $2, $3, $4, $5, $6, $7)
     ON CONFLICT (tenant_id, event_id, automation_id, action_index) DO UPDATE
       SET status = EXCLUDED.status, attempts = automation_action_log.attempts + 1,
           last_error = EXCLUDED.last_error, updated_at = now()`,
    [ev.tenant_id, ev.id, ruleId, idx, type, status, error ? String(error).slice(0, 1000) : null]
  );
}

// At-most-once CLAIM for an external (irreversible) action — taken BEFORE the send so a crash mid-send
// can NEVER double-send on retry. Returns 'go' (slot claimed → send, then mark terminal), 'skip-done'
// (already sent), or 'skip-uncertain' (a prior attempt died mid-send → do NOT re-send; recorded terminal).
// A 'failed'/'blocked'/'skipped' row IS re-claimable, so a transient failure still retries normally; only
// a stuck 'sending' (the crash signature) is treated as "don't re-send".
async function claimExternal(ev, ruleId, idx, type) {
  const { rows } = await adminPool.query(
    `INSERT INTO anvatrix.automation_action_log
       (tenant_id, event_id, automation_id, action_index, action_type, status)
     VALUES ($1, $2, $3, $4, $5, 'sending')
     ON CONFLICT (tenant_id, event_id, automation_id, action_index) DO UPDATE
       SET status = 'sending', attempts = automation_action_log.attempts + 1, updated_at = now()
       WHERE automation_action_log.status NOT IN ('done', 'sending')
     RETURNING status`,
    [ev.tenant_id, ev.id, ruleId, idx, type]
  );
  if (rows.length) return 'go'; // fresh insert OR a re-claim of a prior 'failed'/'blocked'/'skipped'
  // No row → conflict + the WHERE blocked the update → the existing row is 'done' or 'sending'.
  const { rows: cur } = await adminPool.query(
    `SELECT status FROM anvatrix.automation_action_log
      WHERE tenant_id = $1 AND event_id = $2 AND automation_id = $3 AND action_index = $4`,
    [ev.tenant_id, ev.id, ruleId, idx]
  );
  if (cur[0] && cur[0].status === 'done') return 'skip-done';
  // Stuck 'sending' = a prior attempt crashed between the send and the 'done' write → mark terminal +
  // do NOT re-send (at-most-once: a possibly-missed send is safer than a double WhatsApp/webhook).
  await adminPool.query(
    `UPDATE anvatrix.automation_action_log
        SET status = 'blocked', last_error = 'send_interrupted_uncertain', updated_at = now()
      WHERE tenant_id = $1 AND event_id = $2 AND automation_id = $3 AND action_index = $4 AND status = 'sending'`,
    [ev.tenant_id, ev.id, ruleId, idx]
  );
  return 'skip-uncertain';
}

// The customer an action targets: customer.* events → entity_id; task.* → the task's customer.
async function resolveCustomerId(db, event) {
  if (event.entity_type === 'customer') return event.entity_id;
  if (event.entity_type === 'task' && event.entity_id) {
    const { rows } = await db.query(
      `SELECT customer_id FROM anvatrix.tasks WHERE tenant_id = $1 AND id = $2`,
      [event.tenant_id, event.entity_id]
    );
    return rows[0] ? rows[0].customer_id : null;
  }
  return null;
}

// SAVEPOINT-isolated outbound comms log (mirror messages.js logComm — never aborts the caller txn).
async function logCommRow(db, { tenantId, customerId, status, content, reason, messageId, extraMeta }) {
  try {
    await db.query('SAVEPOINT a_wa_log');
    await db.query(
      `INSERT INTO anvatrix.customer_communications
         (tenant_id, customer_id, channel, direction, status, content, external_id, metadata)
       VALUES ($1, $2, 'whatsapp', 'outbound', $3, $4, $5, $6::jsonb)`,
      [tenantId, customerId, status, content || null, messageId || null,
       JSON.stringify({ reason: reason || null, sent_by: 'automation', ...(extraMeta || {}) })]
    );
    await db.query('RELEASE SAVEPOINT a_wa_log');
  } catch (e) {
    try { await db.query('ROLLBACK TO SAVEPOINT a_wa_log'); } catch (_) { /* txn gone */ }
    logger.warn({ err: e.message, tenantId, customerId }, '[automation] comms-log write failed (soft)');
  }
}

// ── SSRF guard for webhook_call ──────────────────────────────────────────────────
// Block any non-public IP. Uses ipaddr.js for canonical IANA range classification rather than
// hand-rolled prefix checks, so every special range (private/loopback/linkLocal/CGNAT/multicast/
// broadcast/reserved/6to4/NAT64/teredo/…) is covered + maintained by the library. Two cases the
// library leaves as 'unicast' but that still embed an IPv4 the host may route are handled explicitly:
// IPv4-mapped (::ffff:a.b.c.d) and the deprecated IPv4-compatible ::/96 (the URL parser normalises
// ::169.254.169.254 → ::a9fe:a9fe). Fails CLOSED on any unparseable literal.
function isBlockedIp(ip) {
  let addr;
  try { addr = ipaddr.parse(ip); } catch { return true; } // unparseable IP literal → fail closed
  if (addr.kind() === 'ipv6') {
    if (addr.isIPv4MappedAddress()) return isBlockedIp(addr.toIPv4Address().toString()); // ::ffff:a.b.c.d
    if (addr.range() !== 'unicast') return true; // loopback/linkLocal/uniqueLocal/multicast/6to4/NAT64/teredo/reserved/…
    // ipaddr.js reports the deprecated IPv4-COMPATIBLE ::/96 as 'unicast' — detect a ::/96 literal
    // (first 96 bits zero) and screen the embedded IPv4 (else https://[::169.254.169.254]/ slips past).
    const b = addr.toByteArray();
    if (b.slice(0, 12).every((x) => x === 0)) return isBlockedIp(`${b[12]}.${b[13]}.${b[14]}.${b[15]}`);
    return false; // genuine global-unicast IPv6
  }
  return addr.range() !== 'unicast'; // IPv4: only a public (global-unicast) address passes
}
// The URL parser wraps IPv6 literals in brackets in .hostname (e.g. '[::1]'); net.isIP rejects the
// bracketed form, so strip them before the literal-IP screen (else https://[::1]/ slips past it).
function bareHost(u) {
  return u.hostname.startsWith('[') && u.hostname.endsWith(']') ? u.hostname.slice(1, -1) : u.hostname;
}

// Resolve + validate the URL: https-only, no private/loopback/link-local targets. Throws on reject.
async function assertPublicHttpsUrl(rawUrl) {
  let u;
  try { u = new URL(rawUrl); } catch { throw new Error('invalid_url'); }
  if (u.protocol !== 'https:') throw new Error('webhook_must_be_https');
  const host = bareHost(u);
  if (net.isIP(host) && isBlockedIp(host)) throw new Error('webhook_private_address_blocked');
  const addrs = await dns.lookup(host, { all: true });
  if (addrs.length === 0) throw new Error('webhook_dns_unresolved');
  for (const a of addrs) {
    if (isBlockedIp(a.address)) throw new Error('webhook_resolves_to_private_address');
  }
}

// Anti-DNS-REBINDING lookup: the actual webhook connection resolves through THIS, which re-validates
// every candidate IP and hands the socket only a pre-screened address. assertPublicHttpsUrl checks the
// URL up front, but fetch/http would otherwise re-resolve at connect time — a TTL=0 rebind could swap in
// a private IP in that gap. Pinning the validated IP here closes it; TLS still uses the hostname (SNI/cert).
function safeLookup(hostname, options, callback) {
  const cb = typeof options === 'function' ? options : callback;
  const opts = typeof options === 'function' ? {} : (options || {});
  dns.lookup(hostname, { all: true, family: opts.family || 0, verbatim: true })
    .then((addresses) => {
      const safe = (addresses || []).filter((a) => !isBlockedIp(a.address));
      if (safe.length === 0) return cb(new Error('webhook_resolves_to_private_address'));
      if (opts.all) return cb(null, safe);
      return cb(null, safe[0].address, safe[0].family);
    })
    .catch((e) => cb(e));
}

// SYNC write-time SSRF screen (the async assertPublicHttpsUrl above is the authoritative run-time
// check). https-only + blocks private/loopback/link-local IP LITERALS (incl. bracketed IPv6). Returns
// an error code string or null. Shared by routes/automations.js (webhook_call) + routes/tenantWebhooks.js.
function webhookUrlError(rawUrl) {
  let u;
  try { u = new URL(rawUrl); } catch { return 'webhook_invalid_url'; }
  if (u.protocol !== 'https:') return 'webhook_must_be_https';
  const host = bareHost(u);
  if (net.isIP(host) && isBlockedIp(host)) return 'webhook_private_address_blocked';
  return null;
}

// ── DB-mutating actions (run inside the per-event withTenant txn) ─────────────────
// Each returns { status, error?, child?, push? }. status: 'done' | 'skipped'. Throw → retry.
async function actAssignLead(db, event, params, customerId) {
  if (!customerId) return { status: 'skipped', error: 'no_customer' };
  const onlyIfUnassigned = params.only_if_unassigned !== false; // default true
  const { rows: cur } = await db.query(
    `SELECT assigned_agent_id, city FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
    [event.tenant_id, customerId]
  );
  if (!cur[0]) return { status: 'skipped', error: 'customer_missing' };
  if (onlyIfUnassigned && cur[0].assigned_agent_id) return { status: 'skipped', error: 'already_assigned' };
  const { agentId } = await leadRouter.assignLead(db, { tenantId: event.tenant_id, city: params.city || cur[0].city });
  if (!agentId) return { status: 'skipped', error: 'no_assignable_agent' };
  const { rows: upd } = await db.query(
    `UPDATE anvatrix.customers SET assigned_agent_id = $3, updated_at = now()
      WHERE tenant_id = $1 AND id = $2 AND assigned_agent_id IS DISTINCT FROM $3
      RETURNING id`,
    [event.tenant_id, customerId, agentId]
  );
  if (upd.length === 0) return { status: 'skipped', error: 'unchanged' };
  const child = await emitChild(db, event, {
    eventType: 'customer.assigned', entityType: 'customer', entityId: customerId,
    payload: { assigned_agent_id: agentId, previous_agent_id: cur[0].assigned_agent_id, by: 'automation' },
  });
  return { status: 'done', child };
}

async function actTagAdd(db, event, params, customerId) {
  if (!customerId) return { status: 'skipped', error: 'no_customer' };
  const tag = String(params.tag || '').trim();
  if (!tag) return { status: 'skipped', error: 'empty_tag' };
  // Idempotent: append only if absent (array stays a set).
  const { rows } = await db.query(
    `UPDATE anvatrix.customers SET tags = array_append(tags, $3), updated_at = now()
      WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL AND NOT (tags @> ARRAY[$3]::text[])
      RETURNING id`,
    [event.tenant_id, customerId, tag]
  );
  return { status: rows.length ? 'done' : 'skipped' };
}

async function actCreateTask(db, event, params, customerId) {
  if (!customerId) return { status: 'skipped', error: 'no_customer' };
  const { rows: c } = await db.query(
    `SELECT assigned_agent_id FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
    [event.tenant_id, customerId]
  );
  if (!c[0]) return { status: 'skipped', error: 'customer_missing' };
  const assignee = params.assigned_to_user_id || c[0].assigned_agent_id || null;
  const dueAt = params.due_in_minutes ? new Date(Date.now() + Number(params.due_in_minutes) * 60000) : null;
  const { rows } = await db.query(
    `INSERT INTO anvatrix.tasks (tenant_id, customer_id, assigned_to_user_id, title, type, due_at, status, created_by)
     VALUES ($1, $2, $3, $4, $5, $6, 'pending', NULL)
     RETURNING *`,
    [event.tenant_id, customerId, assignee, String(params.title || 'Follow up').slice(0, 200),
     params.type || null, dueAt]
  );
  await reminders.schedule(db, rows[0]); // no-op when due_at null / unassigned
  // An automation-made follow-up counts too: keep the lead's "Next follow-up" in step.
  if (dueAt) await syncNextFollowUp(db, event.tenant_id, customerId);
  return { status: 'done' };
}

async function actMoveStage(db, event, params, customerId) {
  if (!customerId) return { status: 'skipped', error: 'no_customer' };
  const to = params.lifecycle_stage;
  const { rows: cur } = await db.query(
    `SELECT lifecycle_stage, stage_entered_at FROM anvatrix.customers
      WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL FOR UPDATE`,
    [event.tenant_id, customerId]
  );
  if (!cur[0]) return { status: 'skipped', error: 'customer_missing' };
  if (cur[0].lifecycle_stage === to) return { status: 'skipped', error: 'already_in_stage' }; // no phantom child
  const sets = ['lifecycle_stage = $3', 'stage_entered_at = now()', 'updated_at = now()'];
  if (to === 'won') sets.push('won_at = now()');
  if (to === 'lost') sets.push('lost_at = now()');
  await db.query(
    `UPDATE anvatrix.customers SET ${sets.join(', ')} WHERE tenant_id = $1 AND id = $2`,
    [event.tenant_id, customerId, to]
  );
  const child = await emitChild(db, event, {
    eventType: 'customer.stage_changed', entityType: 'customer', entityId: customerId,
    payload: { kind: 'lifecycle', from: cur[0].lifecycle_stage, to, by: 'automation' },
  });
  return { status: 'done', child };
}

// escalate: durable in-app notifications (in-txn) + a fire-once post-commit FCM push to the
// customer's assigned agent + branch manager. Mirrors reminderSweeper's durable-row + soft-push.
async function actEscalate(db, event, params, customerId) {
  if (!customerId) return { status: 'skipped', error: 'no_customer' };
  const { rows: c } = await db.query(
    `SELECT c.name, c.assigned_agent_id, b.manager_user_id
       FROM anvatrix.customers c
       LEFT JOIN anvatrix.branches b ON b.id = c.branch_id AND b.tenant_id = c.tenant_id
      WHERE c.tenant_id = $1 AND c.id = $2 AND c.deleted_at IS NULL`,
    [event.tenant_id, customerId]
  );
  if (!c[0]) return { status: 'skipped', error: 'customer_missing' };
  const recipients = [...new Set([c[0].assigned_agent_id, c[0].manager_user_id].filter(Boolean))];
  if (recipients.length === 0) return { status: 'skipped', error: 'no_recipients' };
  const title = 'Escalation';
  const body = String(params.note || `${c[0].name || 'A lead'} needs attention`).slice(0, 500);
  const deepLink = `anvatrix://lead/${customerId}`;
  await db.query(
    `INSERT INTO anvatrix.notifications (tenant_id, user_id, event_type, title, body, deep_link, payload, priority)
     SELECT $1, uid, 'automation.escalation', $2, $3, $4, $5::jsonb, 'HIGH'
       FROM unnest($6::uuid[]) AS uid`,
    [event.tenant_id, title, body, deepLink, JSON.stringify({ customer_id: customerId }), recipients]
  );
  return { status: 'done', push: { recipients, title, body, deepLink } };
}

const DB_RUNNERS = {
  assign_lead: actAssignLead, tag_add: actTagAdd, create_task: actCreateTask,
  move_stage: actMoveStage, escalate: actEscalate,
};

// ── External actions (run post-commit; each its own short-lived txn for any DB read) ─────────────
async function actSendTemplate(event, params) {
  let gate = null; let payload = null; let to = null; let content = null;
  // Gate + template lookup inside a withTenant read txn (canSendWhatsApp does SAVEPOINT/tz casts +
  // RLS reads). The bsp.send network call happens OUTSIDE this txn (never hold a conn across I/O).
  await withTenant({ tenantId: event.tenant_id, userId: null, role: 'super_admin' }, async (db) => {
    const customerId = await resolveCustomerId(db, event);
    if (!customerId) { gate = { allowed: false, reason: 'no_customer' }; return; }
    // DPDP §9 — an edu-tech (minor) lead without verified parental consent must NEVER be messaged on
    // ANY outbound path. The manual send enforces this in routes/messages.js; the automation path
    // must too. consentGate fails OPEN (returns null) pre-migration and for non-edutech tenants.
    const parental = await consentGate(db, event.tenant_id, customerId);
    if (parental) {
      gate = { allowed: false, reason: parental.reason };
      await logCommRow(db, { tenantId: event.tenant_id, customerId, status: 'blocked',
        content: `[template] ${params.template_name}`, reason: parental.reason,
        extraMeta: { template_name: params.template_name } });
      return;
    }
    gate = await canSendWhatsApp(db, {
      tenantId: event.tenant_id, customerId,
      messageType: params.message_type || 'txn', templateName: params.template_name,
    });
    if (!gate.allowed) {
      if (gate.customer) {
        await logCommRow(db, { tenantId: event.tenant_id, customerId, status: 'blocked',
          content: `[template] ${params.template_name}`, reason: gate.reason,
          extraMeta: { template_name: params.template_name } });
      }
      return;
    }
    const { rows: tpl } = await db.query(
      `SELECT body, status, category, header_type, header_text, header_media_url, buttons FROM anvatrix.whatsapp_templates
        WHERE tenant_id = $1 AND name = $2 AND LOWER(language) = LOWER($3)`,
      [event.tenant_id, params.template_name, params.language]
    );
    if (!tpl.length) { gate = { allowed: false, reason: 'template_not_found' }; return; }
    if (tpl[0].status !== 'approved') { gate = { allowed: false, reason: 'template_not_approved' }; return; }
    to = gate.customer.phone_e164.replace(/^\+/, '');
    // Body values may be an ordered array ({{1}},{{2}}) or an object keyed by {{name}}; the shared
    // builder also attaches the template's media header and validates every variable is filled.
    const vars = Array.isArray(params.params)
      ? params.params.map((v) => String(v))
      : (params.params && typeof params.params === 'object' ? params.params : []);
    let components;
    try {
      components = buildSendComponents(tpl[0], {
        bodyParams: vars, headerParam: params.header_param, headerLocation: params.header_location, buttonParams: params.button_params,
      });
    } catch (e) {
      if (e && (e.code === 'missing_template_value' || e.code === 'header_location_required' || e.code === 'template_value_invalid')) {
        gate = { allowed: false, reason: e.code };
        return;
      }
      throw e;
    }
    payload = { messaging_product: 'whatsapp', to, type: 'template',
      template: { name: params.template_name, language: { code: params.language }, components } };
    content = `[template] ${params.template_name}`;
  });

  if (!gate || !gate.allowed) return { status: 'blocked', error: gate ? gate.reason : 'gate_unavailable' };

  let result;
  try {
    result = await bsp.send(event.tenant_id, payload); // OUTSIDE any txn
  } catch (e) {
    if (e instanceof bsp.BspError) throw new Error(`bsp_${e.code || 'error'}`); // transient → retry
    throw e;
  }
  // Best-effort sent-log in a fresh short txn (the send already succeeded — never fail the action on a log hiccup).
  await withTenant({ tenantId: event.tenant_id, userId: null, role: 'super_admin' }, async (db) => {
    const customerId = await resolveCustomerId(db, event);
    if (customerId) {
      await logCommRow(db, { tenantId: event.tenant_id, customerId, status: 'sent', content,
        messageId: result.messageId, extraMeta: { template_name: params.template_name } });
    }
  }).catch((e) => logger.warn({ err: e.message }, '[automation] send_template sent-log failed (soft)'));
  return { status: 'done' };
}

async function actWebhookCall(event, params) {
  await assertPublicHttpsUrl(params.url); // fast pre-check (https-only + literal/initial-resolution screen)
  const method = params.method === 'GET' ? 'GET' : 'POST';
  const body = method === 'GET' ? undefined
    : JSON.stringify(params.body || { event: event.event_type, entity_id: event.entity_id, payload: event.payload });
  const headers = { 'content-type': 'application/json', ...(params.headers || {}) };
  // node:https (not fetch) so we can pin the connection to the validated IP via `lookup` (anti-rebinding).
  // It does NOT auto-follow redirects, so a 3xx can never bounce us to an internal host — it's just a
  // (retryable) non-2xx. The response body is drained (res.resume) so the socket is released.
  return new Promise((resolve, reject) => {
    let settled = false;
    const finish = (fn, arg) => { if (!settled) { settled = true; fn(arg); } };
    let req;
    try {
      req = https.request(params.url, { method, headers, lookup: safeLookup, timeout: 10000 }, (res) => {
        res.resume(); // drain + discard the body → release the socket
        const code = res.statusCode || 0;
        if (code >= 200 && code < 300) return finish(resolve, { status: 'done' });
        return finish(reject, new Error(`webhook_http_${code}`)); // transient → retry (covers 3xx too)
      });
    } catch (e) { return finish(reject, e); }
    req.on('timeout', () => req.destroy(new Error('webhook_timeout')));
    req.on('error', (e) => finish(reject, e));
    if (body !== undefined) req.write(body);
    req.end();
  });
}

const EXTERNAL_RUNNERS = { send_template: actSendTemplate, webhook_call: actWebhookCall };

// ── orchestrator ─────────────────────────────────────────────────────────────────
// matched = [{ id, actions: [{type, params}] }] in priority order. Throws on a transient failure
// (→ processOne retries the whole event; done actions are skipped via the log).
async function executeMatched(event, matched) {
  const items = [];
  for (const rule of matched) {
    const actions = Array.isArray(rule.actions) ? rule.actions : [];
    actions.forEach((action, idx) => {
      if (action && ALL_ACTION_TYPES.has(action.type)) items.push({ ruleId: rule.id, action, idx });
    });
  }
  if (items.length === 0) return;

  const childEventIds = [];
  const pushes = [];

  // Phase 1 — DB actions in ONE withTenant txn (each fenced by the log written in the same txn).
  const dbItems = items.filter((it) => DB_ACTIONS.has(it.action.type));
  if (dbItems.length) {
    await withTenant({ tenantId: event.tenant_id, userId: null, role: 'super_admin' }, async (db) => {
      let customerId = null; let resolved = false;
      for (const { ruleId, action, idx } of dbItems) {
        // eslint-disable-next-line no-await-in-loop
        if (await alreadyDone(db, event, ruleId, idx)) continue;
        if (!resolved) { customerId = await resolveCustomerId(db, event); resolved = true; } // eslint-disable-line no-await-in-loop
        // eslint-disable-next-line no-await-in-loop
        const out = await DB_RUNNERS[action.type](db, event, action.params || {}, customerId);
        if (out.child) childEventIds.push(out.child);
        if (out.push) pushes.push(out.push);
        // eslint-disable-next-line no-await-in-loop
        await recordLog(db, event, ruleId, idx, action.type, out.status, out.error);
      }
    });
  }

  // Between phases (post phase-1 commit): wake the dispatcher for child events + fire escalate pushes.
  for (const id of childEventIds) {
    if (id) await eventBus.notify(event.tenant_id, id).catch(() => {}); // eslint-disable-line no-await-in-loop
  }
  for (const p of pushes) {
    // eslint-disable-next-line no-await-in-loop
    await sendEscalationPush(event.tenant_id, p).catch((e) => logger.warn({ err: e.message }, '[automation] escalate push failed (soft)'));
  }

  // Phase 2 — external (irreversible) actions, post-commit, fenced on adminPool (survives a claim
  // rollback). CLAIM each slot as 'sending' BEFORE the send so a crash mid-send can never double-send.
  const extItems = items.filter((it) => EXTERNAL_ACTIONS.has(it.action.type));
  for (const { ruleId, action, idx } of extItems) {
    // eslint-disable-next-line no-await-in-loop
    const claim = await claimExternal(event, ruleId, idx, action.type);
    if (claim !== 'go') continue; // 'skip-done' = already sent; 'skip-uncertain' = at-most-once, don't re-send
    let out;
    try {
      // eslint-disable-next-line no-await-in-loop
      out = await EXTERNAL_RUNNERS[action.type](event, action.params || {});
    } catch (e) {
      // Transient: record 'failed' (re-claimable) so the next event-retry re-sends. Then rethrow.
      // eslint-disable-next-line no-await-in-loop
      await recordLog(adminPool, event, ruleId, idx, action.type, 'failed', e.message);
      throw e; // transient → retry the whole event
    }
    // eslint-disable-next-line no-await-in-loop
    await recordLog(adminPool, event, ruleId, idx, action.type, out.status, out.error);
  }
}

// Fire-once FCM for escalate (post phase-1 commit). Gated by pushAllowed; dead tokens pruned.
async function sendEscalationPush(tenantId, { recipients, title, body, deepLink }) {
  const allowed = [];
  for (const uid of recipients) {
    // eslint-disable-next-line no-await-in-loop
    if (await pushAllowed(adminPool, tenantId, uid, 'automation.escalation')) allowed.push(uid);
  }
  if (allowed.length === 0) return;
  const tk = await adminPool.query(
    `SELECT fcm_token FROM anvatrix.device_tokens WHERE tenant_id = $1 AND user_id = ANY($2::uuid[]) AND is_active = TRUE`,
    [tenantId, allowed]
  );
  const tokens = tk.rows.map((x) => x.fcm_token);
  if (tokens.length === 0) return;
  const result = await sendToTokens({ tokens, title, body, data: { type: 'automation.escalation', deep_link: deepLink } });
  if (result.dead && result.dead.length > 0) {
    await adminPool.query(`UPDATE anvatrix.device_tokens SET is_active = FALSE WHERE fcm_token = ANY($1::text[])`, [result.dead]);
  }
}

module.exports = { executeMatched, DB_ACTIONS, EXTERNAL_ACTIONS, ALL_ACTION_TYPES, assertPublicHttpsUrl, safeLookup, webhookUrlError, isBlockedIp };
