// ============================================================================
// Day 133 — Outbound webhook HMAC signing (Sprint 27). Pure unit tests for services/webhookSign.js:
// the Stripe-style `Anvatrix-Signature: t=<ts>,v1=<hex>` header — format, verify roundtrip, replay
// window, and every tamper/mismatch path. No DB / no server.
// ============================================================================
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const crypto = require('node:crypto');

const sign = require('../src/services/webhookSign');

const SECRET = 'whsec_unit_test_secret';
const BODY = JSON.stringify({ id: '7', type: 'customer.created', data: { x: 1 } });
const T = 1750000000;

describe('webhookSign.signature', () => {
  it('produces a t=<ts>,v1=<hex> header with the HMAC over `${t}.${body}`', () => {
    const header = sign.signature(SECRET, BODY, T);
    assert.match(header, /^t=1750000000,v1=[0-9a-f]{64}$/);
    const expected = crypto.createHmac('sha256', SECRET).update(`${T}.${BODY}`).digest('hex');
    assert.equal(header, `t=${T},v1=${expected}`);
  });

  it('defaults the timestamp to the current unix second', () => {
    const before = Math.floor(Date.now() / 1000);
    const header = sign.signature(SECRET, BODY);
    const parsed = sign.parseHeader(header);
    assert.ok(parsed.t >= before && parsed.t <= before + 2, 'timestamp is ~now');
  });
});

describe('webhookSign.parseHeader', () => {
  it('parses a well-formed header', () => {
    assert.deepEqual(sign.parseHeader('t=123,v1=abcd'), { t: 123, v1: 'abcd' });
  });
  it('tolerates whitespace + ordering', () => {
    assert.deepEqual(sign.parseHeader(' v1=ff , t=9 '), { t: 9, v1: 'ff' });
  });
  it('returns null on a malformed / incomplete header', () => {
    assert.equal(sign.parseHeader('v1=abcd'), null); // no t
    assert.equal(sign.parseHeader('t=123'), null); // no v1
    assert.equal(sign.parseHeader('t=notanumber,v1=ab'), null);
    assert.equal(sign.parseHeader(''), null);
    assert.equal(sign.parseHeader(null), null);
  });
});

describe('webhookSign.verify', () => {
  it('verifies a signature it produced (roundtrip)', () => {
    const header = sign.signature(SECRET, BODY, T);
    assert.equal(sign.verify(SECRET, header, BODY, { nowSec: T }), true);
  });

  it('rejects a tampered body', () => {
    const header = sign.signature(SECRET, BODY, T);
    assert.equal(sign.verify(SECRET, header, BODY + ' ', { nowSec: T }), false);
  });

  it('rejects a wrong secret', () => {
    const header = sign.signature(SECRET, BODY, T);
    assert.equal(sign.verify('other_secret', header, BODY, { nowSec: T }), false);
  });

  it('rejects a stale timestamp outside the tolerance window', () => {
    const header = sign.signature(SECRET, BODY, T);
    // now is 10 minutes after the signature; default tolerance 300s → reject.
    assert.equal(sign.verify(SECRET, header, BODY, { nowSec: T + 600 }), false);
    // within tolerance → accept.
    assert.equal(sign.verify(SECRET, header, BODY, { nowSec: T + 120 }), true);
  });

  it('rejects a future timestamp outside tolerance (clock-skew replay guard both directions)', () => {
    const header = sign.signature(SECRET, BODY, T);
    assert.equal(sign.verify(SECRET, header, BODY, { nowSec: T - 600 }), false);
  });

  it('rejects a malformed header / empty secret', () => {
    assert.equal(sign.verify(SECRET, 'garbage', BODY, { nowSec: T }), false);
    assert.equal(sign.verify('', sign.signature(SECRET, BODY, T), BODY, { nowSec: T }), false);
  });

  it('rejects a v1 of the wrong byte length (timing-safe compare guard)', () => {
    assert.equal(sign.verify(SECRET, `t=${T},v1=abcd`, BODY, { nowSec: T }), false);
  });
});
