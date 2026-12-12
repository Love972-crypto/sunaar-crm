'use strict';
// Day 179 (embed token in the PATH) + Day 201 (credentials in QUERY STRINGS) — redactUrl
// is the ONE scrubber shared by the pino access log, Sentry beforeSend, and the tracing
// span filter. These tests lock the two live leak vectors the Day-201 review verified:
// the SSE access JWT (GET /v1/events?token=<live JWT>) and OAuth/verify/reset tokens.
const test = require('node:test');
const assert = require('node:assert');
const { redactUrl } = require('../src/logRedact');

test('embed token in the URL path is redacted (Day 179)', () => {
  assert.equal(redactUrl('/v1/embed/tok_abc123'), '/v1/embed/[redacted]');
  assert.equal(redactUrl('/v1/embed/tok_abc123?x=1'), '/v1/embed/[redacted]?x=1');
  assert.equal(redactUrl('https://crmapi.anvatrix.org/v1/embed/tok/extra'), 'https://crmapi.anvatrix.org/v1/embed/[redacted]/extra');
});

test('credential-bearing query params are scrubbed, value only (Day 201)', () => {
  // The SSE stream's live access JWT — the highest-value live leak.
  assert.equal(
    redactUrl('/v1/events?token=eyJhbGciOiJIUzI1NiJ9.payload.sig'),
    '/v1/events?token=[redacted]'
  );
  // Verify/reset links.
  assert.equal(redactUrl('/auth/reset?token=abc123&x=1'), '/auth/reset?token=[redacted]&x=1');
  // OAuth callbacks (Google Sheets / Meta): code + state.
  assert.equal(
    redactUrl('/v1/social/google/oauth/callback?code=4/0AbCd&state=st_1'),
    '/v1/social/google/oauth/callback?code=[redacted]&state=[redacted]'
  );
  // Meta Graph secrets on outbound URLs.
  assert.equal(
    redactUrl('https://graph.facebook.com/oauth/access_token?client_secret=SECRET&fb_exchange_token=TOK'),
    'https://graph.facebook.com/oauth/access_token?client_secret=[redacted]&fb_exchange_token=[redacted]'
  );
  assert.equal(redactUrl('/x?access_token=abc#frag'), '/x?access_token=[redacted]#frag', 'fragment preserved');
  assert.equal(redactUrl('/x?otp=123456'), '/x?otp=[redacted]');
  assert.equal(
    redactUrl('/v1/webhooks/meta?hub.mode=subscribe&hub.verify_token=SECRET&hub.challenge=123'),
    '/v1/webhooks/meta?hub.mode=subscribe&hub.verify_token=[redacted]&hub.challenge=123',
  );
});

test('benign params and non-strings pass through', () => {
  assert.equal(redactUrl('/v1/customers?page=2&stage=lead'), '/v1/customers?page=2&stage=lead');
  // Param NAMES that merely contain a sensitive word are not matched (boundary is [?&]name=).
  assert.equal(redactUrl('/x?tokenize=1'), '/x?tokenize=1');
  assert.equal(redactUrl(null), null);
  assert.equal(redactUrl(42), 42);
  assert.equal(redactUrl(undefined), undefined);
});
