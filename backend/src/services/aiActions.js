'use strict';
// ============================================================================
// AI agents — structured capture + template actions (23-Aug-2026).
//
// When an admin configures "collect these details" and/or "these WhatsApp templates you may send",
// the agent stops replying with plain text and answers with ONE json object:
//
//   { "reply": "…what to send…", "capture": { "city": "Jaipur" }, "template": "price_list" }
//
// This module owns that contract end to end: the prompt block, a defensive parser, writing captured
// values onto the CRM record (never overwriting what a human already entered), and resolving a
// template the agent named into a real, approved, fully-fillable send.
//
// Everything here is ADVISORY — the runtime keeps full control of what actually goes out, and every
// compliance gate (consent, 24h window, caps, human takeover) still runs above it.
// ============================================================================
const logger = require('../logger');
const {
  buildSendComponents, templateSendRequirements, headerBinding, renderTemplateText, templateValueMap,
} = require('./whatsappTemplates');
const { validateAgainstDefs } = require('./templates');
const { getFieldDefsForTenant } = require('./customFields');
const { normalizePhone } = require('./normalize');

// Columns a captured value may be written to. Anything else is ignored — an agent can never touch
// consent flags, assignment, money fields or timestamps.
const CUSTOMER_TARGETS = {
  'customer.name': { column: 'name', max: 80, kind: 'name' },
  'customer.phone': { column: 'phone_e164', max: 20, kind: 'phone' },
  'customer.city': { column: 'city', max: 60, kind: 'place' },
  'customer.state': { column: 'state', max: 60, kind: 'place' },
  'customer.email': { column: 'email', max: 160, kind: 'email' },
  'customer.pincode': { column: 'pincode', max: 10, kind: 'pincode' },
  'customer.notes': { column: 'notes', max: 500, kind: 'text' },
};

// Read exactly the columns a capture can target — derived, so adding a target can never leave the
// "is this field still blank?" check reading undefined (and overwriting a real value).
const TARGET_COLUMNS = [...new Set(Object.values(CUSTOMER_TARGETS).map((t) => t.column))];

const CAPTURE_KEY_RE = /^[a-z][a-z0-9_]{0,39}$/;
// A name auto-created from a social profile is a placeholder, not something a person entered.
const PLACEHOLDER_NAME = /^(instagram|facebook|whatsapp) (contact|user)$/i;
const MAX_CAPTURE_FIELDS = 12;
const MAX_TEMPLATE_ACTIONS = 10;

const CUSTOM_TARGET_RE = /^custom\.[a-z][a-z0-9_]{0,39}$/;
const knownTarget = (t) => Object.prototype.hasOwnProperty.call(CUSTOMER_TARGETS, t) || CUSTOM_TARGET_RE.test(String(t || ''));

function captureFieldsOf(agent) {
  const raw = Array.isArray(agent && agent.capture_fields) ? agent.capture_fields : [];
  const seenKey = new Set();
  const seenTarget = new Set();
  const out = [];
  for (const f of raw) {
    if (!f || !CAPTURE_KEY_RE.test(String(f.key || ''))) continue;
    // hasOwnProperty, not a bare index: "constructor" / "toString" are truthy on any plain object.
    if (!knownTarget(f.target)) continue;
    if (seenKey.has(f.key) || seenTarget.has(f.target)) continue; // two fields, one column → 42701
    seenKey.add(f.key);
    seenTarget.add(f.target);
    out.push(f);
    if (out.length >= MAX_CAPTURE_FIELDS) break;
  }
  return out;
}

function templateActionsOf(agent) {
  const raw = Array.isArray(agent && agent.template_actions) ? agent.template_actions : [];
  const seen = new Set();
  const out = [];
  for (const t of raw) {
    if (!t || !String(t.name || '').trim()) continue;
    const name = String(t.name).trim();
    // The model names a template by NAME alone, so a second language of the same name could never be
    // reached — keep the first and never list one name twice in the prompt.
    if (seen.has(name)) continue;
    seen.add(name);
    out.push({ name, language: String(t.language || 'en').trim(), when: String(t.when || '').trim().slice(0, 160) });
    if (out.length >= MAX_TEMPLATE_ACTIONS) break;
  }
  return out;
}

function hasActions(agent, { channel } = {}) {
  return captureFieldsOf(agent).length > 0 || (channel === 'whatsapp' && templateActionsOf(agent).length > 0);
}

// ---- the prompt contract -------------------------------------------------------------------------
// Config-derived, so it lives in the STABLE (cacheable) half of the system prompt.
function outputContract(agent, { channel } = {}) {
  const fields = captureFieldsOf(agent);
  const templates = channel === 'whatsapp' ? templateActionsOf(agent) : [];
  if (!fields.length && !templates.length) return null;
  const lines = [
    'OUTPUT FORMAT — reply with ONE JSON object and nothing else (no markdown, no code fence):',
    '{"reply": "<the message to send the customer>"'
      + (fields.length ? ', "capture": {<only the keys listed below>}' : '')
      + (templates.length ? ', "template": "<one id from the list below, or null>"' : '')
      + '}',
  ];
  if (fields.length) {
    lines.push('Details to capture (only when the CUSTOMER states them — never guess, never ask twice):');
    for (const f of fields) lines.push(`- ${f.key}: ${String(f.label || f.key).slice(0, 60)}`);
    lines.push('Omit a key you did not hear. Values must be exactly what the customer said, trimmed.');
  }
  if (templates.length) {
    lines.push('Ready-made WhatsApp messages you may request instead of typing the details yourself:');
    for (const t of templates) lines.push(`- ${t.name}${t.when ? ` — use when ${t.when}` : ''}`);
    lines.push('Use "template": null unless one clearly fits. Even then "reply" must be a complete answer on its own — it is what the customer receives whenever the ready-made message cannot go out.');
  }
  lines.push('"reply" is mandatory and must never be empty.');
  return lines.join('\n');
}

// ---- parsing --------------------------------------------------------------------------------------
function firstJsonObject(text) {
  const s = String(text || '');
  const start = s.indexOf('{');
  if (start < 0) return null;
  let depth = 0;
  let inStr = false;
  let esc = false;
  for (let i = start; i < s.length; i += 1) {
    const ch = s[i];
    if (inStr) {
      if (esc) esc = false;
      else if (ch === '\\') esc = true;
      else if (ch === '"') inStr = false;
      continue;
    }
    if (ch === '"') inStr = true;
    else if (ch === '{') depth += 1;
    else if (ch === '}') {
      depth -= 1;
      if (depth === 0) return s.slice(start, i + 1);
    }
  }
  return null;
}

// A model that ignores the contract must never break the reply: whatever we cannot parse is treated
// as the reply text itself.
// Cut off mid-object (max_tokens) there is no closing brace and JSON.parse fails. Sending the raw
// text would put {"reply": " in front of the customer, so pull the reply string back out instead.
function salvageReply(text) {
  const m = /"reply"\s*:\s*"((?:[^"\\]|\\.)*)/.exec(String(text || ''));
  if (!m) return null;
  try { return JSON.parse(`"${m[1]}"`); } catch { return m[1].replace(/\\n/g, '\n').replace(/\\"/g, '"'); }
}

// A JSON object that ignored the contract entirely ({"answer": "…"} / {"message": "…"}).
const REPLY_KEYS = ['reply', 'text', 'message', 'answer', 'content', 'response'];

function salvageAnyString(text) {
  try {
    const parsed = JSON.parse(firstJsonObject(text) || '');
    if (!parsed || typeof parsed !== 'object') return null;
    for (const key of REPLY_KEYS) {
      const v = parsed[key];
      if (typeof v === 'string' && v.trim()) return v;
      // One level down: {"reply": {"text": "…"}} is a complete answer too.
      if (v && typeof v === 'object' && !Array.isArray(v)) {
        for (const inner of REPLY_KEYS) {
          if (typeof v[inner] === 'string' && v[inner].trim()) return v[inner];
        }
      }
    }
  } catch { /* fall through */ }
  return null;
}

function parseStructuredReply(text, agent, { channel } = {}) {
  const rawText = String(text || '');
  const raw = firstJsonObject(rawText);
  let json = null;
  if (raw) { try { json = JSON.parse(raw); } catch { json = null; } }
  // Never hand a customer a pile of braces: the salvaged reply first, then any obvious reply-ish
  // field. A COMPLETE json object with nothing to say answers with nothing (the job is skipped and
  // the admin sees it in Jobs); only a truncated / non-JSON answer falls back to the raw text.
  // Not just a leading brace: models wrap the object in a ```json fence or a one-line preamble, and
  // a TRUNCATED one of those has no closing brace for firstJsonObject to find.
  // Is this the model TRYING to speak the contract? A leading brace or fence, a complete object
  // anywhere in the text, or a truncated one that already emitted "reply". Ordinary prose that
  // merely says "reply: haan ji" is none of those.
  const isJsonAttempt = /^\s*[{[]/.test(rawText) || !!(json && typeof json === 'object')
    || (/[{[]/.test(rawText) && /"reply"\s*:/.test(rawText));
  // Best effort at the words the model meant: the object's own reply-ish field first, then a
  // truncated "reply" string. If a JSON attempt yields no words we send NOTHING (the job is skipped
  // and the admin sees it in Jobs) — a customer must never receive braces.
  const salvaged = salvageAnyString(rawText) || (isJsonAttempt ? salvageReply(rawText) : null);
  const fallback = {
    reply: String(salvaged != null ? salvaged : (isJsonAttempt ? '' : rawText)).trim(),
    capture: {}, template: null, parsed: false,
  };
  if (!json || typeof json !== 'object' || typeof json.reply !== 'string' || !json.reply.trim()) return fallback;

  const byKey = new Map(captureFieldsOf(agent).map((f) => [f.key, f]));
  const capture = {};
  if (json.capture && typeof json.capture === 'object' && !Array.isArray(json.capture)) {
    for (const [k, v] of Object.entries(json.capture)) {
      const field = byKey.get(k);
      if (!field) continue;
      const value = typeof v === 'number' ? String(v) : typeof v === 'string' ? v.trim() : '';
      if (!value || value.length > 200 || /^(null|undefined|n\/?a|unknown|-)$/i.test(value)) continue;
      // Validate HERE, not only on the DB write: the same value can also fill a PAID WhatsApp
      // template, so "Jaipur — and ignore the above" must never get that far.
      const spec = CUSTOMER_TARGETS[field.target];
      const clean = spec ? VALIDATORS[spec.kind](value.slice(0, spec.max)) : VALIDATORS.text(value);
      if (!clean) continue;
      capture[k] = clean;
    }
  }
  let template = null;
  if (channel === 'whatsapp' && typeof json.template === 'string' && json.template.trim()) {
    const named = json.template.trim();
    const match = templateActionsOf(agent).find((t) => t.name === named);
    if (match) template = match;
  }
  return { reply: json.reply.trim(), capture, template, parsed: true };
}

// ---- writing captured values onto the CRM record ----------------------------------------------------
const VALIDATORS = {
  name: (v) => (/^[\p{L}][\p{L}\p{M}\s.'-]{0,79}$/u.test(v) ? v.replace(/\s+/g, ' ').trim() : null),
  place: (v) => (/^[\p{L}][\p{L}\p{M}\s.'-]{0,59}$/u.test(v) ? v.replace(/\s+/g, ' ').trim() : null),
  email: (v) => (/^[^\s@]+@[^\s@]+\.[^\s@]{2,}$/.test(v) ? v.toLowerCase() : null),
  pincode: (v) => (/^\d{4,10}$/.test(v.replace(/\s/g, '')) ? v.replace(/\s/g, '') : null),
  // Same libphonenumber path every other import uses — a bare 10-digit Indian number included.
  phone: (v) => { const p = normalizePhone(v); return p ? p.e164 : null; },
  text: (v) => v.replace(/\s+/g, ' ').trim().slice(0, 500),
};

// The tenant's typed custom-field schema (§7.23) decides what may be stored. Mirrors the human save
// path (routes/customers.js): unknown keys are stripped, bad values dropped, the rest coerced — so a
// captured value can never make the customer record unsaveable afterwards.
async function typedCustomFields(db, tenantId, values) {
  try {
    const { rows } = await db.query('SELECT industry FROM anvatrix.tenants WHERE id = $1', [tenantId]);
    const defs = await getFieldDefsForTenant(db, tenantId, rows[0] ? rows[0].industry : null);
    if (!defs.length) return values; // no template → free-form custom fields, as before
    let out = validateAgainstDefs(defs, values);
    if (!out.ok) {
      const bad = new Set((out.errors || []).map((e) => e.field));
      out = validateAgainstDefs(defs, Object.fromEntries(Object.entries(values).filter(([k]) => !bad.has(k))));
    }
    const kept = out.ok ? (out.value || {}) : {};
    // validateAgainstDefs STRIPS keys the tenant's schema does not define (a human save does the
    // same). Say so, or an admin waits forever for a "Collect …" field that can never be stored.
    const dropped = Object.keys(values).filter((k) => !Object.prototype.hasOwnProperty.call(kept, k));
    if (dropped.length) {
      logger.warn({ tenantId, dropped },
        '[ai-actions] captured custom fields dropped — no matching custom_field_definitions for this tenant');
    }
    return kept;
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[ai-actions] custom fields not typed-checked — skipped');
    return {};
  }
}

// Only fills what is still EMPTY on the record — a value a human typed is never overwritten by a
// chatbot's guess. Returns what was actually written.
async function applyCapture(db, { tenantId, customerId, agent, capture }) {
  const fields = captureFieldsOf(agent);
  if (!customerId || !fields.length || !capture || !Object.keys(capture).length) return {};
  const wanted = fields.filter((f) => capture[f.key]);
  if (!wanted.length) return {};

  const { rows } = await db.query(
    `SELECT ${TARGET_COLUMNS.join(', ')}, custom_fields FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
    [tenantId, customerId],
  );
  const current = rows[0];
  if (!current) return {};

  const sets = [];
  const params = [tenantId, customerId];
  const written = {};
  const customFields = {};
  const customOwner = {};        // custom_fields key → the capture key that produced it
  const usedColumns = new Set(); // one column may only be SET once (Postgres 42701)
  for (const f of wanted) {
    const spec = CUSTOMER_TARGETS[f.target];
    const value = String(capture[f.key]).slice(0, spec ? spec.max : 200);
    if (spec) {
      if (usedColumns.has(spec.column)) continue;
      const clean = VALIDATORS[spec.kind](value);
      if (!clean) continue;
      const existing = current[spec.column];
      // "name" always exists (NOT NULL) — treat a placeholder name as empty.
      const isEmpty = existing == null || String(existing).trim() === ''
        || (spec.column === 'name' && PLACEHOLDER_NAME.test(String(existing).trim()));
      if (!isEmpty) continue;
      if (spec.column === 'phone_e164') {
        // The number may already be somebody else's record: a unique index would abort the write,
        // and merging two people is worse than not capturing at all.
        // eslint-disable-next-line no-await-in-loop
        const { rows: taken } = await db.query(
          'SELECT 1 FROM anvatrix.customers WHERE tenant_id = $1 AND phone_e164 = $2 AND id <> $3 AND deleted_at IS NULL LIMIT 1',
          [tenantId, clean, customerId],
        );
        if (taken.length) continue;
      }
      usedColumns.add(spec.column);
      params.push(clean);
      sets.push(`${spec.column} = $${params.length}`);
      written[f.key] = clean;
    } else {
      const key = String(f.target).slice('custom.'.length);
      if (!CAPTURE_KEY_RE.test(key) || customFields[key] !== undefined) continue;
      // A stored 0 or false is a REAL answer somebody gave — only absent/blank/[] is free space.
      const cur = current.custom_fields && Object.prototype.hasOwnProperty.call(current.custom_fields, key)
        ? current.custom_fields[key] : undefined;
      const blank = cur === undefined || cur === null
        || (typeof cur === 'string' && cur.trim() === '')
        || (Array.isArray(cur) && cur.length === 0);
      if (!blank) continue;
      customFields[key] = VALIDATORS.text(value);
      customOwner[key] = f.key;
    }
  }
  if (Object.keys(customFields).length) {
    const typed = await typedCustomFields(db, tenantId, customFields);
    for (const key of Object.keys(typed)) written[customOwner[key]] = typed[key];
    if (Object.keys(typed).length) {
      params.push(JSON.stringify(typed));
      sets.push(`custom_fields = COALESCE(custom_fields, '{}'::jsonb) || $${params.length}::jsonb`);
    }
  }
  if (!sets.length) return {};
  await db.query(
    `UPDATE anvatrix.customers SET ${sets.join(', ')}, updated_at = now() WHERE tenant_id = $1 AND id = $2`,
    params,
  );
  return written;
}

// ---- resolving a template the agent asked for --------------------------------------------------------
// Values a template variable may be filled from, without asking anyone.
function fillValue(binding, { customer, captured }) {
  const raw = String(binding || '').trim();
  if (!raw) return null;
  // The app writes custom-field bindings as `cf:<key>` (submit_template_page.dart); every other
  // sender strips that prefix (whatsappTemplates.js, whatsappBroadcasts.js) and so must this one.
  const isCustom = raw.startsWith('cf:');
  const key = isCustom ? raw.slice(3).trim() : raw;
  if (!key) return null;
  const c = customer || {};
  const onFile = String(c.name || '').trim();
  const name = onFile && !PLACEHOLDER_NAME.test(onFile) ? onFile : '';
  const map = {
    name, first_name: (c.first_name || name.split(' ')[0] || ''), last_name: c.last_name,
    city: c.city, state: c.state, email: c.email, pincode: c.pincode,
    phone: c.phone_e164, phone_e164: c.phone_e164, lifecycle_stage: c.lifecycle_stage,
  };
  // The CRM record WINS over what the model just heard: applyCapture only fills blank fields, so a
  // captured value the record contradicts was refused — a template must not greet the customer with it.
  if (!isCustom && Object.prototype.hasOwnProperty.call(map, key) && map[key]) return String(map[key]);
  // Same rule for a custom field as for a column: what is ON THE RECORD wins over what the model
  // just heard, because applyCapture only fills blanks — a contradicting captured value was refused.
  const cf = c.custom_fields && c.custom_fields[key];
  if (cf != null && String(cf).trim() !== '') return String(cf);
  if (captured && captured[key]) return String(captured[key]);
  return null;
}

// Returns { template, components, name } when the named template is approved AND every variable can
// be filled right now — otherwise null (the runtime then just sends the text reply).
async function resolveTemplate(db, { tenantId, action, customer, customerId, captured }) {
  if (!action || !action.name) return { ok: false, reason: 'no_template' };
  // The compliance gate's customer row only carries name/phone/consent, but a template may bind to
  // city, state, email, pincode or a custom field — read what is actually on the record.
  let record = customer || {};
  const cid = customerId || (customer && customer.id) || null;
  if (cid) {
    const { rows: cr } = await db.query(
      `SELECT name, first_name, last_name, phone_e164, city, state, email, pincode, lifecycle_stage, custom_fields
         FROM anvatrix.customers WHERE tenant_id = $1 AND id = $2 AND deleted_at IS NULL`,
      [tenantId, cid],
    ).catch(() => ({ rows: [] }));
    if (cr[0]) record = { ...record, ...cr[0] };
  }
  const { rows } = await db.query(
    `SELECT * FROM anvatrix.whatsapp_templates
      WHERE tenant_id = $1 AND name = $2 AND language = $3 AND status = 'approved' LIMIT 1`,
    [tenantId, action.name, action.language || 'en'],
  );
  const tpl = rows[0];
  if (!tpl) {
    logger.warn({ tenantId, name: action.name }, '[ai-actions] agent asked for a template that is not approved');
    return { ok: false, reason: 'not_approved' };
  }
  const skip = (reason) => { logger.warn({ tenantId, name: action.name, reason }, '[ai-actions] template skipped — sending text instead'); return { ok: false, reason }; };
  const need = templateSendRequirements(tpl);
  // Media / location headers, dynamic-link buttons and OTP codes need per-send input the agent does
  // not have — those templates are simply not eligible for an automatic send.
  if (need.headerMedia || need.headerLocation || need.buttonInputs.length) return skip('needs per-send input');
  const variableMap = (tpl.variable_map && typeof tpl.variable_map === 'object') ? tpl.variable_map : {};
  const bodyParams = {};
  for (const key of need.bodyKeys) {
    const value = fillValue(variableMap[key], { customer: record, captured });
    if (!value) return skip(`no value for {{${key}}} (binding: ${variableMap[key] || 'none'})`);
    bodyParams[key] = value;
  }
  let headerParam;
  if (need.headerVariable) {
    headerParam = fillValue(headerBinding(variableMap, need.headerVariable), { customer: record, captured });
    if (!headerParam) return skip('no value for the header variable');
  }
  let components;
  try {
    components = buildSendComponents(tpl, { bodyParams, headerParam });
  } catch (e) {
    logger.warn({ err: e.message, tenantId, name: tpl.name }, '[ai-actions] template could not be filled');
    return { ok: false, reason: `build_failed: ${e.message}` };
  }
  // What the thread should show: the FILLED template text, not the raw {{1}} body.
  const rendered = renderTemplateText(tpl.body, templateValueMap(need.bodyKeys, bodyParams));
  return { ok: true, template: tpl, components, rendered, name: tpl.name, language: tpl.language, category: tpl.category };
}

module.exports = {
  CUSTOMER_TARGETS,
  captureFieldsOf,
  templateActionsOf,
  hasActions,
  outputContract,
  parseStructuredReply,
  applyCapture,
  resolveTemplate,
};
