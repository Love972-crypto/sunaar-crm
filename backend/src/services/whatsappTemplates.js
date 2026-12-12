'use strict';
// ============================================================================
// WhatsApp template management (§7.6, Phase 2 Day 73/80). Submit a template through the
// tenant's active provider: Cloud API direct for V1, 360Dialog only for legacy/fallback tenants.
// Also applies Meta status/quality webhook events. Reuses bspClient.httpPostJson (AbortController +
// BspError fetch wrapper) and whatsapp.getTenantCommsConfig (tenant provider config).
// ============================================================================
const { httpPostJson, BspError } = require('./bspClient');
const { config } = require('../config');
const { redactSecrets } = require('./redactSecrets');

const REG = "SELECT to_regclass('anvatrix.whatsapp_templates') AS t";
async function templateTableReady(queryable) {
  const { rows } = await queryable.query(REG);
  return !!rows[0].t;
}

// The Day-74 component columns (header/footer/buttons) are an ADDITIVE migration; until it runs
// the route degrades to body-only (no regression). Presence check (called once per request).
const COMP_REG =
  "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'buttons') AS ready";
async function templateComponentsReady(queryable) {
  const { rows } = await queryable.query(COMP_REG);
  return !!rows[0].ready;
}

// The Day-A1 variable_map column is also an ADDITIVE migration; until it runs the route still
// submits to Meta (the `example` is built in-memory) but does not persist the binding map.
const VAR_MAP_REG =
  "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'variable_map') AS ready";
async function templateVariableMapReady(queryable) {
  const { rows } = await queryable.query(VAR_MAP_REG);
  return !!rows[0].ready;
}

// The Slice-B header_media_url column is also additive; until it runs the route still submits a
// media-header template to Meta (the example is built in-memory) but does not persist the URL.
const HEADER_MEDIA_REG =
  "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'header_media_url') AS ready";
async function templateHeaderMediaReady(queryable) {
  const { rows } = await queryable.query(HEADER_MEDIA_REG);
  return !!rows[0].ready;
}

// Owner ask 22-Aug-2026: parameter_format (POSITIONAL | NAMED) + LOCATION header live behind one
// additive migration (migrate-whatsapp-template-parameter-format.sql). Until it runs the route
// still submits to Meta but refuses NAMED / LOCATION templates it could not persist faithfully.
const PARAM_FORMAT_REG =
  "SELECT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'anvatrix' AND table_name = 'whatsapp_templates' AND column_name = 'parameter_format') AS ready";
async function templateParameterFormatReady(queryable) {
  const { rows } = await queryable.query(PARAM_FORMAT_REG);
  return !!rows[0].ready;
}

function normalizeTemplatePhoneNumber(value) {
  return String(value || '').replace(/[^\d]/g, '');
}

// Map our stored button → Meta's component-button shape.
// ⚠️ The OTP/COPY_CODE shape in particular should be verified against the live Meta template API.
function bspButton(b) {
  switch (b && b.type) {
    case 'URL': {
      const btn = { type: 'URL', text: b.text, url: b.url };
      // A dynamic URL (…/{{1}}) needs a full sample URL in `example` (Meta reviews the real target).
      if (urlButtonHasVariable(b.url)) btn.example = [b.url_example || String(b.url).replace(URL_VAR_RE, 'sample')];
      return btn;
    }
    case 'PHONE_NUMBER':
      return { type: 'PHONE_NUMBER', text: b.text, phone_number: normalizeTemplatePhoneNumber(b.phone_number) };
    case 'COPY_CODE':
      return { type: 'OTP', otp_type: 'COPY_CODE' }; // AUTHENTICATION one-time-code button
    case 'CATALOG':
      return { type: 'CATALOG', text: b.text }; // "View catalog" CTA (Slice D) — UNVERIFIED until 360Dialog live
    case 'QUICK_REPLY':
    default:
      return { type: 'QUICK_REPLY', text: b.text };
  }
}

// ---- Template variables ---------------------------------------------------------------------
// Meta supports two parameter formats per template: POSITIONAL ({{1}}, {{2}}) and NAMED
// ({{first_name}} — lowercase letters, digits, underscores). A template may not mix them.
// `templateVariables` returns the ordered, de-duplicated keys as strings ('1','2' | 'first_name')
// so every send/preview path shares one parser. `bodyVarIndices` stays for positional callers.
const VAR_RE = /\{\{\s*(\d+)\s*\}\}/g;
const ANY_VAR_RE = /\{\{\s*([A-Za-z0-9_]+)\s*\}\}/g;
const NAMED_KEY_RE = /^[a-z][a-z0-9_]*$/;
const URL_VAR_RE = /\{\{\s*1\s*\}\}/g;
const HEADER_FORMATS_MEDIA = ['IMAGE', 'VIDEO', 'DOCUMENT'];
const HEADER_FORMATS = ['TEXT', ...HEADER_FORMATS_MEDIA, 'LOCATION'];

function bodyVarIndices(body) {
  const seen = new Set();
  for (const m of String(body || '').matchAll(VAR_RE)) seen.add(Number(m[1]));
  return [...seen].sort((a, b) => a - b);
}

function templateVariables(text) {
  const keys = [];
  const seen = new Set();
  for (const m of String(text || '').matchAll(ANY_VAR_RE)) {
    const key = m[1];
    if (seen.has(key)) continue;
    seen.add(key);
    keys.push(key);
  }
  const allNumeric = keys.every((k) => /^\d+$/.test(k));
  return allNumeric ? keys.sort((a, b) => Number(a) - Number(b)) : keys;
}

function isPositionalKey(key) { return /^\d+$/.test(String(key)); }

// A positional text-header {{1}} is its own Meta parameter, separate from body {{1}}, so its CRM
// binding lives under this dedicated variable_map key (named header variables keep their name —
// a header {{first_name}} and a body {{first_name}} are legitimately one value).
const HEADER_BINDING_KEY = 'header';
function headerBinding(variableMap, key) {
  const vm = variableMap || {};
  if (isPositionalKey(key)) return vm[HEADER_BINDING_KEY] != null ? vm[HEADER_BINDING_KEY] : vm[String(key)];
  return vm[String(key)];
}

// 'POSITIONAL' | 'NAMED' | null (no variables). Throws code template_variable_format_mixed when
// one text mixes both styles, or template_variable_name_invalid for an illegal named key.
function detectParameterFormat(texts) {
  let positional = false;
  let named = false;
  for (const text of [].concat(texts || [])) {
    for (const key of templateVariables(text)) {
      if (isPositionalKey(key)) positional = true;
      else {
        if (!NAMED_KEY_RE.test(key)) {
          const err = new Error(`Invalid variable name {{${key}}} — use lowercase letters, digits and underscores`);
          err.code = 'template_variable_name_invalid';
          err.detail = key;
          throw err;
        }
        named = true;
      }
    }
  }
  if (positional && named) {
    const err = new Error('A template cannot mix {{1}} and {{name}} variables');
    err.code = 'template_variable_format_mixed';
    throw err;
  }
  return positional ? 'POSITIONAL' : named ? 'NAMED' : null;
}

function urlButtonHasVariable(url) {
  return /\{\{\s*1\s*\}\}/.test(String(url || ''));
}

// A realistic sample value per variable for Meta's required `example` (see buildComponents).
// Derived from the variable's binding: a known CRM field → a lifelike value; a custom field
// ('cf:key') → its key; 'manual'/unbound → a generic sample. Meta only needs the count to
// match and the values to be non-empty / non-URL, so these are purely illustrative.
const SAMPLE = {
  name: 'Ravi Kumar', first_name: 'Ravi', last_name: 'Kumar', phone: '+919000000000',
  email: 'ravi@example.com', city: 'Mumbai', state: 'Maharashtra', dob: '1990-01-12',
  doa: '2015-02-14', gender: 'Male', marital_status: 'Married',
  lifecycle_stage: 'Customer', temperature: 'Hot',
  order_id: 'ORD-10421', amount: '₹1,250', date: '12 Jan', time: '10:30 AM', otp: '482913',
};
function sampleFor(binding, key) {
  if (binding && binding !== '__manual__') {
    const bk = binding.startsWith('cf:') ? binding.slice(3) : binding;
    return SAMPLE[bk] || bk;
  }
  if (isPositionalKey(key)) return `Sample ${key}`;
  return SAMPLE[key] || `Sample ${String(key).replace(/_/g, ' ')}`;
}

function exampleFor(keys, variableMap, { positionalField, namedField }) {
  const vm = variableMap || {};
  if (!keys.length) return null;
  if (keys.every(isPositionalKey)) {
    return { [positionalField]: keys.map((k) => sampleFor(vm[String(k)], k)) };
  }
  return { [namedField]: keys.map((k) => ({ param_name: k, example: sampleFor(vm[String(k)], k) })) };
}

// Build Meta's `components` array (HEADER? + BODY + FOOTER? + BUTTONS?) from the composer fields.
// Variables live inline in `body` / `headerText` ({{1}} positional or {{name}} named — never
// both). Order matters (Meta renders top-to-bottom).
// CRITICAL: Meta REJECTS a template whose BODY/HEADER has variables unless the component carries a
// matching `example` (body_text / body_text_named_params, header_text / header_text_named_params),
// so the samples are synthesised from the per-variable bindings (`variableMap`).
// Media headers carry `example.header_handle` — a Resumable-Upload handle (`headerHandle`), falling
// back to the raw URL only for callers that pre-resolved nothing (kept for unit tests / previews).
function buildComponents({ body, headerText, headerType, headerMediaUrl, headerHandle, footerText, buttons }, variableMap) {
  const components = [];
  // Header is EITHER text OR media (IMAGE/VIDEO/DOCUMENT) OR a LOCATION placeholder — never two.
  const ht = headerType || (headerText ? 'TEXT' : null);
  if (ht === 'TEXT' && headerText) {
    const header = { type: 'HEADER', format: 'TEXT', text: headerText };
    const headerKeys = templateVariables(headerText);
    if (headerKeys.length) {
      const key = headerKeys[0];
      const sample = sampleFor(headerBinding(variableMap, key), key);
      header.example = isPositionalKey(key)
        ? { header_text: [sample] }
        : { header_text_named_params: [{ param_name: key, example: sample }] };
    }
    components.push(header);
  } else if (HEADER_FORMATS_MEDIA.includes(ht) && (headerHandle || headerMediaUrl)) {
    components.push({ type: 'HEADER', format: ht, example: { header_handle: [headerHandle || headerMediaUrl] } });
  } else if (ht === 'LOCATION') {
    components.push({ type: 'HEADER', format: 'LOCATION' });
  }
  const bodyComponent = { type: 'BODY', text: body };
  const bodyExample = exampleFor(templateVariables(body), variableMap, {
    positionalField: 'body_text', namedField: 'body_text_named_params',
  });
  if (bodyExample) {
    bodyComponent.example = bodyExample.body_text
      ? { body_text: [bodyExample.body_text] }
      : bodyExample;
  }
  components.push(bodyComponent);
  if (footerText) components.push({ type: 'FOOTER', text: footerText });
  if (Array.isArray(buttons) && buttons.length) {
    components.push({ type: 'BUTTONS', buttons: buttons.map(bspButton) });
  }
  return components;
}

// ---- Media-header sample upload (Meta Resumable Upload API) ---------------------------------
// A Cloud API media-header template must carry a media HANDLE in example.header_handle — a plain
// URL is rejected. The handle comes from the Resumable Upload API against the token's own app:
//   POST /{APP_ID}/uploads?file_length&file_type&file_name  → { id: 'upload:…' }
//   POST /upload:…  (Authorization: OAuth <token>, file_offset: 0, binary body) → { h: '…' }
// The app id is resolved from the token itself (GET /app) so embedded-signup tenants (our app)
// and own-Cloud-API tenants (their app) both work without extra configuration.
const MAX_TEMPLATE_MEDIA_BYTES = 32 * 1024 * 1024;
const MEDIA_UPLOAD_TIMEOUT_MS = 60_000;
// What the Resumable Upload API accepts for template samples (WebP is NOT accepted).
const RESUMABLE_UPLOAD_TYPES = new Set(['image/jpeg', 'image/png', 'application/pdf', 'video/mp4']);
function normalizeMediaType(raw) {
  const t = String(raw || 'application/octet-stream').split(';')[0].trim().toLowerCase();
  return t === 'image/jpg' ? 'image/jpeg' : t;
}

// Read a response body with a hard byte cap and its own deadline — never buffer first and check
// later (a 1 GB object must not be pulled into memory before being rejected).
async function readBodyCapped(res, cap, timeoutMs) {
  if (!res.body) return Buffer.alloc(0);
  const reader = res.body.getReader();
  const timer = setTimeout(() => { reader.cancel(new Error('timeout')).catch(() => {}); }, timeoutMs);
  const chunks = [];
  let total = 0;
  try {
    for (;;) {
      const { done, value } = await reader.read();
      if (done) break;
      total += value.length;
      if (total > cap) {
        await reader.cancel().catch(() => {});
        throw new BspError('template media too large', { provider: 'cloud_api', code: 'media_too_large', detail: `over ${cap} bytes` });
      }
      chunks.push(Buffer.from(value));
    }
  } catch (e) {
    if (e instanceof BspError) throw e;
    throw new BspError(`template media read failed: ${e.message}`, { provider: 'cloud_api', code: 'media_fetch_failed', detail: e.message });
  } finally {
    clearTimeout(timer);
  }
  return Buffer.concat(chunks, total);
}

async function fetchWithDeadline(url, opts, timeoutMs) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    return await fetch(url, { ...opts, signal: controller.signal });
  } catch (e) {
    if (e.name === 'AbortError') throw new BspError('cloud_api media upload timed out', { provider: 'cloud_api', code: 'timeout' });
    throw new BspError(`cloud_api network error: ${e.message}`, { provider: 'cloud_api', code: 'network' });
  } finally {
    clearTimeout(timer);
  }
}

async function readGraphJson(res, what, secrets = []) {
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = null; } }
  if (!res.ok) {
    const err = json && typeof json === 'object' ? json.error : null;
    const detail = redactSecrets(err && typeof err === 'object'
      ? [err.message, err.type && `type=${err.type}`, err.code != null && `code=${err.code}`].filter(Boolean).join(' - ')
      : (text || '').slice(0, 500), secrets);
    throw new BspError(`cloud_api ${what} responded ${res.status}${detail ? `: ${detail}` : ''}`, {
      provider: 'cloud_api', status: res.status, code: 'media_handle_upload_failed', detail,
    });
  }
  return json || {};
}

function mediaFileName(mediaUrl, contentType) {
  try {
    const base = decodeURIComponent(new URL(mediaUrl).pathname.split('/').pop() || '');
    if (base && /\.[a-z0-9]{2,5}$/i.test(base)) return base.slice(0, 120);
  } catch { /* fall through */ }
  const ext = { 'image/jpeg': 'jpg', 'image/png': 'png', 'video/mp4': 'mp4', 'application/pdf': 'pdf' }[contentType] || 'bin';
  return `template-sample.${ext}`;
}

async function uploadTemplateMediaHandle(cfg, mediaUrl) {
  const ver = config.bsp.graphApiVersion;
  // 1. Fetch the sample bytes from our own public bucket URL.
  const src = await fetchWithDeadline(mediaUrl, { method: 'GET' }, MEDIA_UPLOAD_TIMEOUT_MS);
  if (!src.ok) {
    throw new BspError(`template media fetch responded ${src.status}`, {
      provider: 'cloud_api', status: src.status, code: 'media_fetch_failed', detail: `HTTP ${src.status} from media URL`,
    });
  }
  const contentType = normalizeMediaType(src.headers.get('content-type'));
  if (!RESUMABLE_UPLOAD_TYPES.has(contentType)) {
    await src.body?.cancel().catch(() => {});
    throw new BspError('template media type not accepted by Meta', {
      provider: 'cloud_api', code: 'media_type_unsupported', detail: `${contentType} — use JPG, PNG, PDF or MP4`,
    });
  }
  const declared = Number(src.headers.get('content-length'));
  if (Number.isFinite(declared) && declared > MAX_TEMPLATE_MEDIA_BYTES) {
    await src.body?.cancel().catch(() => {});
    throw new BspError('template media too large', { provider: 'cloud_api', code: 'media_too_large', detail: `${declared} bytes` });
  }
  const bytes = await readBodyCapped(src, MAX_TEMPLATE_MEDIA_BYTES, MEDIA_UPLOAD_TIMEOUT_MS);
  if (!bytes.length) {
    throw new BspError('template media is empty', { provider: 'cloud_api', code: 'media_fetch_failed', detail: 'empty file' });
  }
  // 2. Whose app is this token? (our ES app or the client's own app — both valid upload targets)
  const app = await graphGet(cfg, `https://graph.facebook.com/${ver}/app?fields=id`);
  const appId = app && app.id ? String(app.id) : null;
  if (!appId) {
    throw new BspError('could not resolve the Meta app for this token', {
      provider: 'cloud_api', code: 'media_handle_upload_failed', detail: 'GET /app returned no id',
    });
  }
  // 3. Open the upload session.
  const fileName = mediaFileName(mediaUrl, contentType);
  const sessionUrl = `https://graph.facebook.com/${ver}/${appId}/uploads?file_length=${bytes.length}` +
    `&file_type=${encodeURIComponent(contentType)}&file_name=${encodeURIComponent(fileName)}`;
  const sessionRes = await fetchWithDeadline(sessionUrl, {
    method: 'POST', headers: { authorization: `Bearer ${cfg.cloudAccessToken}` },
  }, MEDIA_UPLOAD_TIMEOUT_MS);
  const session = await readGraphJson(sessionRes, 'upload session', [cfg.cloudAccessToken]);
  const sessionId = session.id ? String(session.id) : null;
  if (!sessionId) {
    throw new BspError('upload session returned no id', { provider: 'cloud_api', code: 'media_handle_upload_failed', detail: 'no session id' });
  }
  // 4. Send the bytes; Meta answers with the handle.
  const uploadRes = await fetchWithDeadline(`https://graph.facebook.com/${ver}/${sessionId}`, {
    method: 'POST',
    headers: {
      authorization: `OAuth ${cfg.cloudAccessToken}`,
      file_offset: '0',
      'content-type': contentType,
      'content-length': String(bytes.length),
    },
    body: bytes,
  }, MEDIA_UPLOAD_TIMEOUT_MS);
  const uploaded = await readGraphJson(uploadRes, 'upload', [cfg.cloudAccessToken]);
  const handle = uploaded.h ? String(uploaded.h) : null;
  if (!handle) {
    throw new BspError('upload returned no handle', { provider: 'cloud_api', code: 'media_handle_upload_failed', detail: 'no handle' });
  }
  return { handle, appId, bytes: bytes.length, contentType, fileName };
}

// Submit a template to Meta Cloud API direct (the ONLY provider — Day 92; 360Dialog removed
// per docs/WHATSAPP-PROVIDER-DECISION.md). Submits to Graph /message_templates.
async function submitToBsp(cfg, { name, language, category, body, headerText, headerType, headerMediaUrl, footerText, buttons, variableMap, parameterFormat }) {
  const provider = 'cloud_api';
  if (!cfg || !cfg.cloudAccessToken || !cfg.cloudWabaId) {
    throw new BspError('Cloud API not configured', { provider, code: 'unconfigured' });
  }
  let headerHandle = null;
  let mediaUpload = null;
  if (HEADER_FORMATS_MEDIA.includes(headerType)) {
    if (!headerMediaUrl) {
      throw new BspError('media header needs a sample file', { provider, code: 'header_media_required' });
    }
    mediaUpload = await uploadTemplateMediaHandle(cfg, headerMediaUrl);
    headerHandle = mediaUpload.handle;
  }
  const format = parameterFormat || detectParameterFormat([body, headerType === 'TEXT' ? headerText : null]);
  const payload = {
    name,
    language,
    category,
    allow_category_change: true, // let Meta auto-recategorise instead of rejecting
    components: buildComponents({ body, headerText, headerType, headerMediaUrl, headerHandle, footerText, buttons }, variableMap),
  };
  if (format === 'NAMED') payload.parameter_format = 'NAMED';

  const url = `https://graph.facebook.com/${config.bsp.graphApiVersion}/${cfg.cloudWabaId}/message_templates`;
  const res = await httpPostJson(
    provider,
    url,
    { authorization: `Bearer ${cfg.cloudAccessToken}` },
    payload,
  );
  const raw = res.raw || {};
  const id = raw.id != null ? raw.id : raw.message_template_id;
  return {
    provider, metaTemplateId: id != null ? String(id) : null, bspStatus: raw.status || null, raw,
    parameterFormat: format || 'POSITIONAL', headerHandle, mediaUpload,
  };
}

// ---- Send-time components (shared by manual send, broadcasts, automations) -----------------
// Turns a stored template row + the caller's values into the Cloud API `components` array:
//   header  — media link (template default or a per-send override), LOCATION pin, or a text
//             header variable; body — positional or named (parameter_name) text params;
//   buttons — dynamic URL suffix (sub_type url) and OTP copy_code (coupon_code).
// Throws { code: 'missing_template_value', detail } for any unfilled variable and
// { code: 'header_location_required' } for a LOCATION template sent without coordinates, so
// every path fails closed with the same reason strings.
function templateMissing(key) {
  const err = new Error(`Missing template value for ${key}`);
  err.code = 'missing_template_value';
  err.detail = key;
  return err;
}

function templateInvalid(key, why) {
  const err = new Error(`Invalid template value for ${key}: ${why}`);
  err.code = 'template_value_invalid';
  err.detail = `${key}: ${why}`;
  return err;
}

const OTP_CODE_MAX_CHARS = 15;

// Normalise caller-supplied body values (array in variable order, or an object keyed by variable)
// into an object keyed by the template's variable keys. Missing entries stay undefined.
function templateValueMap(keys, values) {
  const out = {};
  if (Array.isArray(values)) {
    keys.forEach((k, i) => { if (values[i] != null && String(values[i]).trim() !== '') out[k] = String(values[i]); });
  } else if (values && typeof values === 'object') {
    for (const k of keys) {
      const v = values[k];
      if (v != null && String(v).trim() !== '') out[k] = String(v);
    }
  }
  return out;
}

// Render a template text with a key→value map; an unfilled variable keeps its {{key}} so a
// preview shows what's still missing.
function renderTemplateText(text, values) {
  const map = values || {};
  return String(text || '').replace(ANY_VAR_RE, (match, key) => (map[key] == null || map[key] === '' ? match : map[key]));
}

function normalizeLocation(loc) {
  if (!loc || typeof loc !== 'object') return null;
  const lat = Number(loc.latitude);
  const lng = Number(loc.longitude);
  if (!Number.isFinite(lat) || !Number.isFinite(lng)) return null;
  if (lat < -90 || lat > 90 || lng < -180 || lng > 180) return null;
  // Meta's location header parameter needs latitude, longitude, name AND address.
  const name = loc.name != null ? String(loc.name).trim() : '';
  const address = loc.address != null ? String(loc.address).trim() : '';
  if (!name || !address) return null;
  return { latitude: String(lat), longitude: String(lng), name: name.slice(0, 200), address: address.slice(0, 300) };
}

function buildSendComponents(template, { bodyParams, headerParam, headerMediaUrl, headerLocation, buttonParams } = {}) {
  const components = [];
  const headerType = template.header_type || (template.header_text ? 'TEXT' : null);
  const fmt = { IMAGE: 'image', VIDEO: 'video', DOCUMENT: 'document' }[headerType];
  if (fmt) {
    const link = headerMediaUrl || template.header_media_url;
    if (!link) throw templateMissing('header_media');
    const media = { link };
    if (fmt === 'document') {
      const name = mediaFileName(link, 'application/pdf');
      if (name && name !== 'template-sample.pdf') media.filename = name;
    }
    components.push({ type: 'header', parameters: [{ type: fmt, [fmt]: media }] });
  } else if (headerType === 'LOCATION') {
    const location = normalizeLocation(headerLocation);
    if (!location) {
      const err = new Error('This template needs a location for its header');
      err.code = 'header_location_required';
      throw err;
    }
    components.push({ type: 'header', parameters: [{ type: 'location', location }] });
  } else if (headerType === 'TEXT' && template.header_text) {
    const headerKeys = templateVariables(template.header_text).slice(0, 1);
    if (headerKeys.length) {
      const key = headerKeys[0];
      const value = headerParam != null && String(headerParam).trim() !== '' ? String(headerParam) : null;
      if (!value) throw templateMissing(isPositionalKey(key) ? 'header' : key);
      const param = { type: 'text', text: value };
      if (!isPositionalKey(key)) param.parameter_name = key;
      components.push({ type: 'header', parameters: [param] });
    }
  }
  const keys = templateVariables(template.body);
  if (keys.length) {
    const values = templateValueMap(keys, bodyParams);
    const parameters = keys.map((k) => {
      const value = values[k];
      if (value == null) throw templateMissing(isPositionalKey(k) ? `{{${k}}}` : k);
      const param = { type: 'text', text: value };
      if (!isPositionalKey(k)) param.parameter_name = k;
      return param;
    });
    components.push({ type: 'body', parameters });
  }
  const buttons = Array.isArray(template.buttons) ? template.buttons : [];
  buttons.forEach((b, index) => {
    if (!b || typeof b !== 'object') return;
    const supplied = Array.isArray(buttonParams) ? buttonParams[index] : (buttonParams || {})[String(index)];
    if (b.type === 'URL' && urlButtonHasVariable(b.url)) {
      const value = supplied != null && String(supplied).trim() !== '' ? String(supplied) : null;
      if (!value) throw templateMissing(`button_${index}`);
      components.push({ type: 'button', sub_type: 'url', index: String(index), parameters: [{ type: 'text', text: value }] });
    } else if (b.type === 'COPY_CODE') {
      // The template was created as Meta's AUTHENTICATION OTP button ({type:'OTP', otp_type:'COPY_CODE'}),
      // whose SEND shape is sub_type 'url' with the code as a text parameter (max 15 characters).
      const value = supplied != null && String(supplied).trim() !== '' ? String(supplied).trim() : null;
      if (!value) throw templateMissing(`button_${index}`);
      if (value.length > OTP_CODE_MAX_CHARS) throw templateInvalid(`button_${index}`, `OTP codes are at most ${OTP_CODE_MAX_CHARS} characters`);
      components.push({ type: 'button', sub_type: 'url', index: String(index), parameters: [{ type: 'text', text: value }] });
    }
  });
  return components;
}

// What a sender must supply for this template (drives the fill UI and bulk validation).
function templateSendRequirements(template) {
  const headerType = template.header_type || (template.header_text ? 'TEXT' : null);
  const headerKeys = headerType === 'TEXT' ? templateVariables(template.header_text).slice(0, 1) : [];
  const buttons = Array.isArray(template.buttons) ? template.buttons : [];
  return {
    parameterFormat: template.parameter_format || detectParameterFormat([template.body, headerType === 'TEXT' ? template.header_text : null]) || 'POSITIONAL',
    headerType,
    headerMedia: HEADER_FORMATS_MEDIA.includes(headerType),
    headerLocation: headerType === 'LOCATION',
    headerVariable: headerKeys[0] || null,
    bodyKeys: templateVariables(template.body),
    buttonInputs: buttons
      .map((b, index) => (b && b.type === 'URL' && urlButtonHasVariable(b.url)
        ? { index, kind: 'url', text: b.text, url: b.url }
        : b && b.type === 'COPY_CODE' ? { index, kind: 'copy_code', text: b.text || 'Copy code' } : null))
      .filter(Boolean),
  };
}

// Meta status event → our status enum.
const STATUS_MAP = { APPROVED: 'approved', REJECTED: 'rejected', PAUSED: 'paused', DISABLED: 'disabled', FLAGGED: 'paused' };
// Meta quality score → our rating (GREEN/YELLOW/RED == HIGH/MEDIUM/LOW; also accept HIGH/MEDIUM/LOW directly).
const QUALITY_MAP = { GREEN: 'HIGH', YELLOW: 'MEDIUM', RED: 'LOW', HIGH: 'HIGH', MEDIUM: 'MEDIUM', LOW: 'LOW' };
const CATEGORY_MAP = { MARKETING: 'MARKETING', UTILITY: 'UTILITY', AUTHENTICATION: 'AUTHENTICATION' };

function normalizeTemplateCategory(value) {
  return CATEGORY_MAP[String(value || '').trim().toUpperCase()] || null;
}

function normalizeTemplateStatus(value) {
  const raw = String(value || '').trim().toUpperCase();
  if (raw === 'PENDING' || raw === 'IN_REVIEW') return 'pending';
  return STATUS_MAP[raw] || null;
}

function normalizeTemplateQuality(value) {
  if (value && typeof value === 'object') {
    return QUALITY_MAP[value.score] || QUALITY_MAP[value.quality_score] || null;
  }
  return QUALITY_MAP[value] || null;
}

async function graphGet(cfg, path) {
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), config.bsp.sendTimeoutMs);
  let res;
  try {
    res = await fetch(path, {
      method: 'GET',
      headers: { authorization: `Bearer ${cfg.cloudAccessToken}` },
      signal: controller.signal,
    });
  } catch (e) {
    if (e.name === 'AbortError') throw new BspError('cloud_api timed out', { provider: 'cloud_api', code: 'timeout' });
    throw new BspError(`cloud_api network error: ${e.message}`, { provider: 'cloud_api', code: 'network' });
  } finally {
    clearTimeout(timer);
  }
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = null; } }
  if (!res.ok) {
    const err = json && typeof json === 'object' ? json.error : null;
    const detail = redactSecrets(err && typeof err === 'object'
      ? [err.message, err.type && `type=${err.type}`, err.code != null && `code=${err.code}`].filter(Boolean).join(' - ')
      : (text || '').slice(0, 500), [cfg.cloudAccessToken]);
    throw new BspError(`cloud_api responded ${res.status}${detail ? `: ${detail}` : ''}`, {
      provider: 'cloud_api', status: res.status, code: err && err.code, detail,
    });
  }
  return json || {};
}

async function fetchCloudTemplates(cfg) {
  if (!cfg || cfg.activeBsp !== 'cloud_api') {
    throw new BspError('Cloud API template sync is only available for Cloud API tenants', {
      provider: 'cloud_api', code: 'unsupported_provider',
    });
  }
  if (!cfg.cloudAccessToken || !cfg.cloudWabaId) {
    throw new BspError('Cloud API not configured', { provider: 'cloud_api', code: 'unconfigured' });
  }

  const fields = [
    'id',
    'name',
    'language',
    'status',
    'category',
    'quality_score',
    'rejected_reason',
  ].join(',');
  let url = `https://graph.facebook.com/${config.bsp.graphApiVersion}/${cfg.cloudWabaId}/message_templates?fields=${encodeURIComponent(fields)}&limit=100`;
  const out = [];
  for (let page = 0; url && page < 10; page += 1) {
    const json = await graphGet(cfg, url);
    if (Array.isArray(json.data)) out.push(...json.data);
    url = json.paging && typeof json.paging.next === 'string' ? json.paging.next : null;
  }
  return out;
}

async function syncTemplatesFromBsp(client, tenantId, cfg) {
  const remote = await fetchCloudTemplates(cfg);
  let updated = 0;
  for (const item of remote) {
    if (!item || !item.name || !item.language) continue;
    const status = normalizeTemplateStatus(item.status);
    const category = normalizeTemplateCategory(item.category);
    const quality = normalizeTemplateQuality(item.quality_score);
    const metaTemplateId = item.id != null ? String(item.id) : null;
    const rejectionReason = item.rejected_reason || null;
    const r = await client.query(
      `UPDATE anvatrix.whatsapp_templates
          SET status = COALESCE($4, status),
              category = COALESCE($5, category),
              quality_rating = COALESCE($6, quality_rating),
              rejection_reason = CASE WHEN COALESCE($4, status) = 'rejected' THEN COALESCE($7, rejection_reason) ELSE rejection_reason END,
              meta_template_id = COALESCE(meta_template_id, $8),
              updated_at = CASE
                WHEN COALESCE($4, status) IS DISTINCT FROM status
                  OR COALESCE($5, category) IS DISTINCT FROM category
                  OR COALESCE($6, quality_rating) IS DISTINCT FROM quality_rating
                  OR COALESCE(meta_template_id, $8) IS DISTINCT FROM meta_template_id
                THEN now()
                ELSE updated_at
              END
        WHERE tenant_id = $1
          AND name = $2
          AND (
            lower(language) = lower($3)
            OR lower(language) = lower(split_part($3, '_', 1))
            OR lower(split_part(language, '_', 1)) = lower(split_part($3, '_', 1))
          )`,
      [tenantId, item.name, item.language, status, category, quality, rejectionReason, metaTemplateId],
    );
    updated += r.rowCount;
  }
  return { updated, fetched: remote.length };
}

// Apply ONE parsed template event (from the webhook) to the matching row (by name+language).
// RLS-scoped `client` (withTenant). Returns true if a row was updated.
async function applyTemplateEvent(client, tenantId, ev) {
  if (!ev || !ev.name || !ev.language) return false;
  if (ev.kind === 'status') {
    const status = STATUS_MAP[ev.event];
    if (!status) return false;
    const r = await client.query(
      `UPDATE anvatrix.whatsapp_templates
          SET status = $4,
              rejection_reason = CASE WHEN $4 = 'rejected' THEN $5 ELSE rejection_reason END,
              meta_template_id = COALESCE(meta_template_id, $6),
              updated_at = now()
        WHERE tenant_id = $1
          AND name = $2
          AND (
            lower(language) = lower($3)
            OR lower(language) = lower(split_part($3, '_', 1))
            OR lower(split_part(language, '_', 1)) = lower(split_part($3, '_', 1))
          )`,
      [tenantId, ev.name, ev.language, status, ev.reason || null, ev.metaTemplateId],
    );
    return r.rowCount > 0;
  }
  if (ev.kind === 'quality') {
    const rating = QUALITY_MAP[ev.qualityScore];
    if (!rating) return false;
    const r = await client.query(
      `UPDATE anvatrix.whatsapp_templates SET quality_rating = $4, updated_at = now()
        WHERE tenant_id = $1
          AND name = $2
          AND (
            lower(language) = lower($3)
            OR lower(language) = lower(split_part($3, '_', 1))
            OR lower(split_part(language, '_', 1)) = lower(split_part($3, '_', 1))
          )`,
      [tenantId, ev.name, ev.language, rating],
    );
    return r.rowCount > 0;
  }
  if (ev.kind === 'category') {
    const category = normalizeTemplateCategory(ev.category);
    if (!category) return false;
    const r = await client.query(
      `UPDATE anvatrix.whatsapp_templates
          SET category = $4,
              meta_template_id = COALESCE(meta_template_id, $5),
              updated_at = now()
        WHERE tenant_id = $1
          AND name = $2
          AND (
            lower(language) = lower($3)
            OR lower(language) = lower(split_part($3, '_', 1))
            OR lower(split_part(language, '_', 1)) = lower(split_part($3, '_', 1))
          )`,
      [tenantId, ev.name, ev.language, category, ev.metaTemplateId || null],
    );
    return r.rowCount > 0;
  }
  return false;
}

module.exports = {
  templateTableReady,
  templateComponentsReady,
  templateVariableMapReady,
  templateHeaderMediaReady,
  templateParameterFormatReady,
  buildComponents,
  bodyVarIndices,
  templateVariables,
  detectParameterFormat,
  isPositionalKey,
  HEADER_BINDING_KEY,
  headerBinding,
  OTP_CODE_MAX_CHARS,
  urlButtonHasVariable,
  uploadTemplateMediaHandle,
  buildSendComponents,
  templateValueMap,
  renderTemplateText,
  normalizeLocation,
  templateSendRequirements,
  HEADER_FORMATS,
  HEADER_FORMATS_MEDIA,
  normalizeTemplatePhoneNumber,
  normalizeTemplateCategory,
  normalizeTemplateStatus,
  normalizeTemplateQuality,
  submitToBsp,
  syncTemplatesFromBsp,
  applyTemplateEvent,
};
