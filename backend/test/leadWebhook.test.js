'use strict';
// Day 118 — leadWebhook pure-helper tests: lenient mapping (aliases, number coercion, nesting,
// overrides), deterministic submissionId, and timing-safe HMAC verification.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');
const {
  mapPayload, computeSubmissionId, verifyHmacSignature, genWebhookKey,
} = require('../src/services/leadWebhook');

test('mapPayload resolves common Zapier/landing aliases out of the box', () => {
  const m = mapPayload({ full_name: 'Asha Rao', mobile: '9198765432', email_address: 'asha@example.com', town: 'Pune' });
  assert.equal(m.name, 'Asha Rao');
  assert.equal(m.phoneRaw, '9198765432');
  assert.equal(m.emailRaw, 'asha@example.com');
  assert.equal(m.city, 'Pune');
});

test('mapPayload coerces a JSON-number phone to a string (the #1 real-world case)', () => {
  const m = mapPayload({ name: 'A', phone: 9198765432 });
  assert.equal(m.phoneRaw, '9198765432');
});

test('mapPayload flattens one level of nesting ({contact:{phone}})', () => {
  const m = mapPayload({ name: 'A', contact: { phone: '9198765432', email: 'a@b.com' } });
  assert.equal(m.phoneRaw, '9198765432');
  assert.equal(m.emailRaw, 'a@b.com');
});

test('mapPayload: a top-level null does NOT clobber a nested value (Zapier Formatter leaves nulls)', () => {
  const m = mapPayload({ phone: null, contact: { phone: '9198765432' } });
  assert.equal(m.phoneRaw, '9198765432');
});

test('mapPayload honours a per-webhook field_map override', () => {
  const m = mapPayload({ Telephone: '9198765432', Naam: 'Asha' }, { phone: 'Telephone', name: 'Naam' });
  assert.equal(m.phoneRaw, '9198765432');
  assert.equal(m.name, 'Asha');
});

test('mapPayload captures UTM + an explicit id', () => {
  const m = mapPayload({ email: 'a@b.com', utm_source: 'google', utm_campaign: 'spring', event_id: 'evt_123' });
  assert.equal(m.utm.utmSource, 'google');
  assert.equal(m.utm.utmCampaign, 'spring');
  assert.equal(m.explicitId, 'evt_123');
});

test('mapPayload reads an event note only through an explicit field map', () => {
  const payload = { email: 'lead@example.com', message: 'A showroom visit' };
  assert.equal(mapPayload(payload).eventNote, '');
  const mapped = mapPayload(payload, { event_note: 'message' });
  assert.equal(mapped.eventNote, 'A showroom visit');
  assert.equal(mapped.customFields.message, 'A showroom visit');
});

test('computeSubmissionId: explicit id wins; else a stable identity hash', () => {
  assert.equal(computeSubmissionId({ webhookKey: 'wh_x', explicitId: 'evt_9', phoneE164: '+91...' }), 'evt_9');
  const a = computeSubmissionId({ webhookKey: 'wh_x', phoneE164: '+919198765432', emailNormalized: 'a@b.com' });
  const b = computeSubmissionId({ webhookKey: 'wh_x', phoneE164: '+919198765432', emailNormalized: 'a@b.com' });
  assert.equal(a, b); // stable across identical retries
  assert.notEqual(a, computeSubmissionId({ webhookKey: 'wh_y', phoneE164: '+919198765432', emailNormalized: 'a@b.com' }));
});

test('verifyHmacSignature: valid sig true, wrong false, sha256= prefix stripped, missing secret false', () => {
  const raw = Buffer.from('{"name":"A"}');
  const secret = 'shh';
  const sig = crypto.createHmac('sha256', secret).update(raw).digest('hex');
  assert.equal(verifyHmacSignature(raw, sig, secret), true);
  assert.equal(verifyHmacSignature(raw, `sha256=${sig}`, secret), true);
  assert.equal(verifyHmacSignature(raw, sig, 'wrong'), false);
  assert.equal(verifyHmacSignature(raw, 'deadbeef', secret), false); // valid-hex but wrong length
  assert.equal(verifyHmacSignature(raw, 'not-hex!'.repeat(8), secret), false); // non-hex garbage
  assert.equal(verifyHmacSignature(raw, null, secret), false); // null signature header
  assert.equal(verifyHmacSignature(raw, sig, null), false);
  assert.equal(verifyHmacSignature(raw, '', secret), false);
});

test('genWebhookKey is an opaque wh_ key', () => {
  const k = genWebhookKey();
  assert.match(k, /^wh_[A-Za-z0-9_-]{20,}$/);
  assert.notEqual(genWebhookKey(), genWebhookKey()); // unique
});
