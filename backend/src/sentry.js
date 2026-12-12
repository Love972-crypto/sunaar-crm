// Sentry error monitoring — gated, PII-safe, and a complete NO-OP unless a DSN is
// set. This is a multi-tenant, PII-heavy CRM + HRMS (lead mobiles/emails, salary &
// leave data) under the Day-68 DPDP stance, so the rule is: never phone home from
// dev/CI/tests, and never ship a raw request body or auth secret to Sentry.
//
//   - initSentry() runs Sentry.init() ONLY when process.env.SENTRY_DSN is set AND
//     we are NOT under the test suite (config.isTest). Without a DSN this module is
//     entirely inert: setupExpressErrorHandler/sentryTags/captureFatal become cheap
//     no-ops (the v8 SDK tolerates being uninitialized — capture* just drops).
//   - beforeSend() scrubs PII before any event leaves the process.
//   - sentryTags is an Express middleware that tags errors with tenant/user/role.
//   - captureFatal() is for the process-level crash handlers.
const Sentry = require('@sentry/node');
const { config } = require('./config');
const { redactUrl } = require('./logRedact');

// Keys we never want leaving the process, matched case-insensitively anywhere they
// appear in request bodies / breadcrumb data. Auth headers are scrubbed separately
// (they live under event.request.headers, not .data).
const REDACT_KEYS = new Set([
  'password',
  'token',
  'otp',
  'refresh_token',
  'idempotency-key',
  'idempotency_key',
]);

const REDACTED = '[redacted]';

// Recursively walk an arbitrary value and redact any object key in REDACT_KEYS
// (case-insensitive). Cycle-safe (a `seen` set), depth-bounded (defensive against a
// pathological payload), and non-throwing — a scrubber must NEVER throw inside
// beforeSend or it would drop the whole event. Returns the same reference it was
// given (mutates in place) so callers can ignore the return value.
function redactDeep(value, seen = new WeakSet(), depth = 0) {
  if (value === null || typeof value !== 'object' || depth > 12) return value;
  if (seen.has(value)) return value;
  seen.add(value);

  if (Array.isArray(value)) {
    for (const item of value) redactDeep(item, seen, depth + 1);
    return value;
  }

  for (const key of Object.keys(value)) {
    if (REDACT_KEYS.has(key.toLowerCase())) {
      value[key] = REDACTED;
    } else {
      redactDeep(value[key], seen, depth + 1);
    }
  }
  return value;
}

// Strip sensitive HTTP headers from an event's request. Header names are normalized
// to lower-case by the SDK, but we match case-insensitively to be safe.
function scrubHeaders(headers) {
  if (!headers || typeof headers !== 'object') return;
  const deny = new Set(['authorization', 'cookie', 'set-cookie', 'x-refresh-token']);
  for (const key of Object.keys(headers)) {
    if (deny.has(key.toLowerCase())) headers[key] = REDACTED;
  }
}

// Redact a request/breadcrumb `data` field that may be an object OR a raw JSON
// string. Express hands Sentry the request body as a STRING (the captured bytes), so
// a plain object walk would miss it and leak the body verbatim. We try to parse →
// redact → re-stringify; an unparseable string that even mentions a denied key is
// dropped wholesale rather than risk leaking (e.g. a urlencoded `password=...`).
function redactData(container, key) {
  const val = container[key];
  if (typeof val === 'string') {
    let parsed;
    try {
      parsed = JSON.parse(val);
    } catch {
      parsed = undefined;
    }
    if (parsed !== undefined && typeof parsed === 'object' && parsed !== null) {
      container[key] = JSON.stringify(redactDeep(parsed));
    } else {
      const lower = val.toLowerCase();
      for (const k of REDACT_KEYS) {
        if (lower.includes(k)) {
          container[key] = REDACTED;
          break;
        }
      }
    }
  } else if (val !== null && typeof val === 'object') {
    redactDeep(val);
  }
}

// beforeSend — the last line of defense before an event is transmitted. Scrubs auth
// headers + a recursive key-denylist over the request body and every breadcrumb.
// Wrapped so a scrubbing bug can never crash the SDK's send path.
function beforeSend(event) {
  try {
    if (event.request) {
      scrubHeaders(event.request.headers);
      // The Day-179 embed token lives in the URL path — redact it so a captured error never leaks it.
      if (typeof event.request.url === 'string') event.request.url = redactUrl(event.request.url);
      if (typeof event.request.query_string === 'string') {
        event.request.query_string = redactUrl(event.request.query_string);
      }
      if (event.request.data !== undefined) redactData(event.request, 'data');
      // cookies can also surface as a parsed object/string — drop it wholesale.
      if (event.request.cookies !== undefined) event.request.cookies = REDACTED;
    }
    if (Array.isArray(event.breadcrumbs)) {
      for (const crumb of event.breadcrumbs) {
        if (crumb && crumb.data !== undefined) redactData(crumb, 'data');
      }
    }
    // Some breadcrumb shapes nest under event.breadcrumbs.values.
    if (event.breadcrumbs && Array.isArray(event.breadcrumbs.values)) {
      for (const crumb of event.breadcrumbs.values) {
        if (crumb && crumb.data !== undefined) redactData(crumb, 'data');
      }
    }
  } catch {
    // Never let scrubbing throw — better a sent-but-best-effort-scrubbed event than
    // a crash in the SDK. (In practice the try above is exhaustive.)
  }
  return event;
}

let initialized = false;

// Initialize Sentry — call once, at the very top of server.js module load, BEFORE
// `const app = express()`, so the SDK's auto-instrumentation is installed early.
// Guarded so the test suite, CI, and any dev box without a DSN NEVER initialize or
// phone home. Returns true if Sentry was actually activated.
//
// Day 201 options (passed ONLY by src/tracing.js when OTLP tracing is enabled — the
// plain initSentry() call in server.js behaves exactly as before):
//   - skipOpenTelemetrySetup: Sentry v8 is OTel-based and normally registers its own
//     global TracerProvider; when tracing.js owns the ONE provider, Sentry must skip
//     its own setup (the documented v8 custom-setup contract).
//   - ignoreIncomingRequests: forwarded to httpIntegration so /health, the SSE stream
//     and OPTIONS preflights never produce spans (option verified in the installed
//     8.55.2 source). Passing an integrations array MERGES by name with the defaults —
//     express/postgres integrations stay.
function initSentry(options = {}) {
  if (initialized) return true;
  if (!process.env.SENTRY_DSN || config.isTest) return false;
  const init = {
    dsn: config.sentry.dsn,
    environment: config.nodeEnv,
    // One knob: when OTLP tracing is on, its ratio drives Sentry too (Tempo + Sentry
    // stay consistent); otherwise the pre-Day-201 0.1 stands.
    tracesSampleRate: config.tracing.enabled ? config.tracing.sampleRatio : 0.1,
    sendDefaultPii: false, // do NOT attach IPs/user data automatically
    beforeSend,
  };
  if (options.skipOpenTelemetrySetup === true) init.skipOpenTelemetrySetup = true;
  if (typeof options.ignoreIncomingRequests === 'function') {
    init.integrations = [
      Sentry.httpIntegration({ ignoreIncomingRequests: options.ignoreIncomingRequests }),
    ];
  }
  Sentry.init(init);
  initialized = true;
  return true;
}

// Whether Sentry is live (DSN present + initialized). Used to short-circuit the
// middleware/fatal helpers into true no-ops when monitoring is disabled.
function isActive() {
  return initialized;
}

// @opentelemetry/api only (never patches anything) — used to stamp identity onto the
// active span. Absent = span tagging silently off.
let _otelTrace = null;
try {
  _otelTrace = require('@opentelemetry/api').trace;
} catch {
  // api not installed — Sentry-scope tagging still works.
}

// Tag the CURRENT request's identity onto every observability sink: the active OTel
// span (Day 201 — works in pure-OTLP mode too) AND the Sentry scope (when initialized).
// Called from middleware/auth.js at the moment req.auth is BORN. Why not a /v1
// middleware: the old `sentryTags` was mounted at the /v1 mount point, which Express
// runs BEFORE any router's per-route authRequired — req.auth was ALWAYS undefined
// there, so it never tagged a single request (found by the Day-201 review). Tags are
// UUIDs + role only — never the JWT, email, or name.
function tagRequestIdentity(req) {
  const a = req && req.auth;
  if (!a) return;
  try {
    if (_otelTrace) {
      const span = _otelTrace.getActiveSpan();
      if (span) {
        span.setAttribute('tenant.id', String(a.tenantId || ''));
        if (a.userId) span.setAttribute('user.id', String(a.userId));
        if (a.role) span.setAttribute('user.role', String(a.role));
      }
    }
    if (initialized) {
      const scope = Sentry.getCurrentScope();
      scope.setTag('tenant_id', a.tenantId);
      scope.setTag('user_id', a.userId);
      scope.setTag('role', a.role);
    }
  } catch {
    // Attribution must never break the auth pipeline.
  }
}

// Capture a fatal/unhandled error from the process-level handlers. No-op (and never
// throws) when Sentry is inactive.
function captureFatal(err) {
  if (!initialized) return;
  try {
    Sentry.captureException(err);
  } catch {
    // best-effort
  }
}

module.exports = { initSentry, isActive, Sentry, tagRequestIdentity, captureFatal };
