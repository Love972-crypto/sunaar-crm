'use strict';
// ============================================================================
// Day 201 — distributed tracing (OpenTelemetry → any OTLP backend; Grafana Cloud
// Tempo is the documented target — docs/DAY201-PLAN.md).
//
// THE constraint this module exists to solve: @sentry/node v8 is ITSELF built on
// OpenTelemetry — when SENTRY_DSN is set, Sentry.init() registers its own global
// TracerProvider, context manager, propagator, and http/express/pg instrumentation.
// Registering a second OTel SDK next to it is SILENTLY ignored (zero traces, no
// error), and double-registering instrumentation double-patches http/pg → duplicate
// spans. So there is exactly ONE provider, owned here, in one of two modes:
//
//   • PURE mode  (OTLP endpoint set, no SENTRY_DSN): our NodeTracerProvider + our own
//     http/express/pg instrumentation registrations (version-matched to Sentry's
//     pinned OTel line: sdk 1.30.1 / instrumentation 0.57.x — see package.json).
//   • SENTRY mode (both set): Sentry.init({ skipOpenTelemetrySetup: true }) FIRST,
//     then our provider carrying SentrySpanProcessor + SentrySampler +
//     SentryPropagator + SentryContextManager (the documented v8 custom-setup
//     stack), plus our OTLP BatchSpanProcessor. Sentry's default integrations
//     provide the http/express/pg instrumentation — we register NONE (no double
//     patch). The Day-69 error pipeline (sentryTags, setupExpressErrorHandler)
//     is untouched.
//   • OFF (endpoint unset, or under the test suite): a COMPLETE no-op — initSentry()
//     in server.js then behaves exactly as before Day 201.
//
// Safety posture (mirrors sentry.js / the Day-69 DPDP stance):
//   - PII parity: enhancedDatabaseReporting stays OFF (db.statement = parameterized
//     SQL text only, never bind values). Every URL-ish span attribute is stripped of
//     its query string (reset tokens / Meta app secret ride in query strings) and
//     passed through logRedact.redactUrl (the Day-179 embed token rides in the PATH).
//   - Sampling is OURS, never the caller's: inbound traceparent/sentry-trace is
//     IGNORED (ExtractIgnoringPropagator), so a public-endpoint caller can't force
//     sampled=1 (quota/CPU burn) or sampled=0 (hide their traffic).
//   - Noise: /health*, the '/' liveness, /v1/events (SSE — an hours-open server
//     span) and OPTIONS preflights are never traced; pg utility statements
//     (BEGIN/COMMIT/SET LOCAL/set_config — tenantContext emits ~5 per request) and
//     orphan pg spans (sweeper/LISTEN queries outside any request) are dropped at
//     export so D203's hot-query ranking reads real work, not txn plumbing.
//   - Shutdown: shutdown() joins the existing Promise.allSettled in server.js (never
//     serial after the pool drain — PM2's kill window is 10s); the exporter carries
//     timeoutMillis 3000 so an OTLP-backend blip drops spans, never blocks a deploy.
// ============================================================================
const otelApi = require('@opentelemetry/api'); // api only — safe, never patches
const { SpanKind } = otelApi;
const { config } = require('./config');
const logger = require('./logger');
const { redactUrl } = require('./logRedact');

// The active trace id (32-hex) if a valid span context exists, else null. Used by the
// server.js error middleware to put a findable `error_id` into 5xx bodies — screenshots
// of an in-app error toast then carry the correlation handle (headers get lost, bodies
// the app renders do not). Works whether or not export is enabled.
function activeTraceId() {
  const span = otelApi.trace.getActiveSpan();
  if (!span) return null;
  const ctx = span.spanContext();
  return ctx && otelApi.isSpanContextValid(ctx) ? ctx.traceId : null;
}

// ── Pure helpers (unit-tested in test/tracing.test.js) ──────────────────────────

// Requests that never produce a server span. urlPath may carry a query string.
function shouldIgnoreIncoming(urlPath, method) {
  if (method && String(method).toUpperCase() === 'OPTIONS') return true; // CORS preflight
  const path = String(urlPath || '').split('?')[0];
  if (path === '/' || path === '') return true; // root liveness (uptime pollers)
  if (path.startsWith('/health')) return true; // liveness/readiness pollers
  if (path.startsWith('/v1/events')) return true; // SSE — the span would stay open for hours
  return false;
}

// Transaction/context plumbing emitted by tenantContext/withTenant on EVERY request —
// tracing them would double span volume per request and pollute D203's ranking.
const UTILITY_SQL_RE =
  /^\s*(BEGIN|COMMIT|ROLLBACK(\s+TO\s+SAVEPOINT)?|SAVEPOINT|RELEASE(\s+SAVEPOINT)?|SET\s+(LOCAL\s+)?|SELECT\s+set_config\b|LISTEN\b|UNLISTEN\b)/i;
function isUtilityStatement(stmt) {
  return typeof stmt === 'string' && UTILITY_SQL_RE.test(stmt);
}

// Strip the query string entirely (reset tokens / Meta app secret / presign params live
// there; a trace never needs it) and redact the Day-179 embed token in the path.
function redactSpanUrl(value) {
  if (typeof value !== 'string') return value;
  return redactUrl(value.split('?')[0]);
}

// Attribute keys that can carry a URL, across BOTH semconv generations the pinned
// instrumentation may emit (old: http.url/http.target — new: url.full/url.path/url.query).
const URL_ATTR_KEYS = ['http.url', 'http.target', 'url.full', 'url.path'];
function redactSpanAttributes(attributes) {
  if (!attributes || typeof attributes !== 'object') return attributes;
  for (const key of URL_ATTR_KEYS) {
    if (typeof attributes[key] === 'string') attributes[key] = redactSpanUrl(attributes[key]);
  }
  // The query string never leaves the process — as a standalone attribute either.
  if ('url.query' in attributes) delete attributes['url.query'];
  return attributes;
}

// Should an ENDED span be dropped instead of exported? The belt behind the ignore
// hooks: in SENTRY mode the instrumentation is Sentry's, so export-time filtering is
// the one place that works identically in both modes.
function shouldDropSpan(span) {
  const attrs = span.attributes || {};
  const isPg = attrs['db.system'] === 'postgresql';
  if (isPg) {
    if (isUtilityStatement(attrs['db.statement'])) return true;
    // Orphan pg span (no parent request/root span) = sweeper/LISTEN plumbing. Explicit
    // per-sweeper root spans are a documented later step (§7.21.4), not Day-201 scope.
    if (!span.parentSpanId) return true;
  }
  if (span.kind === SpanKind.SERVER) {
    const method = attrs['http.method'] || attrs['http.request.method'];
    const target = attrs['http.target'] || attrs['url.path'];
    if ((method || target) && shouldIgnoreIncoming(target, method)) return true;
  }
  return false;
}

// SpanProcessor decorator: drops noise spans and redacts URL attributes, then hands the
// span to the wrapped (Batch→OTLP) processor. Mutating a ReadableSpan's attributes in
// onEnd is safe on the PINNED sdk-trace-base 1.30.1 (attributes are a plain object and
// serialization happens at export, after every onEnd) — locked by test/tracing.test.js.
class RedactingFilterSpanProcessor {
  constructor(inner) {
    this._inner = inner;
  }
  onStart(span, parentContext) {
    this._inner.onStart(span, parentContext);
  }
  onEnd(span) {
    try {
      if (shouldDropSpan(span)) return;
      redactSpanAttributes(span.attributes);
    } catch (e) {
      // A filtering bug must never break export — ship the span un-filtered instead.
      logger.warn({ err: e.message }, '[tracing] span filter threw — exporting unfiltered');
    }
    this._inner.onEnd(span);
  }
  forceFlush() {
    return this._inner.forceFlush();
  }
  shutdown() {
    return this._inner.shutdown();
  }
}

// Propagator decorator: outbound INJECT is delegated (trace linkage for anything we own
// downstream), inbound EXTRACT is a no-op so the sampling decision is always OURS — a
// caller-supplied traceparent/sentry-trace 'sampled' flag on the public endpoints
// (lead-forms / lead-webhooks / scim / Meta / Razorpay webhooks) must never pick our
// sample rate for us. Every request therefore starts a fresh ROOT trace.
class ExtractIgnoringPropagator {
  constructor(inner) {
    this._inner = inner;
  }
  inject(context, carrier, setter) {
    this._inner.inject(context, carrier, setter);
  }
  extract(context, _carrier, _getter) {
    return context;
  }
  fields() {
    return this._inner.fields();
  }
}

// ── Init / lifecycle ─────────────────────────────────────────────────────────────
const _state = { active: false, mode: null, provider: null };

// Call ONCE at the very top of server.js, BEFORE require('./sentry') runs initSentry()
// and BEFORE express/pg are first used (instrumentation patches on future requires).
// Returns true when tracing was activated. Complete no-op (false) when the OTLP
// endpoint is unset or under the test suite.
function initTracing() {
  if (_state.active) return true;
  if (!config.tracing.enabled) {
    if (!config.isTest) {
      logger.info('[tracing] OTLP export disabled (OTEL_EXPORTER_OTLP_ENDPOINT unset)');
    }
    return false;
  }

  // Lazy requires — nothing below is loaded (or patched) unless tracing is ON.
  const { NodeTracerProvider } = require('@opentelemetry/sdk-trace-node');
  const {
    BatchSpanProcessor,
    ParentBasedSampler,
    TraceIdRatioBasedSampler,
  } = require('@opentelemetry/sdk-trace-base');
  const { OTLPTraceExporter } = require('@opentelemetry/exporter-trace-otlp-http');
  const { Resource } = require('@opentelemetry/resources');
  const { W3CTraceContextPropagator } = require('@opentelemetry/core');

  // Exporter/SDK internal failures (a wrong OTLP token → 401s, endpoint timeouts) must be
  // VISIBLE in the pm2/pino stream, not swallowed — a mis-pasted token on deploy day is the
  // single most likely failure. warn-level for both (an OTLP outage is operational noise,
  // never a page): the '[tracing]' prefix makes `pm2 logs | grep tracing` the runbook probe.
  otelApi.diag.setLogger(
    {
      verbose() {},
      debug() {},
      info() {},
      warn(msg, ...args) {
        logger.warn({ detail: args.length ? String(args[0]) : undefined }, '[tracing] ' + msg);
      },
      error(msg, ...args) {
        logger.warn({ detail: args.length ? String(args[0]) : undefined }, '[tracing] ' + msg);
      },
    },
    otelApi.DiagLogLevel.WARN
  );

  // Attribute bounds vs the 500M PM2 memory ceiling: OTel's default value-length limit is
  // INFINITY, and db.statement for the import wizard's bulk INSERTs can run to hundreds of
  // KB per span. 2KB of statement prefix is ample for D203's group-by-statement key.
  const SPAN_LIMITS = { attributeValueLengthLimit: 2048, attributeCountLimit: 128 };

  // The exporter reads the STANDARD env contract itself (OTEL_EXPORTER_OTLP_ENDPOINT gets
  // the spec-correct /v1/traces suffix appended; OTEL_EXPORTER_OTLP_HEADERS carries the
  // backend's auth — a secret, never logged). We only pin the hard 3s deadline.
  const exporter = new OTLPTraceExporter({ timeoutMillis: 3000 });
  const otlpProcessor = new RedactingFilterSpanProcessor(new BatchSpanProcessor(exporter));

  // Sentry first (its client must exist before SentrySampler/SentrySpanProcessor bind to
  // it), told to skip ITS OTel setup — the ONE provider below is ours. initSentry() is
  // DSN-gated: false here = pure mode, and the later initSentry() call in server.js
  // stays a no-op either way (initialized guard).
  const { initSentry } = require('./sentry');
  const sentryActive = initSentry({
    skipOpenTelemetrySetup: true,
    ignoreIncomingRequests: (urlPath, request) =>
      shouldIgnoreIncoming(urlPath, request && request.method),
  });

  const resource = Resource.default().merge(
    new Resource({ 'service.name': config.tracing.serviceName })
  );

  let sampler;
  let registerOpts;
  if (sentryActive) {
    const Sentry = require('@sentry/node');
    const { SentrySampler, SentrySpanProcessor, SentryPropagator } = require('@sentry/opentelemetry');
    const client = Sentry.getClient();
    // SentrySampler follows the client's tracesSampleRate (fed from the SAME
    // config.tracing.sampleRatio knob by initSentry — Sentry + OTLP stay consistent).
    sampler = client
      ? new SentrySampler(client)
      : new ParentBasedSampler({ root: new TraceIdRatioBasedSampler(config.tracing.sampleRatio) });
    _state.provider = new NodeTracerProvider({ resource, sampler, spanLimits: SPAN_LIMITS });
    _state.provider.addSpanProcessor(new SentrySpanProcessor());
    _state.provider.addSpanProcessor(otlpProcessor);
    _state.provider.register({
      propagator: new ExtractIgnoringPropagator(new SentryPropagator()),
      contextManager: new Sentry.SentryContextManager(),
    });
    Sentry.validateOpenTelemetrySetup();
    _state.mode = 'sentry+otlp';
  } else {
    sampler = new ParentBasedSampler({ root: new TraceIdRatioBasedSampler(config.tracing.sampleRatio) });
    _state.provider = new NodeTracerProvider({ resource, sampler, spanLimits: SPAN_LIMITS });
    _state.provider.addSpanProcessor(otlpProcessor);
    _state.provider.register({
      propagator: new ExtractIgnoringPropagator(new W3CTraceContextPropagator()),
    });
    // Pure mode: no Sentry integrations exist, so WE register the instrumentation trio —
    // the exact packages Sentry pins (one copy in the tree), so a later DSN enablement
    // can never double-patch.
    const { registerInstrumentations } = require('@opentelemetry/instrumentation');
    const { HttpInstrumentation } = require('@opentelemetry/instrumentation-http');
    const { ExpressInstrumentation } = require('@opentelemetry/instrumentation-express');
    const { PgInstrumentation } = require('@opentelemetry/instrumentation-pg');
    registerInstrumentations({
      instrumentations: [
        new HttpInstrumentation({
          ignoreIncomingRequestHook: (request) => shouldIgnoreIncoming(request.url, request.method),
        }),
        new ExpressInstrumentation(),
        // requireParentSpan: pg spans only under a request span — the sweepers' orphan
        // queries never even start spans (the export-time drop is the belt).
        new PgInstrumentation({ requireParentSpan: true }),
      ],
    });
    _state.mode = 'otlp';
  }

  _state.active = true;
  logger.info(
    { mode: _state.mode, sampleRatio: config.tracing.sampleRatio, service: config.tracing.serviceName },
    '[tracing] OTLP export ENABLED'
  );
  return true;
}

function isActive() {
  return _state.active;
}

// Flush + stop the provider (3s exporter deadline). Joins server.js's shutdown
// Promise.allSettled — NEVER await it serially after the pool drain. Never throws.
async function shutdown() {
  if (!_state.provider) return;
  try {
    await _state.provider.shutdown();
  } catch (e) {
    logger.warn({ err: e.message }, '[tracing] provider shutdown failed (spans dropped)');
  }
}

module.exports = {
  initTracing,
  isActive,
  shutdown,
  activeTraceId,
  // exported for unit tests
  shouldIgnoreIncoming,
  isUtilityStatement,
  redactSpanUrl,
  redactSpanAttributes,
  shouldDropSpan,
  RedactingFilterSpanProcessor,
  ExtractIgnoringPropagator,
};
