'use strict';
// ============================================================================
// Day 106 — Resend transport swap + bounce suppression. PURE unit tests (no DB, no live API).
// Under the suite both transports are disabled (config.smtp.enabled / config.email.enabled each bake
// in `!isTest`), so these assert the wiring + the contract the review flagged, never real delivery.
// ============================================================================
const { test } = require('node:test');
const assert = require('node:assert/strict');

const mail = require('../src/mail');
const suppression = require('../src/services/emailSuppression');
const { classifyResendEvent } = require('../src/routes/webhooks');

test('isEnabled() is false and send() is a no-op under the test suite (suite never hits a live API)', async () => {
  assert.equal(mail.isEnabled(), false);
  const r = await mail.send('real.customer@gmail.com', 'Subj', '<p>hi</p>');
  assert.deepEqual(r, { skipped: true });
});

test('buildPayload passes the GST PDF attachment (Buffer + contentType) + List-Unsubscribe header through UNCHANGED', () => {
  const pdf = Buffer.from('%PDF-1.4 fake-invoice-bytes');
  const payload = mail.buildPayload(
    'a@b.com',
    'Invoice',
    '<p>x</p>',
    [{ filename: 'INV-1.pdf', content: pdf, contentType: 'application/pdf' }],
    { 'List-Unsubscribe': '<https://x/unsub>' },
  );
  assert.equal(payload.to, 'a@b.com');
  assert.equal(payload.attachments.length, 1);
  assert.equal(payload.attachments[0].filename, 'INV-1.pdf');
  // The single most embarrassing reviewed bug: a botched buffer→base64 conversion corrupts the PDF.
  // resend@6 accepts a Buffer directly, so we pass it through — assert it stays the SAME Buffer.
  assert.ok(Buffer.isBuffer(payload.attachments[0].content), 'PDF stays a Buffer (no base64 mangling)');
  assert.equal(payload.attachments[0].content, pdf);
  assert.equal(payload.attachments[0].contentType, 'application/pdf');
  assert.equal(payload.headers['List-Unsubscribe'], '<https://x/unsub>');
  assert.match(payload.from, /<.+@.+>/); // "Name <addr>" — the single sending identity
});

test('buildPayload omits attachments/headers keys when none are given', () => {
  const payload = mail.buildPayload('a@b.com', 'S', '<p>x</p>');
  assert.equal('attachments' in payload, false);
  assert.equal('headers' in payload, false);
});

test('suppression scoping: hard_bounce blocks ALL mail; complaint blocks MARKETING only (no OTP lockout)', () => {
  // hard bounce → dead address → block transactional AND marketing
  assert.equal(suppression.decideSuppressed(['hard_bounce'], false), true);
  assert.equal(suppression.decideSuppressed(['hard_bounce'], true), true);
  // complaint → spam report → block marketing ONLY (a security/billing mail must still go through)
  assert.equal(suppression.decideSuppressed(['complaint'], false), false);
  assert.equal(suppression.decideSuppressed(['complaint'], true), true);
  // no suppression
  assert.equal(suppression.decideSuppressed([], true), false);
  assert.equal(suppression.decideSuppressed(['hard_bounce', 'complaint'], false), true);
});

test('isSuppressed is skipped under the test suite (never touches the DB on a send)', async () => {
  assert.equal(await suppression.isSuppressed('anyone@gmail.com', { marketing: true }), false);
  assert.equal(await suppression.isSuppressed('anyone@gmail.com', { marketing: false }), false);
});

test('normEmail lowercases + trims so suppression is case/space insensitive', () => {
  assert.equal(suppression.normEmail('  Dead@Example.COM '), 'dead@example.com');
  assert.equal(suppression.normEmail(null), '');
});

test('classifyResendEvent: only a PERMANENT bounce hard-suppresses; a soft/transient bounce does NOT', () => {
  const hard = classifyResendEvent({ type: 'email.bounced', data: { to: ['dead@x.com'], email_id: 'e1', bounce: { type: 'Permanent' } } });
  assert.equal(hard.suppressKind, 'hard_bounce');
  assert.equal(hard.recipient, 'dead@x.com');
  assert.equal(hard.resendEmailId, 'e1');

  const soft = classifyResendEvent({ type: 'email.bounced', data: { to: 'temp@x.com', bounce: { type: 'Transient' } } });
  assert.equal(soft.suppressKind, null, 'a soft/transient bounce must NOT suppress (no OTP lockout)');
  assert.equal(soft.recipient, 'temp@x.com');
});

test('classifyResendEvent: complaint → marketing-only suppression; delivered/opened → no suppression', () => {
  assert.equal(classifyResendEvent({ type: 'email.complained', data: { to: ['x@y.com'] } }).suppressKind, 'complaint');
  assert.equal(classifyResendEvent({ type: 'email.delivered', data: { to: ['x@y.com'] } }).suppressKind, null);
  assert.equal(classifyResendEvent({ type: 'email.opened', data: { to: ['x@y.com'] } }).suppressKind, null);
});

test('Resend webhook signature: svix verify accepts a correctly-signed body (as a Buffer) and rejects a tampered one', () => {
  const { Webhook } = require('svix');
  const secret = 'whsec_' + Buffer.from('day106-resend-webhook-test-secret').toString('base64');
  const wh = new Webhook(secret);
  const body = JSON.stringify({ type: 'email.complained', data: { to: ['x@y.com'] } });
  const id = 'msg_2NiWSg';
  const timestamp = new Date();
  const signature = wh.sign(id, timestamp, body);
  const headers = {
    'svix-id': id,
    'svix-timestamp': Math.floor(timestamp.getTime() / 1000).toString(),
    'svix-signature': signature,
  };
  // Good signature, raw body passed as a Buffer (exactly how the route passes req.rawBody) → verifies.
  const verified = wh.verify(Buffer.from(body), headers);
  assert.equal(verified.type, 'email.complained');
  // Tampered body → signature mismatch → throws (the route turns this into a 400).
  assert.throws(() => wh.verify(Buffer.from(body.replace('x@y.com', 'attacker@evil.com')), headers));
});
