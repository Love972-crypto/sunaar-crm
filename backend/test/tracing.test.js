'use strict';
// Day 201 — unit tests for the tracing module's PURE pieces (ignore-list, SQL utility
// filter, URL redaction, span drop rules, the processor/propagator decorators, and the
// isTest no-op gate). No provider is ever registered and no socket is ever opened here —
// initTracing() must be a hard no-op under the test suite, and that is itself asserted.
const test = require('node:test');
const assert = require('node:assert');
const { SpanKind } = require('@opentelemetry/api');

const tracing = require('../src/tracing');
const { config } = require('../src/config');

test('isTest gate: tracing is a complete no-op under the test suite', () => {
  assert.equal(config.isTest, true, 'suite must run with isTest true');
  assert.equal(config.tracing.enabled, false, 'tracing.enabled must be false under tests');
  assert.equal(tracing.initTracing(), false);
  assert.equal(tracing.isActive(), false);
});

test('shouldIgnoreIncoming: liveness, health, SSE and preflights are ignored', () => {
  const f = tracing.shouldIgnoreIncoming;
  assert.equal(f('/', 'GET'), true, 'root liveness');
  assert.equal(f('', 'GET'), true, 'empty path');
  assert.equal(f('/health', 'GET'), true);
  assert.equal(f('/health/db', 'GET'), true);
  assert.equal(f('/v1/events', 'GET'), true, 'SSE stream');
  assert.equal(f('/v1/events?since=abc', 'GET'), true, 'SSE with query');
  assert.equal(f('/v1/customers', 'OPTIONS'), true, 'CORS preflight');
  assert.equal(f('/v1/customers', 'options'), true, 'method case-insensitive');
  // Real traffic is traced.
  assert.equal(f('/v1/customers', 'GET'), false);
  assert.equal(f('/auth/login', 'POST'), false);
  assert.equal(f('/v1/eventsourcing', 'GET'), true, 'prefix rule is deliberate — see tracing.js');
});

test('isUtilityStatement: txn/context plumbing yes, real work no', () => {
  const f = tracing.isUtilityStatement;
  for (const s of [
    'BEGIN',
    'COMMIT',
    'ROLLBACK',
    'ROLLBACK TO SAVEPOINT evt_emit',
    'SAVEPOINT evt_emit',
    'RELEASE SAVEPOINT evt_emit',
    'RELEASE evt_emit',
    'SET LOCAL search_path = anvatrix, public',
    'SET statement_timeout = 0',
    "SELECT set_config('app.tenant_id', $1, true)",
    'LISTEN anvatrix_events',
    'UNLISTEN anvatrix_events',
    '  begin', // leading whitespace + case
  ]) {
    assert.equal(f(s), true, `utility: ${s}`);
  }
  for (const s of [
    'SELECT * FROM anvatrix.customers WHERE tenant_id = $1',
    'INSERT INTO anvatrix.tasks (id) VALUES ($1)',
    'UPDATE anvatrix.customers SET name = $1',
    'DELETE FROM anvatrix.tasks WHERE id = $1',
    'SELECT set_config_audit FROM t', // word boundary — NOT set_config
    'WITH x AS (SELECT 1) SELECT * FROM x',
  ]) {
    assert.equal(f(s), false, `real work: ${s}`);
  }
  assert.equal(f(null), false);
  assert.equal(f(undefined), false);
});

test('redactSpanUrl: query strings stripped, embed token redacted', () => {
  const f = tracing.redactSpanUrl;
  assert.equal(
    f('https://graph.facebook.com/v26.0/oauth/access_token?client_secret=SECRET&code=abc'),
    'https://graph.facebook.com/v26.0/oauth/access_token',
    'Meta client_secret must never leave in a span'
  );
  assert.equal(f('/auth/reset?token=abc123'), '/auth/reset', 'reset token stripped with the query');
  assert.equal(f('/v1/embed/tok_123abc?x=1'), '/v1/embed/[redacted]', 'Day-179 embed token in the PATH');
  assert.equal(f('/v1/customers/42'), '/v1/customers/42', 'clean path unchanged');
  assert.equal(f(123), 123, 'non-string passthrough');
  assert.equal(f(undefined), undefined);
});

test('redactSpanAttributes: rewrites every URL-ish key, drops url.query', () => {
  const attrs = {
    'http.url': 'https://crmapi.anvatrix.org/v1/embed/tok?x=1',
    'http.target': '/auth/reset?token=zzz',
    'url.full': 'https://x.example/cb?code=abc',
    'url.path': '/v1/embed/tok2',
    'url.query': 'token=zzz',
    'http.route': '/v1/customers/:id',
    'db.statement': 'SELECT 1',
  };
  tracing.redactSpanAttributes(attrs);
  assert.equal(attrs['http.url'], 'https://crmapi.anvatrix.org/v1/embed/[redacted]');
  assert.equal(attrs['http.target'], '/auth/reset');
  assert.equal(attrs['url.full'], 'https://x.example/cb');
  assert.equal(attrs['url.path'], '/v1/embed/[redacted]');
  assert.equal('url.query' in attrs, false, 'query attribute deleted');
  assert.equal(attrs['http.route'], '/v1/customers/:id', 'parameterized route untouched');
  assert.equal(attrs['db.statement'], 'SELECT 1', 'non-URL attrs untouched');
  // never throws on junk
  tracing.redactSpanAttributes(null);
  tracing.redactSpanAttributes(undefined);
});

function fakeSpan({ kind = SpanKind.CLIENT, attributes = {}, parentSpanId = 'parent1' } = {}) {
  return { kind, attributes, parentSpanId };
}

test('shouldDropSpan: pg utility + orphan pg + ignored server paths drop; real spans pass', () => {
  const f = tracing.shouldDropSpan;
  // pg utility statement (even under a request parent)
  assert.equal(
    f(fakeSpan({ attributes: { 'db.system': 'postgresql', 'db.statement': 'BEGIN' } })),
    true
  );
  assert.equal(
    f(fakeSpan({ attributes: { 'db.system': 'postgresql', 'db.statement': "SELECT set_config('app.tenant_id', $1, true)" } })),
    true
  );
  // orphan pg span (sweeper/LISTEN — no parent). null, not undefined: an undefined
  // property would trigger fakeSpan's destructuring default and grow a parent.
  assert.equal(
    f(fakeSpan({ attributes: { 'db.system': 'postgresql', 'db.statement': 'SELECT 1' }, parentSpanId: null })),
    true
  );
  // real pg work under a request
  assert.equal(
    f(fakeSpan({ attributes: { 'db.system': 'postgresql', 'db.statement': 'SELECT * FROM anvatrix.customers' } })),
    false
  );
  // server spans on ignored paths (the belt behind the ignore hooks)
  assert.equal(
    f(fakeSpan({ kind: SpanKind.SERVER, attributes: { 'http.method': 'GET', 'http.target': '/health' } })),
    true
  );
  assert.equal(
    f(fakeSpan({ kind: SpanKind.SERVER, attributes: { 'http.method': 'OPTIONS', 'http.target': '/v1/customers' } })),
    true
  );
  assert.equal(
    f(fakeSpan({ kind: SpanKind.SERVER, attributes: { 'http.method': 'GET', 'http.target': '/v1/customers?page=2' } })),
    false
  );
  // non-pg client span with no attrs — passes
  assert.equal(f(fakeSpan({})), false);
});

test('RedactingFilterSpanProcessor: drops noise, redacts then delegates, lifecycle passthrough', async () => {
  const seen = [];
  let flushed = 0;
  let shut = 0;
  const inner = {
    onStart() {},
    onEnd(s) { seen.push(s); },
    forceFlush() { flushed += 1; return Promise.resolve(); },
    shutdown() { shut += 1; return Promise.resolve(); },
  };
  const proc = new tracing.RedactingFilterSpanProcessor(inner);

  proc.onEnd(fakeSpan({ attributes: { 'db.system': 'postgresql', 'db.statement': 'COMMIT' } }));
  assert.equal(seen.length, 0, 'utility span dropped before the batch processor');

  const real = fakeSpan({
    kind: SpanKind.SERVER,
    attributes: { 'http.method': 'GET', 'http.target': '/v1/customers?page=2', 'http.url': 'https://x/v1/customers?page=2' },
  });
  proc.onEnd(real);
  assert.equal(seen.length, 1, 'real span exported');
  assert.equal(seen[0].attributes['http.target'], '/v1/customers', 'redacted before export');
  assert.equal(seen[0].attributes['http.url'], 'https://x/v1/customers');

  await proc.forceFlush();
  await proc.shutdown();
  assert.equal(flushed, 1);
  assert.equal(shut, 1);
});

test('ExtractIgnoringPropagator: inject delegates, extract never trusts the carrier', () => {
  const calls = { inject: 0, extract: 0 };
  const inner = {
    inject() { calls.inject += 1; },
    extract() { calls.extract += 1; return 'INNER_CTX'; },
    fields() { return ['traceparent']; },
  };
  const prop = new tracing.ExtractIgnoringPropagator(inner);
  prop.inject({}, {}, {});
  assert.equal(calls.inject, 1, 'outbound inject delegated');
  const ctx = { my: 'context' };
  const out = prop.extract(ctx, { traceparent: '00-attacker-forced-01' }, {});
  assert.equal(out, ctx, 'inbound context ignored — sampling stays ours');
  assert.equal(calls.extract, 0, 'inner extract never consulted');
  assert.deepEqual(prop.fields(), ['traceparent']);
});
