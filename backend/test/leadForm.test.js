'use strict';
// Day 113 — website form embed snippet (pure). The submit route + ingest are exercised end-to-end
// against a live DB; here we guard the copy-paste snippet's invariants so it can't silently regress.
const test = require('node:test');
const assert = require('node:assert');
const { embedSnippet, normalizeSettings } = require('../src/routes/leadForms');

test('embedSnippet posts to the public submit URL for the given key', () => {
  const s = embedSnippet('lf_abc123');
  assert.match(s, /\/v1\/public\/lead-forms\/lf_abc123/);
});

test('embedSnippet ships honeypot + consent + submission_id + urlencoded (no-preflight) POST', () => {
  const s = embedSnippet('lf_x');
  assert.match(s, /name="company_website"/); // honeypot trap
  assert.match(s, /name="consent"/); // DPDP consent checkbox
  assert.match(s, /submission_id/); // double-submit idempotency key
  assert.match(s, /application\/x-www-form-urlencoded/); // CORS simple request
});

test('embedSnippet omits the Turnstile widget when no site key is configured (dev/internal)', () => {
  const s = embedSnippet('lf_y');
  assert.ok(!/cf-turnstile/.test(s), 'no Turnstile widget without TURNSTILE_SITE_KEY');
});

// ── Day 114: settings-driven snippet + sanitizers ───────────────────────────────────────────────
test('normalizeSettings defaults an empty (D113) settings object to the full shape', () => {
  const s = normalizeSettings({});
  assert.equal(s.fields.length, 5);
  assert.equal(s.colors.primary, '#4f46e5');
  assert.match(s.success_message, /Thank you/);
  assert.equal(s.redirect_url, null);
});

test('normalizeSettings keeps at least one of phone/email enabled (ingest needs a reachable id)', () => {
  const s = normalizeSettings({
    fields: [
      { key: 'email', enabled: false },
      { key: 'phone', enabled: false },
    ],
  });
  const email = s.fields.find((f) => f.key === 'email');
  const phone = s.fields.find((f) => f.key === 'phone');
  assert.ok(email.enabled || phone.enabled, 'a reachable identity stays enabled');
});

test('normalizeSettings rejects a non-hex color and a non-http(s) redirect', () => {
  const s = normalizeSettings({
    colors: { primary: 'red;}</style>' },
    redirect_url: 'javascript:alert(1)',
  });
  assert.equal(s.colors.primary, '#4f46e5'); // bad color → default
  assert.equal(s.redirect_url, null); // javascript: → rejected
});

test('embedSnippet drops a disabled field and injects the chosen brand color', () => {
  const snip = embedSnippet('lf_z', {
    fields: [{ key: 'city', enabled: false }],
    colors: { primary: '#ff0000' },
  });
  assert.ok(!snip.includes('name="city"'), 'disabled city field is omitted');
  assert.ok(snip.includes('#ff0000'), 'brand color injected into inline style');
  assert.ok(snip.includes('name="email"'), 'other fields remain');
});

test('embedSnippet escapes a malicious label + neutralizes </script> in the success message', () => {
  const snip = embedSnippet('lf_w', {
    fields: [{ key: 'name', label: '<img src=x onerror=alert(1)>' }],
    success_message: 'hi</script><script>alert(1)</script>',
  });
  assert.ok(!snip.includes('<img src=x'), 'raw label tag must be escaped');
  assert.ok(snip.includes('&lt;img'), 'escaped label present');
  assert.ok(!snip.includes('</script><script>alert(1)'), 'message cannot break out of <script>');
  assert.ok(snip.includes('\\u003c'), 'message < is unicode-escaped');
});
