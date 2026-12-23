// Central configuration. Loads .env once and normalizes everything the rest of
// the app needs. Other modules import from here instead of reading process.env.
require('dotenv').config();

const {
  FACEBOOK_OAUTH_SCOPES,
  INSTAGRAM_OAUTH_SCOPES,
  INSTAGRAM_BUSINESS_OAUTH_SCOPES,
} = require('./services/metaPermissions');

const env = process.env;

function bool(v, dflt = false) {
  if (v === undefined || v === null || v === '') return dflt;
  return ['1', 'true', 'yes', 'on'].includes(String(v).toLowerCase());
}

// Parse an integer env value. Empty/unset → default. A present-but-INVALID value
// (non-numeric → NaN, non-integer, or below `min`) also falls back to the default,
// so a typo like REMINDER_SWEEP_INTERVAL_MS=1m can't silently degrade the runtime:
// NaN would make setInterval a ~1ms hot loop, 0 would disable a loop bound, and a
// NaN bound to ::int would crash the sweep. Always returns a safe integer ≥ min —
// EXCEPT where a caller deliberately passes a non-integer default as an "unset"
// sentinel (config.dpdp.responseDays passes null; see the comment there for why that
// is the point rather than an oversight).
// `max` is OPTIONAL and defaults to Infinity: every pre-existing caller keeps its exact
// behaviour, because a finite integer is always <= Infinity. Only a caller that asks for a
// ceiling gets one, and an out-of-range value falls back to `dflt` like any other bad input
// rather than taking effect (D-352).
function intEnv(raw, dflt, min = 1, max = Infinity) {
  if (raw === undefined || raw === null || raw === '') return dflt;
  const n = Number(raw);
  return Number.isInteger(n) && n >= min && n <= max ? n : dflt;
}

// Fractional env knob clamped to [min, max] (similarity thresholds, rates).
function numEnv(raw, dflt, min = 0, max = Number.MAX_SAFE_INTEGER) {
  if (raw === undefined || raw === null || raw === '') return dflt;
  const n = Number(raw);
  return Number.isFinite(n) && n >= min && n <= max ? n : dflt;
}

const NODE_ENV = env.NODE_ENV || 'development';
const isProd = NODE_ENV === 'production';
// True while the test suite runs. Detected three ways so it holds no matter HOW the runner was
// launched: `npm test` sets npm_lifecycle_event='test'; an explicit NODE_ENV=test is honoured; and
// Node's OWN test runner (`node --test`, including a single file like `node --test test/foo.test.js`)
// sets NODE_TEST_CONTEXT in the worker that loads the app. Without the NODE_TEST_CONTEXT arm a direct
// `node --test <file>` would boot with PROD page sizes (CALL_PAGE 30, THREAD_PAGE 50) and LIVE rate
// limiters, diverging from the full suite — e.g. the Day94 keyset-pagination test seeds 6 calls and
// asserts a page of 5, which only holds at the test CALL_PAGE. Used to keep the suite from opening
// real outbound channels (no live email / SMTP) and to shrink page sizes + relax limiters.
//
// SECURITY: isTest relaxes EVERY rate limiter to ~unlimited and fully bypasses the per-tenant
// abuse limiter (tenantRateLimit.js). NODE_TEST_CONTEXT / npm_lifecycle_event are plain inheritable
// env vars — a prod process accidentally launched under `node --test`, or a container that exports
// them, would otherwise boot with brute-force + tenant-abuse protection disabled. The `!isProd`
// guard makes that impossible: under NODE_ENV=production isTest is ALWAYS false, whatever leaks in.
const isTest =
  !isProd &&
  (NODE_ENV === 'test' ||
    env.npm_lifecycle_event === 'test' ||
    Boolean(env.NODE_TEST_CONTEXT));
// Surface (don't silently swallow) a misconfigured prod launch carrying test-runner env signals —
// they are ignored above, but the launch environment is wrong and an operator should know.
if (isProd && (env.npm_lifecycle_event === 'test' || env.NODE_TEST_CONTEXT)) {
  // eslint-disable-next-line no-console
  console.warn(
    '[config] WARNING: test-runner env (NODE_TEST_CONTEXT / npm_lifecycle_event=test) present under '
      + 'NODE_ENV=production — ignored for isTest, but this launch environment is misconfigured.',
  );
}
const port = Number(env.PORT || 3000);

// SSL detection: Neon (and any managed Postgres) requires TLS; local does not.
const pgHost = env.PGHOST || '';
const url = env.DATABASE_URL || '';
const isLocalDb =
  /^(localhost|127\.0\.0\.1)$/.test(pgHost) ||
  /@(localhost|127\.0\.0\.1)[:/]/.test(url);
const sslMode = (env.PGSSLMODE || '').toLowerCase();
const dbSsl = sslMode === 'require' || (!isLocalDb && sslMode !== 'disable');

function directDatabaseHost(value) {
  if (!value) return undefined;
  const host = String(value);
  if (!/(^|\.)neon\.tech$/i.test(host)) return host;
  return host.replace(/-pooler(?=\.)/i, '');
}

function directDatabaseUrl(value) {
  if (!value) return undefined;
  try {
    const parsed = new URL(value);
    parsed.hostname = directDatabaseHost(parsed.hostname);
    return parsed.toString();
  } catch {
    // Preserve the original value so node-postgres reports the actual config error.
    return value;
  }
}

function ownerDatabaseEndpoint(values) {
  if (values.DATABASE_URL_UNPOOLED) {
    return { connectionString: values.DATABASE_URL_UNPOOLED, host: undefined };
  }
  if (values.PGHOST_UNPOOLED) {
    return { connectionString: undefined, host: values.PGHOST_UNPOOLED };
  }
  if (values.PGHOST) {
    return { connectionString: undefined, host: directDatabaseHost(values.PGHOST) };
  }
  return { connectionString: directDatabaseUrl(values.DATABASE_URL), host: undefined };
}

// Session-scoped PostgreSQL features (Meta advisory locks) must bypass Neon's
// transaction pooler. Preserve the requested runtime identity even when the
// explicit unpooled URL contains owner credentials: the long-running server
// must never silently promote itself to the migration owner role.
function runtimeSessionDatabaseEndpoint(values, dbIdentity) {
  const directHost = values.DATABASE_URL_UNPOOLED
    ? null
    : directDatabaseHost(values.PGHOST_UNPOOLED
      || (dbIdentity && dbIdentity.host));
  if (directHost) {
    return { connectionString: undefined, host: directHost };
  }

  const source = values.DATABASE_URL_UNPOOLED
    || (dbIdentity && dbIdentity.connectionString);
  if (!source) return { connectionString: undefined, host: undefined };
  try {
    const parsed = new URL(source);
    parsed.hostname = directDatabaseHost(parsed.hostname);
    if (dbIdentity && dbIdentity.user) parsed.username = dbIdentity.user;
    if (dbIdentity && dbIdentity.password) parsed.password = dbIdentity.password;
    return { connectionString: parsed.toString(), host: undefined };
  } catch {
    // Some PostgreSQL URI extensions are accepted by node-postgres but not by
    // WHATWG URL. Passing such a value through unchanged could retain owner
    // credentials from DATABASE_URL_UNPOOLED, so the runtime must fail closed.
    // Do not attach the URL parser error as `cause`: its inspectable `input`
    // field contains the complete connection string, including the password.
    const error = new Error('Meta session database URL must be a standard PostgreSQL URL');
    error.code = 'invalid_meta_session_database_url';
    throw error;
  }
}

// DDL and session-sensitive migration setup must use Neon's direct endpoint.
// Explicit *_UNPOOLED values win; otherwise safely remove Neon's host marker.
const ownerEndpoint = ownerDatabaseEndpoint(env);

// One physical Postgres (Neon) database, three logical role identities for RLS
// (Finalblueprint §6.5). Runtime identities may use the pooled endpoint; owner DDL
// deliberately uses the direct endpoint below. Until the dedicated roles exist,
// all three fall back to PGUSER/
// PGPASSWORD (the bootstrap owner, which has BYPASSRLS) so the app runs exactly
// as before and RLS stays dormant — see db/rls.sql and the Day-4 runbook.
const dbBase = {
  connectionString: url || undefined,
  host: env.PGHOST,
  port: Number(env.PGPORT || 5432),
  database: env.PGDATABASE,
  ssl: dbSsl,
  // Under the test runner the suite forks 4 processes, each opening THREE pools
  // before any owner pool — 18 connections a process, 72+ against a Postgres
  // whose default ceiling is 100. That exhaustion, not any broken test, is what
  // made the suite fail 2-20 tests per run with ZERO overlap between runs while
  // passing serially (D-337). isTest is `!isProd`-guarded above, so production
  // sizing can never be reached by this; an explicit env var still wins.
  max: Number(env.PG_POOL_MAX || (isTest ? 4 : 10)),
};

const dbAdmin = {
  ...dbBase,
  user: env.ANVATRIX_PLATFORM_DB_USER || env.PGUSER,
  password: env.ANVATRIX_PLATFORM_DB_PASSWORD || env.PGPASSWORD,
  max: Number(env.PG_ADMIN_POOL_MAX || (isTest ? 2 : 5)),
  connTimeoutMs: intEnv(env.PG_CONN_TIMEOUT_MS, 5000, 100),
};

const dbMetaSession = {
  ...dbAdmin,
  ...runtimeSessionDatabaseEndpoint(env, dbAdmin),
  max: intEnv(env.PG_META_SESSION_POOL_MAX, isTest ? 1 : 3, 1),
  applicationName: 'anvatrix-meta-session',
};

const config = {
  nodeEnv: NODE_ENV,
  isProd,
  isTest,
  port,
  appBaseUrl: env.APP_BASE_URL || `http://localhost:${port}`,
  // The backend's OWN public base — used for every email link that points at a
  // BACKEND-served page (password reset, email verify, unsubscribe), NOT the Flutter
  // app. In prod it defaults to the live API domain so those links are never broken
  // even if API_BASE_URL is unset (set API_BASE_URL to override). It deliberately does
  // NOT fall back to APP_BASE_URL (the frontend) — that aimed backend pages at the
  // wrong host, which is exactly what broke the password-reset link.
  apiBaseUrl: env.API_BASE_URL || (isProd ? 'https://crmapi.anvatrix.org' : `http://localhost:${port}`),
  corsOrigins: (env.CORS_ORIGINS || '')
    .split(',')
    .map((s) => s.trim())
    .filter(Boolean),

  // Runtime app identity: anvatrix_app, the RLS-enforced role. withTenant() and
  // tenantContext connect here; policies filter every row by app.tenant_id.
  // Day 79 (load hardening): connTimeoutMs bounds the pool-acquire wait so a webhook burst
  // fast-fails (→ 500 → BSP retry → dedup absorbs) instead of hanging FOREVER and stalling the
  // sweepers that share this pool. This is the load-bearing fix and is ON by default.
  // statementTimeoutMs sets a PER-statement cap (pg sends it as a startup param on every pooled
  // connection) — useful to stop a wedged query pinning a connection, but it is OPT-IN (default 0
  // = off): a bulk import holds ONE req.db connection for a 5000-row run, and a blanket cap could
  // cut a slow cold-Neon statement mid-import. Enable PG_STATEMENT_TIMEOUT_MS only once imports are
  // load-verified under it. The owner pool (DDL/migrations) sets NEITHER.
  db: {
    ...dbBase,
    user: env.ANVATRIX_APP_DB_USER || env.PGUSER,
    password: env.ANVATRIX_APP_DB_PASSWORD || env.PGPASSWORD,
    connTimeoutMs: intEnv(env.PG_CONN_TIMEOUT_MS, 5000, 100),
    statementTimeoutMs: intEnv(env.PG_STATEMENT_TIMEOUT_MS, 0, 0),
  },
  // Runtime cross-tenant/admin identity: anvatrix_platform_app. For pre-auth / token /
  // cross-tenant / platform_users queries that run with NO tenant context. It bypasses
  // RLS via permissive platform_all_* policies (Neon's owner can't grant BYPASSRLS).
  // Bound the acquire wait (the webhook calls getTenantCommsConfig on this pool pre-auth). No
  // statement_timeout — cross-tenant platform sweeps (e.g. month-end overage) can be heavier.
  dbAdmin,
  // Dedicated DIRECT identity for Meta session advisory locks. Ordinary admin/auth
  // traffic remains transaction-pooled and cannot be starved by provider workflows.
  dbMetaSession,
  // Owner identity (neondb_owner): DDL + bootstrap ONLY (migrate, seed), always
  // through Neon's direct endpoint (explicit *_UNPOOLED override or -pooler strip). The
  // long-running server never opens this — only CLI scripts, on demand. NO timeouts:
  // a migration on a cold/suspended Neon branch can legitimately take many seconds.
  dbOwner: {
    ...dbBase,
    ...ownerEndpoint,
    user: env.PGUSER,
    password: env.PGPASSWORD,
  },

  jwt: {
    tenantSecret: env.JWT_SECRET_TENANT || env.JWT_SECRET,
    platformSecret: env.JWT_SECRET_PLATFORM || env.JWT_SECRET,
    issuer: env.JWT_ISSUER || 'https://crmapi.anvatrix.org',
    tenantAudience: 'anvatrix-tenant',
    platformAudience: 'anvatrix-platform',
    accessTtl: env.JWT_ACCESS_TTL || '15m',
    // Platform sessions are shorter-lived than tenant ones — admin console access
    // is high-privilege and cross-tenant, so it re-auths sooner.
    platformAccessTtl: env.JWT_PLATFORM_ACCESS_TTL || '30m',
    refreshTtlDays: Number(env.JWT_REFRESH_TTL_DAYS || 30),
  },

  smtp: {
    host: env.SMTP_HOST,
    port: Number(env.SMTP_PORT || 587),
    secure: bool(env.SMTP_SECURE, false),
    user: env.SMTP_USER,
    password: env.SMTP_PASSWORD,
    fromName: env.MAIL_FROM_NAME || 'Anvatrix AI CRM',
    fromEmail: env.MAIL_FROM_EMAIL || env.SMTP_USER,
    // Disabled during the test suite (isTest) so tests never send real email and don't depend
    // on SMTP reachability — the OTP / verification / reset flows then take the "email skipped"
    // path (the row/token is still persisted), keeping the suite deterministic + side-effect-free.
    enabled: !isTest && Boolean(env.SMTP_HOST && env.SMTP_USER && env.SMTP_PASSWORD),
  },

  // Email provider (Day 106). Resend (HTTP API) is the launch transport; nodemailer/SMTP stays as a
  // ONE-ENV-VAR rollback (EMAIL_PROVIDER=smtp → restore the old path, no code change, no redeploy of
  // logic). `enabled` mirrors smtp.enabled EXACTLY — `!isTest` is FIRST so a stray RESEND_API_KEY in
  // CI can NEVER make the 64-file suite hit the live Resend API (it takes the "email skipped" path).
  // fromEmail/fromName reuse the existing MAIL_FROM_* — a SINGLE sending identity (admin@anvatrix.org),
  // the owner's choice. webhookSecret verifies inbound Resend (svix) bounce/complaint events; unset →
  // the /v1/webhooks/resend route 503s (never silently open) and the suppression list just stays empty.
  // sendTimeoutMs is a HARD deadline on one Resend call (the SDK has NO built-in timeout) so
  // /auth/otp/send fails fast on a Resend stall instead of hanging — replaces the old SMTP timeouts.
  email: {
    provider: (env.EMAIL_PROVIDER || 'smtp').toLowerCase(),
    resendApiKey: env.RESEND_API_KEY || null,
    webhookSecret: env.RESEND_WEBHOOK_SECRET || null,
    fromName: env.MAIL_FROM_NAME || 'Anvatrix AI CRM',
    fromEmail: env.MAIL_FROM_EMAIL || env.SMTP_USER || null,
    sendTimeoutMs: intEnv(env.RESEND_SEND_TIMEOUT_MS, 10000, 1000),
    enabled: !isTest && (env.EMAIL_PROVIDER || 'smtp').toLowerCase() === 'resend' && Boolean(env.RESEND_API_KEY),
  },

  firebase: {
    serviceAccountPath:
      env.FIREBASE_SERVICE_ACCOUNT_PATH || './firebase-service-account.json',
    projectId: env.FIREBASE_PROJECT_ID,
  },

  // Task-reminder scheduler (Day 17). All have safe defaults — the env vars are
  // optional. Set REMINDER_SWEEPER_ENABLED=false to disable the background sweeper
  // (e.g. in CI). leadMinutes=60 keeps the 'early' nudge aligned with the §7.8
  // `task.due_1h` event name. intEnv() floors/validates each value so a bad env
  // can never produce a hot-loop, a disabled loop, or a NaN SQL cast.
  // WhatsApp pre-send compliance gate (§7.6, Day 74). These are env-level DEFAULTS; per-tenant
  // overrides live in tenants.settings (wa_freq_cap_per_day / wa_consent_ttl_days / wa_quiet_start
  // / wa_quiet_end). consentTtlDays 0 = consent never expires (a tenant opts in by setting it).
  waCompliance: {
    freqCapPerDay: intEnv(env.WA_FREQ_CAP_PER_DAY, 3, 1),
    consentTtlDays: intEnv(env.WA_CONSENT_TTL_DAYS, 0, 0),
    quietStart: /^([01]\d|2[0-3]):[0-5]\d$/.test(env.WA_QUIET_START) ? env.WA_QUIET_START : '21:00',
    quietEnd: /^([01]\d|2[0-3]):[0-5]\d$/.test(env.WA_QUIET_END) ? env.WA_QUIET_END : '09:00',
  },

  // AI agents (22-Aug-2026) — tenant-configured chatbots with bring-your-own LLM keys. The reply
  // queue drains in-process (jobs/aiReplySweeper.js). allowPrivateHosts lets self-hosted deployments
  // point an agent at an Ollama / LM Studio box on a private network — NEVER true on the SaaS VPS.
  ai: {
    enabled: bool(env.AI_AGENTS_ENABLED, true),
    sweepIntervalMs: intEnv(env.AI_SWEEP_INTERVAL_MS, 3000, 500),
    batchLimit: intEnv(env.AI_BATCH_LIMIT, 10, 1),
    // Jobs become claimable this many ms after enqueue (0 = immediately). Tests set it high so a LIVE
    // sweeper sharing the database never grabs their fixtures; they claim with tick({ force: true }).
    enqueueDelayMs: intEnv(env.AI_ENQUEUE_DELAY_MS, 0, 0),
    maxAttempts: intEnv(env.AI_MAX_ATTEMPTS, 4, 1),
    llmTimeoutMs: intEnv(env.AI_LLM_TIMEOUT_MS, 45000, 5000),
    // A job may legitimately hold embed + chat with retries (3 × timeout + backoff); a shorter lease
    // would let a second instance re-claim a live job.
    leaseMs: Math.max(intEnv(env.AI_LEASE_MS, 180000, 10000), intEnv(env.AI_LLM_TIMEOUT_MS, 45000, 5000) * 4 + 30000),
    allowPrivateHosts: bool(env.AI_ALLOW_PRIVATE_LLM_HOSTS, false),
    // FAQ direct answers (no model call): how close a customer question must be to a stored FAQ.
    faqSemanticMin: numEnv(env.AI_FAQ_SEMANTIC_MIN, 0.9, 0.5, 1),
    faqFuzzyMin: numEnv(env.AI_FAQ_FUZZY_MIN, 0.75, 0.5, 1),
    // Prompt caching: keep the stable prefix cacheable and (Anthropic) mark it explicitly while the
    // agent is warm — a cache WRITE costs 1.25x, so it only pays off if a read follows.
    promptCache: bool(env.AI_PROMPT_CACHE, true),
    promptCacheWarmMs: intEnv(env.AI_PROMPT_CACHE_WARM_MS, 5 * 60 * 1000, 0),
    usdInrRate: Number.isFinite(Number(env.AI_USD_INR_RATE)) && Number(env.AI_USD_INR_RATE) > 0 ? Number(env.AI_USD_INR_RATE) : 88,
    // Anti-spam guards (26-Sep-2026, after Meta restricted a tenant's number for spam: the bot had
    // answered every message fragment separately, up to 24 messages a day to one person). Server-side
    // only; see services/aiReplyGuards.js.
    // A WhatsApp reply waits this long after the customer's LAST message, so a burst gets one answer.
    burstWindowMs: intEnv(env.AI_BURST_WINDOW_MS, 60000, 0, 600000),
    // Hard ceiling over every agent's max_replies_per_day. A loop safety net, not a service limit.
    maxRepliesPerDayCeiling: intEnv(env.AI_MAX_REPLIES_PER_DAY_CEILING, 25, 1, 1000),
    // Asking for name/city/budget: after `soft` asks the model is told to stop; from `hard` asks on,
    // any ask sentence is removed from the reply. The model is always told before anything is removed.
    detailsAskSoft: Math.min(intEnv(env.AI_DETAILS_ASK_SOFT, 2, 0, 10), intEnv(env.AI_DETAILS_ASK_HARD, 3, 1, 10)),
    detailsAskHard: intEnv(env.AI_DETAILS_ASK_HARD, 3, 1, 10),
    // An unreachable LLM gets this many attempts before the customer gets one holding message and the
    // chat goes to staff; at most one holding message per conversation per cooldown. Never more than
    // AI_MAX_ATTEMPTS, or a job would die before its holding message.
    llmFallbackAfterAttempts: Math.min(intEnv(env.AI_LLM_FALLBACK_AFTER_ATTEMPTS, 2, 1, 10), intEnv(env.AI_MAX_ATTEMPTS, 4, 1)),
    llmFallbackCooldownHours: intEnv(env.AI_LLM_FALLBACK_COOLDOWN_HOURS, 12, 1, 168),
  },

  reminders: {
    leadMinutes: intEnv(env.REMINDER_LEAD_MINUTES, 60, 0), // 0 = no advance nudge (only fire at due)
    sweepIntervalMs: intEnv(env.REMINDER_SWEEP_INTERVAL_MS, 60000, 1000), // floor 1s — never a hot loop
    batchLimit: intEnv(env.REMINDER_BATCH_LIMIT, 200, 1),
    maxAttempts: intEnv(env.REMINDER_MAX_ATTEMPTS, 5, 1),
    dedupMinutes: intEnv(env.REMINDER_DEDUP_MINUTES, 30, 0), // 0 = no dedup window
    sweeperEnabled: bool(env.REMINDER_SWEEPER_ENABLED, true),
  },

  // Morning follow-up list (20-Dec-2026) — jobs/followupDigestSweeper.js. Once a day per company,
  // at 09:30 in the company's own timezone, every person with follow-ups due that day gets ONE
  // "Today's follow-ups" notification. Times are minutes after local midnight (570 = 09:30,
  // 780 = 13:00): a company whose server was down at 09:30 still gets its list up to `until`,
  // but never an afternoon "good morning". intEnv() floors the interval so a bad env can't hot-loop.
  followupDigest: {
    sweepIntervalMs: intEnv(env.FOLLOWUP_DIGEST_SWEEP_INTERVAL_MS, 300000, 1000), // 5 min
    sendAtMinutes: intEnv(env.FOLLOWUP_DIGEST_AT_MINUTES, 570, 0, 1439),
    untilMinutes: intEnv(env.FOLLOWUP_DIGEST_UNTIL_MINUTES, 780, 1, 1440),
    sweeperEnabled: bool(env.FOLLOWUP_DIGEST_SWEEPER_ENABLED, true),
  },

  // ERP link (23-Dec-2026) — services/erpSource.js + jobs/erpSyncSweeper.js. The showroom ERP's own
  // PostgreSQL is READ (never written) and mirrored into this company's erp_* tables. Nothing runs
  // until BOTH a connection string and the company (tenant) id are set, so every other install and
  // every test stays untouched. Use a read-only login; the source also opens every connection
  // with default_transaction_read_only=on as a second lock.
  erp: {
    databaseUrl: String(env.ERP_DATABASE_URL || '').trim(),
    tenantId: String(env.ERP_TENANT_ID || '').trim(),
    ssl: bool(env.ERP_DATABASE_SSL, false),
    sweeperEnabled: bool(env.ERP_SYNC_ENABLED, true),
    sweepIntervalMs: intEnv(env.ERP_SYNC_INTERVAL_MS, 600000, 10000), // 10 min, like the ERP's own pull
    // Each pull re-reads this many days of bills, so a return made a few days later is seen.
    recentDays: intEnv(env.ERP_SYNC_RECENT_DAYS, 7, 1, 62),
    // Customers, kitty accounts and the day's calling list: once a day, from this local time
    // (minutes after midnight; 390 = 06:30).
    mastersAtMinutes: intEnv(env.ERP_MASTERS_AT_MINUTES, 390, 0, 1439),
  },

  // Day 177 — scheduled report-email sweeper. In-process setInterval (mirrors reminderSweeper). Each
  // tick claims due active report_schedules, emails the report as a CSV attachment, advances next_run_at.
  reportSchedules: {
    sweepIntervalMs: intEnv(env.REPORT_SCHEDULE_SWEEP_INTERVAL_MS, 300000, 1000), // 5 min — reports aren't time-critical
    batchLimit: intEnv(env.REPORT_SCHEDULE_BATCH_LIMIT, 50, 1),
    maxAttempts: intEnv(env.REPORT_SCHEDULE_MAX_ATTEMPTS, 4, 1),
    sweeperEnabled: bool(env.REPORT_SCHEDULE_SWEEPER_ENABLED, true),
  },

  // D166 — rule-based lead scoring sweeper. In-process setInterval (mirrors slaSweeper). Each tick
  // re-scores customers whose score_computed_at is NULL or older than recomputeAfterHours. Gentle by
  // design (hourly, bounded batch — scoring is not time-critical). Writes customers.score_computed
  // ONLY (never score_current) + emits NO event. Set LEAD_SCORING_SWEEPER_ENABLED=false in CI (tests
  // call tick({tenantId}) directly). intEnv() floors the interval so a bad env can't hot-loop.
  leadScoring: {
    sweepIntervalMs: intEnv(env.LEAD_SCORING_SWEEP_INTERVAL_MS, 60 * 60 * 1000, 60000), // hourly; floor 1m
    batchLimit: intEnv(env.LEAD_SCORING_BATCH_LIMIT, 100, 1),
    recomputeAfterHours: intEnv(env.LEAD_SCORING_RECOMPUTE_HOURS, 24, 1),
    sweeperEnabled: bool(env.LEAD_SCORING_SWEEPER_ENABLED, true),
  },

  // Workflow automation engine (Day 121 · §7.11) — the domain-event bus consumer
  // (jobs/automationDispatcher.js) + its dedicated LISTEN backbone (services/eventBus.js).
  // sweepIntervalMs is the at-least-once CATCH-UP cadence: a bus NOTIFY wakes a drain
  // immediately, and this interval bounds worst-case latency if the listener is down /
  // a NOTIFY is lost. 1s floor — never a hot loop. catchupBatchLimit caps rows drained
  // per sweep so no single tick is monopolised (the per-tenant 100/min limit is Day 128).
  // *Enabled flags let a process run the API without the dispatcher/listener (e.g. tests).
  automation: {
    sweepIntervalMs: intEnv(env.AUTOMATION_SWEEP_INTERVAL_MS, 15000, 1000),
    catchupBatchLimit: intEnv(env.AUTOMATION_BATCH_LIMIT, 200, 1),
    maxAttempts: intEnv(env.AUTOMATION_MAX_ATTEMPTS, 5, 1),
    dispatcherEnabled: bool(env.AUTOMATION_DISPATCHER_ENABLED, true),
    listenerEnabled: bool(env.AUTOMATION_LISTENER_ENABLED, true),
    // Day 124 anti-loop: an action that re-enters the bus emits at generation = parent+1; the
    // dispatcher STOPS executing actions once an event's generation reaches this cap (guard on
    // GENERATION, never source — gen-0 clock events are source='automation' yet must still fire).
    maxGeneration: intEnv(env.AUTOMATION_MAX_GENERATION, 3, 1),
    // Day 128 (§7.12.2) — per-tenant EXECUTION throttle: max events whose actions run per rolling
    // minute, per tenant. Over-limit events DEFER (stay pending, retried next window) — never dropped
    // or errored. In-memory single-process counter (services/automationRate.js) — assumes ONE dispatcher.
    maxExecutionsPerMinPerTenant: intEnv(env.AUTOMATION_MAX_EXEC_PER_MIN, 100, 1),
  },

  // Day 122 — time-trigger cron (jobs/timeTriggerSweeper.js): a per-minute birthday/anniversary +
  // idle scan that EMITS domain events the dispatcher drains. ENABLED as of Day 123 (the dispatcher
  // consume() now MATCHES rules — before that, emitting burned events to 'processed' with no action).
  // defaultTimezone is the fallback for customers whose branch_id is NULL; 'Asia/Kolkata' mirrors
  // branches.timezone's own schema default.
  timeTriggers: {
    sweepIntervalMs: intEnv(env.TIME_TRIGGER_SWEEP_INTERVAL_MS, 60000, 1000),
    sweeperEnabled: bool(env.TIME_TRIGGER_SWEEPER_ENABLED, true),
    defaultTimezone: env.TIME_TRIGGER_DEFAULT_TZ || 'Asia/Kolkata',
  },

  // Day 123 — automation rule-store guards: write-time caps on the CRUD route + the dispatcher's
  // condition evaluator, so one tenant's rule can't bloat the table or spin the SHARED cross-tenant
  // dispatcher. Mirrors the bsp.maxWebhookItems / meta.maxLeadgenItems shared-path-bound precedent.
  automationRules: {
    maxConditionBytes: intEnv(env.AUTOMATION_MAX_CONDITION_BYTES, 8000, 1),
    maxConditionDepth: intEnv(env.AUTOMATION_MAX_CONDITION_DEPTH, 12, 1),
    maxConditionNodes: intEnv(env.AUTOMATION_MAX_CONDITION_NODES, 200, 1),
    maxActions: intEnv(env.AUTOMATION_MAX_ACTIONS, 20, 1),
    maxActionsBytes: intEnv(env.AUTOMATION_MAX_ACTIONS_BYTES, 8000, 1),
    maxEnabledPerTenant: intEnv(env.AUTOMATION_MAX_ENABLED_PER_TENANT, 200, 1),
  },

  // Outbound tenant webhooks (Day 131-134 · Sprint 27 · W27). The dispatcher
  // (jobs/webhookDispatcher.js) fans subscribed domain events out to webhook_deliveries then
  // POSTs each, SIGNED HMAC-SHA256 (Anvatrix-Signature: t=,v1= — services/webhookSign.js).
  // It is interval-only (the eventBus LISTEN belongs to the automation dispatcher) so worst-case
  // fan-out latency = sweepIntervalMs. deliverTimeoutMs hard-caps one POST; leaseMs reclaims a
  // crashed in-flight 'delivering' row. backoffMinutes is the retry schedule: attempt N fails →
  // wait backoffMinutes[N-1]; past the end → 'dead'. Default 1m→5m→30m→2h→6h→24h→dead (6 retries
  // after the first attempt = 7 attempts). signatureToleranceSec is the skew window a tenant's
  // verifier should allow. intEnv() floors every value so a bad env can't hot-loop / NaN-cast.
  webhooks: {
    sweepIntervalMs: intEnv(env.WEBHOOK_SWEEP_INTERVAL_MS, 15000, 1000),
    fanoutBatchLimit: intEnv(env.WEBHOOK_FANOUT_BATCH_LIMIT, 200, 1),
    deliverBatchLimit: intEnv(env.WEBHOOK_DELIVER_BATCH_LIMIT, 100, 1),
    deliverTimeoutMs: intEnv(env.WEBHOOK_DELIVER_TIMEOUT_MS, 10000, 100),
    leaseMs: intEnv(env.WEBHOOK_LEASE_MS, 60000, 1000),
    maxResponseBytes: intEnv(env.WEBHOOK_MAX_RESPONSE_BYTES, 2000, 0),
    maxEventTypesPerHook: intEnv(env.WEBHOOK_MAX_EVENT_TYPES, 50, 1),
    maxPerTenant: intEnv(env.WEBHOOK_MAX_PER_TENANT, 25, 1),
    signatureToleranceSec: intEnv(env.WEBHOOK_SIGNATURE_TOLERANCE_SEC, 300, 1),
    dispatcherEnabled: bool(env.WEBHOOK_DISPATCHER_ENABLED, true),
    // Retry backoff in MINUTES (comma-separated env override). Invalid/empty → the default ladder.
    backoffMinutes: (() => {
      const parsed = (env.WEBHOOK_BACKOFF_MINUTES || '')
        .split(',').map((s) => Number(s.trim())).filter((n) => Number.isInteger(n) && n > 0);
      return parsed.length ? parsed : [1, 5, 30, 120, 360, 1440];
    })(),
  },

  // SLA breach sweeper (apptask Day-18). Per-lifecycle-stage dwell budget in MINUTES,
  // measured from customers.stage_entered_at. A customer that dwells past its budget
  // and hasn't been alerted (sla_alert_at IS NULL) triggers an FCM push + in-app
  // notification to the assigned agent + the tenant's admins/super_admins, then
  // sla_alert_at is stamped (fire-once per dwell; reset on any stage change). Only
  // stages with a POSITIVE budget are swept — customer/won/lost (0) are skipped.
  // intEnv() floors every value so a bad env can't hot-loop / disable a bound / NaN-cast.
  dunning: {
    // Day-based cadence (T+3 / T+7 / T+14) → sweep a few times a day (default 6h). Floor 1 min.
    sweepIntervalMs: intEnv(env.DUNNING_SWEEP_INTERVAL_MS, 6 * 60 * 60 * 1000, 60000),
    sweeperEnabled: bool(env.DUNNING_SWEEPER_ENABLED, true),
  },
  sla: {
    sweepIntervalMs: intEnv(env.SLA_SWEEP_INTERVAL_MS, 60000, 1000), // floor 1s
    batchLimit: intEnv(env.SLA_BATCH_LIMIT, 200, 1),
    sweeperEnabled: bool(env.SLA_SWEEPER_ENABLED, true),
    stages: {
      lead: intEnv(env.SLA_LEAD_MINUTES, 1440, 0), // 24h
      opportunity: intEnv(env.SLA_OPPORTUNITY_MINUTES, 4320, 0), // 72h
      customer: intEnv(env.SLA_CUSTOMER_MINUTES, 0, 0), // 0 = no SLA
      won: 0,
      lost: 0, // terminal — never swept
    },
  },

  // Attendance punch reminders (Sprint 11, Day 55) — in-process sweeper (NO BullMQ/Redis).
  // leadMinutes: fire the punch-IN nudge this many minutes BEFORE shift_start; graceMinutes:
  // fire the punch-OUT nudge this many minutes AFTER shift_end. Fire-times are evaluated in the
  // BRANCH timezone. maxOpenShiftHours caps the punch-out reminder (beyond it the open row is a
  // forgotten-punch-out CORRECTION case, not a reminder). Disable in CI via
  // ATT_REMINDER_SWEEPER_ENABLED=false (tests call tick({tenantId}) directly regardless).
  attendanceReminders: {
    leadMinutes: intEnv(env.ATT_REMINDER_LEAD_MINUTES, 15, 1),
    graceMinutes: intEnv(env.ATT_REMINDER_GRACE_MINUTES, 30, 1),
    sweepIntervalMs: intEnv(env.ATT_REMINDER_SWEEP_INTERVAL_MS, 60000, 1000), // floor 1s
    batchLimit: intEnv(env.ATT_REMINDER_BATCH_LIMIT, 200, 1),
    maxOpenShiftHours: intEnv(env.ATT_REMINDER_MAX_OPEN_HOURS, 18, 1),
    sweeperEnabled: bool(env.ATT_REMINDER_SWEEPER_ENABLED, true),
  },

  // Monthly leave accrual (Sprint 13, Day 61). The sweeper self-gates on the 1st @ >=02:00 in the
  // tenant's anchor-branch local time, so an hourly tick credits promptly and is a cheap no-op on
  // every other day. Set LEAVE_ACCRUAL_SWEEPER_ENABLED=false in tests (they call runAccrual() directly).
  leaveAccrual: {
    sweepIntervalMs: intEnv(env.LEAVE_ACCRUAL_SWEEP_INTERVAL_MS, 60 * 60 * 1000, 60000), // hourly; floor 1m
    sweeperEnabled: bool(env.LEAVE_ACCRUAL_SWEEPER_ENABLED, true),
  },

  // Quarterly state minimum-wage refresh (Sprint 31 · Day 154). The sweeper self-gates on the 1st of a
  // quarter (Jan/Apr/Jul/Oct) at >= 02:00 IST, so a daily tick is a cheap no-op otherwise. Set
  // MIN_WAGE_SWEEPER_ENABLED=false in tests (they call runMinWageRefresh({asOfDate}) directly).
  // intEnv() floors the interval so a bad env can't hot-loop.
  minWage: {
    sweepIntervalMs: intEnv(env.MIN_WAGE_SWEEP_INTERVAL_MS, 24 * 60 * 60 * 1000, 60000), // daily; floor 1m
    sweeperEnabled: bool(env.MIN_WAGE_SWEEPER_ENABLED, true),
  },

  // Month-end WhatsApp overage billing (Day 77 · §7.6, §9.3). Fires on the 1st @ >=02:00 IST and
  // bills the PRIOR month: each metered tenant's overage messages vs wa_msgs_per_mo → a PENDING
  // billing_invoices row (NO auto-charge — Razorpay collection deferred). Hourly tick is a cheap
  // no-op on non-1st days. Set WA_OVERAGE_SWEEPER_ENABLED=false in tests (they call runOverage()
  // directly, bypassing the clock gate). intEnv() floors the interval so a bad env can't hot-loop.
  monthEndOverage: {
    sweepIntervalMs: intEnv(env.WA_OVERAGE_SWEEP_INTERVAL_MS, 60 * 60 * 1000, 60000), // hourly; floor 1m
    sweeperEnabled: bool(env.WA_OVERAGE_SWEEPER_ENABLED, true),
  },

  // WhatsApp bulk-send queue (V1): in-process sweeper, selected customers only.
  // Keep the default pace conservative; this is not a high-volume campaign engine.
  waBroadcasts: {
    sweepIntervalMs: intEnv(env.WA_BROADCAST_SWEEP_INTERVAL_MS, 30000, 1000),
    batchLimit: intEnv(env.WA_BROADCAST_BATCH_LIMIT, 50, 1),
    concurrency: intEnv(env.WA_BROADCAST_CONCURRENCY, 5, 1),
    paceMs: intEnv(env.WA_BROADCAST_PACE_MS, 200, 0),
    sweeperEnabled: bool(env.WA_BROADCAST_SWEEPER_ENABLED, true),
  },

  // Onboarding lifecycle-email drip (Day 66). The sweeper advances a new tenant
  // welcome→check_in (T+1) →feature_highlight (T+3) and sends the matching marketing email,
  // gated by a day-based age. A few ticks a day suffice; default hourly so a fresh tenant gets
  // its T+1 nudge promptly. Set ONBOARDING_DRIP_SWEEPER_ENABLED=false in tests (they call
  // runDrip({asOfDate}) directly). intEnv() floors the interval so a bad env can't hot-loop.
  onboardingDrip: {
    sweepIntervalMs: intEnv(env.ONBOARDING_DRIP_SWEEP_INTERVAL_MS, 60 * 60 * 1000, 60000), // hourly; floor 1m
    sweeperEnabled: bool(env.ONBOARDING_DRIP_SWEEPER_ENABLED, true),
  },

  // Date-rollover auto-punch-out (jobs/staleAttendanceSweeper). A forgotten punch-out is auto-punched-
  // out at the branch-local midnight FOLLOWING its shift-end day (overnight-aware) → status 'absent',
  // zero worked, punch_out stamped at that exact midnight. Runs every 15 min so the absent mark lands
  // soon after midnight (the punch_out_at is the exact midnight regardless of when the sweep fires).
  // Set STALE_ATTENDANCE_SWEEPER_ENABLED=false in CI (tests call tick()).
  staleAttendance: {
    sweepIntervalMs: intEnv(env.STALE_ATTENDANCE_SWEEP_INTERVAL_MS, 15 * 60 * 1000, 60000), // 15 min; floor 1m
    sweeperEnabled: bool(env.STALE_ATTENDANCE_SWEEPER_ENABLED, true),
  },

  // GPStacking Phase 4 — movement watcher (jobs/movementWatcherSweeper). Force-completes a trip whose
  // parent attendance row has closed (revoke via status leaving 'active'), alerts the employee on GPS
  // offline/resumed, and purges raw points past the tenant's retention window. Set
  // MOVEMENT_WATCHER_SWEEPER_ENABLED=false in CI (tests call tick({tenantId}) directly).
  movementWatcher: {
    sweepIntervalMs: intEnv(env.MOVEMENT_WATCHER_SWEEP_INTERVAL_MS, 60 * 1000, 10000), // 1 min; floor 10s
    sweeperEnabled: bool(env.MOVEMENT_WATCHER_SWEEPER_ENABLED, true),
  },

  // Android call-metadata health transitions. The native device heartbeat is
  // expected every minute; the job marks silence at 60m, alerts the employee at
  // 2h and same-branch managers at 24h, then emits one recovery per alerted
  // audience. Tests invoke tick({tenantId, asOf}) directly.
  callHealthAlerts: {
    sweepIntervalMs: intEnv(env.CALL_HEALTH_ALERT_SWEEP_INTERVAL_MS, 60 * 1000, 10000),
    sweeperEnabled: bool(env.CALL_HEALTH_ALERT_SWEEPER_ENABLED, true),
    batchLimit: intEnv(env.CALL_HEALTH_ALERT_BATCH_LIMIT, 500, 1),
    // Silent data-only FCM that wakes a quiet device's native sync BEFORE it turns
    // degraded/alerted. Ships OFF; the owner flips it on after APK adoption.
    nudgeEnabled: bool(env.CALL_SYNC_NUDGE_ENABLED, false),
    nudgeAfterMinutes: intEnv(env.CALL_SYNC_NUDGE_AFTER_MINUTES, 45, 5),
    nudgeTtlSeconds: intEnv(env.CALL_SYNC_NUDGE_TTL_SECONDS, 600, 60),
  },

  // DPDP data-rights jobs (Sprint 30). Both are in-process setInterval sweepers on adminPool
  // (cross-tenant), started only in server.start(); tests call their tick() directly with the
  // sweeper disabled. intEnv() floors the intervals so a bad env can't hot-loop.
  //   • EXPORT (Day 146): drains pending tenant_data_exports → encrypted ZIP of all tenant data
  //     → R2 → a presigned download link (default 7-day TTL) emailed to the requester.
  //   • ERASURE (Day 147): drains APPROVED ('in_progress') erasure DSRs → hard-deletes the
  //     customer + audit-logs it. Erasure is IRREVERSIBLE → enabled by default but a deliberate
  //     DPDP_ERASURE_SWEEPER_ENABLED=false flips the cutover off.
  dpdp: {
    exportSweepIntervalMs: intEnv(env.DPDP_EXPORT_SWEEP_INTERVAL_MS, 30000, 5000),
    exportSweeperEnabled: bool(env.DPDP_EXPORT_SWEEPER_ENABLED, true),
    exportLinkTtlSeconds: intEnv(env.DPDP_EXPORT_LINK_TTL_SECONDS, 7 * 24 * 60 * 60, 60), // 7-day TTL
    exportMaxRowsPerTable: intEnv(env.DPDP_EXPORT_MAX_ROWS_PER_TABLE, 100000, 1),
    // Hard ceiling on the generated ZIP (pre-encryption). The whole archive is buffered in memory,
    // so a runaway tenant could OOM the process — fail the job cleanly instead. 200 MB default.
    exportMaxBytes: intEnv(env.DPDP_EXPORT_MAX_BYTES, 200 * 1024 * 1024, 1024 * 1024),
    erasureSweepIntervalMs: intEnv(env.DPDP_ERASURE_SWEEP_INTERVAL_MS, 60000, 5000),
    erasureSweeperEnabled: bool(env.DPDP_ERASURE_SWEEPER_ENABLED, true),
    // DSR response window in DAYS — deliberately UNSET (D-339). null means the product
    // promises no deadline: routes/dpdpRequests.js then records every request with
    // due_at NULL, so the deadline is TRACKABLE without being ASSERTED. Three earlier
    // passes (audit class 290, D-304, D-307) each deleted an unfounded "we answer within
    // 30 days" claim because nothing in the product tracked one; the column now exists,
    // but CHOOSING the number is a business decision the owner has explicitly deferred.
    // Do NOT give this a numeric fallback — that would recreate the same claim, in the
    // one place least likely to be read.
    //
    // Why null and not 0: intEnv() returns its default verbatim for unset/'' AND for any
    // present-but-invalid value, and it only accepts integers ≥ min. With min = 1, the
    // inputs '0', '-5', '30d' and '30.5' all collapse back to null, and NO valid input can
    // ever produce null. So "no window has been agreed" (null) is structurally impossible
    // to confuse with "a window of zero days". Presence of the integer IS the switch —
    // there is deliberately no separate enable flag, and this is NOT in missingCritical():
    // unset is the intended shipped state, not a misconfiguration.
    // Unset by default: the business has not agreed a window and the schema refuses to invent one
    // (D-339). min 1 / max 365 bound it at both ends — intEnv returns the default (null) for
    // anything outside the range, so '0', '-5', '400', '30d' and '30.5' all read as NO WINDOW
    // rather than as a promise. The ceiling also keeps make_interval() inside timestamptz range,
    // where an unbounded value raised a bare 500 instead of a refusal (D-352).
    responseDays: intEnv(env.DPDP_RESPONSE_DAYS, null, 1, 365),
  },

  // -- Tenant audit-log retention (D-357) -----------------------------------------------------
  // The owner fixed the window on 7-Sep-2026: KEEP 400 DAYS (13 months - a full year plus one, so a
  // year-on-year comparison always has both sides). It is enforced by DROPPING whole monthly
  // partitions of anvatrix.tenant_audit_log, so the DELIVERED window is 400-431 days: a month is
  // only retired once its ENTIRE range is past the cutoff. Never less than 400, sometimes more.
  //
  // THE WINDOW CARRIES A DEFAULT; THE DESTRUCTION DOES NOT. Those are two different questions, and
  // the neighbours in this file answer them differently for a reason.
  //   - retentionDays = 400 by default, because 400 is an AGREED BUSINESS FACT and belongs written
  //     down. This is NOT the dpdp.responseDays case above: that stays null because a number there
  //     would ASSERT A PROMISE to a data principal nobody agreed (D-339). A retention window
  //     asserts nothing to anyone; leaving it blank would relocate the decision, not protect it.
  //     min is 400, not 1, so a typo of 40 reads as INVALID and falls back to 400 rather than
  //     deleting 13 months of audit trail - intEnv returns the default for ANY out-of-range value.
  //   - the DROP half is not here at all: the owner runs it (D-360), and the SQL function is
  //     granted to no runtime role, so there is no flag that could turn deletion on.
  //       (a) it drops an AUDIT TRAIL - the one dataset whose whole value is that it cannot be
  //           quietly removed, and a dropped partition cannot be recovered from the application;
  //       (b) it is this codebase FIRST job that issues DDL at runtime (before this change, grep
  //           for DROP TABLE across src/jobs and src/services returns zero hits);
  //       (c) every other ON-by-default destructive sweeper here is survivable ONLY because a
  //           schema-readiness probe holds it inert until a migration lands - callLogRetentionSweeper
  //           is a no-op until call_logs.is_important exists. tenant_audit_log ALREADY exists, with
  //           rows, so there is no such brake. Copying bool(..., true) would copy the flag WITHOUT
  //           the safety net, onto a staging clone, a restored backup, a dev laptop on a shared DB
  //           or a CI runner with a real DATABASE_URL. Unset-and-inert costs disk and is fully
  //           reversible; set-and-dropping is not. Nothing is old enough to drop before ~Aug-2027
  //           anyway, so this flag costs a year of nothing and buys the one call that cannot be
  //           undone. The startup log line states which way it is set, so the flag - not a stale
  //           registration comment in server.js - is the ground truth.
  //   - maintenanceEnabled = true, and it is deliberately a SEPARATE flag. Creating next month's
  //     partition is safe, idempotent and MUST happen: once rows for month M land in the DEFAULT
  //     partition, creating M starts failing and only a row-move fixes it. One combined flag would
  //     make "maintain the partitions but delete nothing" unsayable - which is exactly the state
  //     every deployment should sit in for the next twelve months.
  //
  // Prefix note: AUDIT_LOG_* governs anvatrix.tenant_audit_log ONLY. anvatrix.platform_audit_log is
  // a different, platform-scoped table with no retention job, and none of this touches it.
  tenantAuditRetention: {
    sweepIntervalMs: intEnv(env.AUDIT_LOG_RETENTION_SWEEP_INTERVAL_MS, 6 * 60 * 60 * 1000, 60000),
    retentionDays: intEnv(env.AUDIT_LOG_RETENTION_DAYS, 400, 400, 3650),
    // Months pre-created ahead of the current one. 3 is the enforced floor (running out is
    // expensive to undo, a spare empty partition costs nothing) and 12 the ceiling: the audit
    // screen default view adds no occurred_at predicate, so the hot query prunes nothing and locks
    // the parent plus ~6 relations per partition against a max_locks_per_transaction of 64.
    aheadMonths: intEnv(env.AUDIT_LOG_PARTITION_AHEAD_MONTHS, 6, 3, 12),
    // Per-run cap for the OWNER command `npm run audit:drop-expired`. Each DROP takes ACCESS
    // EXCLUSIVE on the parent, which collides with the audit CSV export, so a small budget keeps
    // any single run short. Nothing in the server process reads this — the job cannot drop.
    maxDropsPerTick: intEnv(env.AUDIT_LOG_RETENTION_MAX_DROPS_PER_TICK, 3, 1, 12),
    // The background job creates partitions ahead and reports what is expired. It does NOT drop:
    // the owner split the halves on 7-Sep-2026 (D-360) and the drop function is granted to no
    // runtime role, so there is no flag here to turn deletion on.
    maintenanceEnabled: bool(env.AUDIT_LOG_PARTITION_MAINTENANCE_ENABLED, true),
  },

  bootstrap: {
    tenantName: env.BOOTSTRAP_TENANT_NAME || 'Anvatrix',
    tenantSlug: env.BOOTSTRAP_TENANT_SLUG || 'anvatrix',
    billingEmail: env.BOOTSTRAP_BILLING_EMAIL || env.BOOTSTRAP_EMAIL,
    name: env.BOOTSTRAP_NAME || 'Super Admin',
    mobile: env.BOOTSTRAP_MOBILE || '9999999999',
    email: env.BOOTSTRAP_EMAIL,
    password: env.BOOTSTRAP_PASSWORD,
  },

  // First platform_owner, created by `npm run seed:platform`. Lives OUTSIDE any
  // tenant. 2FA is NOT enabled at seed time — the owner enrolls on first login
  // (/platform/auth/login → /2fa/setup → /2fa/enable).
  platformOwner: {
    email: env.PLATFORM_OWNER_EMAIL,
    name: env.PLATFORM_OWNER_NAME || 'Platform Owner',
    mobile: env.PLATFORM_OWNER_MOBILE || null,
    password: env.PLATFORM_OWNER_PASSWORD,
  },

  // Cloudflare R2 (S3-compatible) object storage. Day-21 import: the client uploads
  // the file directly to R2 via a presigned PUT; the backend reads it to parse.
  r2: {
    accountId: env.R2_ACCOUNT_ID,
    accessKeyId: env.R2_ACCESS_KEY_ID,
    secretAccessKey: env.R2_SECRET_ACCESS_KEY,
    bucket: env.R2_BUCKET, // PRIVATE bucket — import files (presigned read), never public
    endpoint: env.R2_ENDPOINT, // https://<account>.r2.cloudflarestorage.com
    region: env.R2_REGION || 'auto',
    // SEPARATE PUBLIC bucket for brand/profile images (logos/avatars) so the private import
    // bucket is never exposed. Served via its r2.dev / custom-domain base URL.
    publicBucket: env.R2_PUBLIC_BUCKET || null,
    publicBaseUrl: env.R2_PUBLIC_BASE_URL || null,
  },

  // Google Maps Platform — Places API (New) powers location search. The key lives
  // SERVER-SIDE ONLY (the app calls /v1/geocode, never Google directly), so it is
  // never exposed in the client. Set GOOGLE_MAPS_API_KEY in backend/.env.
  google: {
    mapsApiKey: env.GOOGLE_MAPS_API_KEY || null,
    // Google Roads API ("Snap to Roads") — road-snaps the movement trail into a clean route line.
    // Same server-side pattern as mapsApiKey (never sent to the client). Falls back to the Maps key,
    // so enabling "Roads API" on the existing server key is enough; or set a dedicated GOOGLE_ROADS_API_KEY.
    roadsApiKey: env.GOOGLE_ROADS_API_KEY || env.GOOGLE_MAPS_API_KEY || null,
    // Google Geocoding API — REVERSE geocode (movement stop coords → a short address for the timeline).
    // Same server-side IP-restricted key; falls back to the Roads/Maps key so ONE server key serves all.
    geocodeApiKey: env.GOOGLE_GEOCODE_API_KEY || env.GOOGLE_ROADS_API_KEY || env.GOOGLE_MAPS_API_KEY || null,
    // Google OAuth (Day 116 · Google Sheets lead sync). Per-tenant OFFLINE access → a refresh token,
    // stored AES-256-GCM on channel_connections (platform='google'). oauthRedirectUri is a DEDICATED
    // env — Google rejects localhost + demands a registered HTTPS origin, so it is NOT derived from
    // apiBaseUrl here (the route falls back to an apiBaseUrl-derived URL only if this is unset; see
    // docs/GOOGLE-SHEETS-SYNC-DECISION.md go-live gate). Unset clientId/secret → the Connect page
    // stays "setup pending" and the sweeper no-ops. clientId is non-secret; clientSecret is a secret.
    oauthClientId: env.GOOGLE_OAUTH_CLIENT_ID || null,
    oauthClientSecret: env.GOOGLE_OAUTH_CLIENT_SECRET || null,
    oauthRedirectUri: env.GOOGLE_OAUTH_REDIRECT_URI || null,
    // Google Picker browser API key (the no-CASA "choose a sheet" UI). NON-secret like the Maps web key
    // — protected by an HTTP-referrer restriction in the Cloud console, not by secrecy. Exposed to the
    // Flutter web client via GET /v1/social/google so the Picker can open. Unset → the page hides the
    // "Choose from Google" button and falls back to paste-a-link.
    pickerApiKey: env.GOOGLE_PICKER_API_KEY || null,
    // Default connect (server-side) scopes: read-only Sheets + openid/email. DRIVE-FREE — choosing a sheet
    // happens CLIENT-SIDE via the Google Picker (drive.file, NON-restricted → NO CASA), so the server token
    // never needs a Drive scope. Sync then reads the picked sheet by id with spreadsheets.readonly.
    // The writable 'spreadsheets' scope (D117 push-back) stays opt-in, injected only on /oauth/start?write=1.
    oauthScopes: (env.GOOGLE_OAUTH_SCOPES
      || 'https://www.googleapis.com/auth/spreadsheets.readonly,openid,email')
      .split(',').map((s) => s.trim()).filter(Boolean),
    // D117 outbound: the WRITABLE Sheets scope, requested ONLY on a re-consent (/oauth/start?write=1)
    // when a tenant turns on push-back — the default connect stays read-only so inbound-only tenants
    // never see Google's "edit all your spreadsheets" consent screen. It is a Google SENSITIVE scope
    // (production write-back is dark until OAuth app verification — see the decision doc go-live gate).
    oauthWriteScope: env.GOOGLE_OAUTH_WRITE_SCOPE || 'https://www.googleapis.com/auth/spreadsheets',
    // Optional "Browse my sheets" picker: listing the account's spreadsheets needs the Drive metadata
    // scope (the Sheets API cannot enumerate files). Requested ONLY on a /oauth/start?browse=1 re-consent
    // — the default connect stays Drive-free (lighter consent, no restricted-scope security review).
    oauthBrowseScope: env.GOOGLE_OAUTH_BROWSE_SCOPE || 'https://www.googleapis.com/auth/drive.metadata.readonly',
    sheetsTimeoutMs: intEnv(env.GOOGLE_SHEETS_TIMEOUT_MS, 8000, 100),
  },

  // Razorpay (subscriptions/billing, §7.15). Keys are SERVER-SIDE only — the client never
  // sees the secret; it opens Razorpay Checkout with the public key_id + the subscription_id
  // we return. webhookSecret verifies inbound webhook signatures. Test keys (rzp_test_…) in
  // backend/.env until live KYC is done.
  razorpay: {
    keyId: env.RAZORPAY_KEY_ID || null,
    keySecret: env.RAZORPAY_KEY_SECRET || null,
    webhookSecret: env.RAZORPAY_WEBHOOK_SECRET || null,
  },

  // Sentry error monitoring (optional). When SENTRY_DSN is unset OR under the test
  // suite, Sentry never initializes / phones home — see src/sentry.js. PII-safe:
  // beforeSend scrubs auth headers + a key-denylist (password/token/otp/etc.) and
  // sendDefaultPii is false. A real DSN is set only in production.
  sentry: {
    dsn: env.SENTRY_DSN || null,
  },

  // Day 201 — distributed tracing (OpenTelemetry → any OTLP backend; Grafana Cloud Tempo
  // is the documented target — src/tracing.js + docs/DAY201-PLAN.md). OPTIONAL like Sentry:
  // endpoint unset → tracing is a complete no-op (deliberately NOT in missingCritical()).
  // The exporter itself reads the STANDARD OTEL_EXPORTER_OTLP_* envs (endpoint gets the
  // spec /v1/traces suffix; OTEL_EXPORTER_OTLP_HEADERS carries the backend auth — a
  // SECRET, never log it). sampleRatio clamps to [0,1] and, when tracing is on, also
  // drives Sentry's tracesSampleRate so Sentry + the OTLP backend sample consistently.
  // Day 204 — the planFor() cache (services/planCache.js): explicit invalidation at every
  // subscription write; the TTL is only the backstop for owner-run SQL / missed writers.
  // Kill switch: PLAN_CACHE_ENABLED=false → pure pass-through.
  cache: {
    enabled: bool(env.PLAN_CACHE_ENABLED, true),
    planTtlMs: intEnv(env.PLAN_CACHE_TTL_MS, 90000, 1000),
  },

  tracing: {
    otlpEndpoint: env.OTEL_EXPORTER_OTLP_ENDPOINT || env.OTEL_EXPORTER_OTLP_TRACES_ENDPOINT || null,
    sampleRatio: (() => {
      const n = Number(env.TRACING_SAMPLE_RATIO);
      return Number.isFinite(n) && n >= 0 && n <= 1 ? n : 0.1;
    })(),
    serviceName: env.OTEL_SERVICE_NAME || 'anvatrix-backend',
    enabled:
      !isTest &&
      Boolean(env.OTEL_EXPORTER_OTLP_ENDPOINT || env.OTEL_EXPORTER_OTLP_TRACES_ENDPOINT),
  },

  // AES-256-GCM key for encrypting per-tenant secrets stored in the DB (WhatsApp BSP API key +
  // webhook secret in tenant_comms_config — §7.6). 32 bytes as 64 hex chars. Generate:
  //   node -e "console.log(require('crypto').randomBytes(32).toString('hex'))"
  // Unset = services/encrypt.js throws → only needed once a tenant configures WhatsApp; the
  // rest of the app boots fine without it. Set it in prod env (LAUNCH-RUNBOOK §1).
  dbEncryptionKey: env.DB_ENCRYPTION_KEY || '',

  // WhatsApp BSP send + failover (§7.6, Day 72). A send that 5xx's OR exceeds sendTimeoutMs is a
  // FAILURE; consecutiveFailThreshold such failures in a row trip the breaker → the tenant is
  // pinned to the AiSensy fallback for cooldownMs, after which the next send re-probes 360Dialog.
  // intEnv floors/validates each so a bad env can't produce a 0ms timeout (NaN→setTimeout 0 →
  // every send aborts) or a never-tripping breaker (NaN >= 3 is false).
  bsp: {
    sendTimeoutMs: intEnv(env.BSP_SEND_TIMEOUT_MS, 5000, 100),
    consecutiveFailThreshold: intEnv(env.BSP_FAIL_THRESHOLD, 3, 1),
    cooldownMs: intEnv(env.BSP_COOLDOWN_MS, 15 * 60 * 1000, 1000),
    // Day 79: cap items (template events + inbound messages + status receipts) processed per inbound
    // webhook. The whole batch runs in ONE withTenant txn holding one pool connection for N sequential
    // round-trips, so an unbounded payload amplifies pool pressure — reject oversize (413) before the txn.
    maxWebhookItems: intEnv(env.WA_MAX_WEBHOOK_ITEMS, 100, 1),
    // Meta Graph API version for the Cloud API direct send path (services/bspClient 'cloud_api'
    // branch). Env-overridable so a version bump needs no code change. Format: 'vNN.0'.
    graphApiVersion: env.WA_GRAPH_API_VERSION || 'v26.0',
  },

  // Shared Anvatrix Meta App (Day 111 · Phase 3 social lead sources). ONE app for ALL tenants —
  // Facebook Lead Ads + Messenger + Instagram events arrive at the single app-level webhook
  // /v1/webhooks/meta (NO tenant id in the URL) and are HMAC-verified with this ONE app secret;
  // the verify token is checked on the GET subscription handshake. The tenant is resolved from the
  // payload's account id via channel_connections (services/channelConnections.js). Per
  // docs/META-SHARED-APP-DECISION.md. Unset → verification is unavailable, signed POSTs fail closed,
  // and the Connect page stays in its "setup pending" state. appId is non-secret; appSecret +
  // verifyToken are secrets — set them in prod env, never commit.
  meta: {
    appId: env.META_APP_ID || null,
    appSecret: env.META_APP_SECRET || null,
    // Instagram API with Instagram Login is a separate Meta product with its
    // own app id/secret. Keeping these credentials separate is what lets a
    // professional Instagram account connect without owning a Facebook Page,
    // while the existing Facebook/Page-linked flow remains fully supported.
    instagramAppId: env.META_INSTAGRAM_APP_ID || null,
    instagramAppSecret: env.META_INSTAGRAM_APP_SECRET || null,
    verifyToken: env.META_VERIFY_TOKEN || null,
    // Facebook and Instagram are independent products in Anvatrix. Keep two
    // reviewed Login for Business configurations so each consent screen grants
    // only the permissions for the channel the admin chose. META_LOGIN_CONFIG_ID
    // remains a backward-compatible alias for the Facebook configuration.
    facebookLoginConfigId:
      env.META_FACEBOOK_LOGIN_CONFIG_ID || env.META_LOGIN_CONFIG_ID || null,
    instagramLoginConfigId: env.META_INSTAGRAM_LOGIN_CONFIG_ID || null,
    loginConfigId: env.META_FACEBOOK_LOGIN_CONFIG_ID || env.META_LOGIN_CONFIG_ID || null,
    // Meta does not expose a dependable runtime signal that proves BOTH Advanced Access/App Review
    // and Live mode for arbitrary client accounts. The owner flips this only after review + an
    // external non-developer smoke test; scopes/subscriptions alone must never imply public readiness.
    publicTrafficApproved: bool(env.META_PUBLIC_TRAFFIC_APPROVED, false),
    instagramPublicTrafficApproved: bool(
      env.META_INSTAGRAM_PUBLIC_TRAFFIC_APPROVED,
      false,
    ),
    whatsappEmbeddedSignupConfigId:
      env.WA_EMBEDDED_SIGNUP_CONFIG_ID || env.META_WHATSAPP_EMBEDDED_SIGNUP_CONFIG_ID || null,
    facebookOauthScopes: (
      env.META_FACEBOOK_OAUTH_SCOPES
      || FACEBOOK_OAUTH_SCOPES.join(',')
    )
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean),
    instagramOauthScopes: (
      env.META_INSTAGRAM_OAUTH_SCOPES || INSTAGRAM_OAUTH_SCOPES.join(',')
    )
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean),
    instagramBusinessOauthScopes: (
      env.META_INSTAGRAM_BUSINESS_OAUTH_SCOPES
      || INSTAGRAM_BUSINESS_OAUTH_SCOPES.join(',')
    )
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean),
    // Legacy read-only alias for older diagnostics. The social route selects
    // facebookOauthScopes/instagramOauthScopes by the requested target.
    oauthScopes: (
      env.META_FACEBOOK_OAUTH_SCOPES
      || FACEBOOK_OAUTH_SCOPES.join(',')
    )
      .split(',')
      .map((s) => s.trim())
      .filter(Boolean),
    graphApiVersion: env.META_GRAPH_API_VERSION || env.WA_GRAPH_API_VERSION || 'v26.0',
    // Instagram Login is versioned independently from the legacy Facebook
    // Graph calls. Do not silently move existing Page integrations during an
    // Instagram API upgrade.
    instagramGraphApiVersion: env.META_INSTAGRAM_GRAPH_API_VERSION || 'v26.0',
    // Session locks are acquired with non-blocking probes. This deadline keeps
    // one contended Meta account from exhausting the dedicated direct pool.
    sessionLockTimeoutMs: intEnv(env.META_SESSION_LOCK_TIMEOUT_MS, 5000, 100),
    // Inline work budget on the public shared webhook. Valid signed deliveries above
    // this count move to the encrypted durable spool rather than being rejected.
    maxLeadgenItems: intEnv(env.META_MAX_LEADGEN_ITEMS, 100, 1),
  },

  // Valid-HMAC Meta deliveries above the inline item cap are encrypted into an
  // app-global spool and drained in bounded, resumable chunks. The spool is
  // deliberately independent from the leadgen/social materializer workers: it
  // only reproduces their existing durable enqueue boundary.
  metaWebhookSpool: {
    sweepIntervalMs: intEnv(env.META_WEBHOOK_SPOOL_SWEEP_INTERVAL_MS, 5000, 1000),
    batchLimit: intEnv(env.META_WEBHOOK_SPOOL_BATCH_LIMIT, 5, 1),
    chunkSize: intEnv(env.META_WEBHOOK_SPOOL_CHUNK_SIZE, 25, 1),
    leaseMs: intEnv(env.META_WEBHOOK_SPOOL_LEASE_MS, 120000, 1000),
    // Alert threshold only: signed deliveries keep retrying with bounded backoff
    // until they succeed, so a transient/long outage cannot silently discard them.
    maxAttempts: intEnv(env.META_WEBHOOK_SPOOL_MAX_ATTEMPTS, 10, 1),
    cleanupBatchLimit: intEnv(env.META_WEBHOOK_SPOOL_CLEANUP_BATCH_LIMIT, 100, 1),
    cleanupIntervalMs: intEnv(env.META_WEBHOOK_SPOOL_CLEANUP_INTERVAL_MS, 60 * 60 * 1000, 60000),
    doneRetentionMs: intEnv(env.META_WEBHOOK_SPOOL_DONE_RETENTION_MS, 7 * 24 * 60 * 60 * 1000, 60000),
    sweeperEnabled: bool(env.META_WEBHOOK_SPOOL_SWEEPER_ENABLED, true),
  },

  // Provider-side Page/Instagram subscriptions can drift or a connect-time
  // Graph call can fail transiently after the durable account claim succeeds.
  // Periodically read back + repair those fields so customers do not have to
  // reconnect just to make leads/messages begin flowing.
  metaSubscriptionRepair: {
    sweepIntervalMs: intEnv(env.META_SUBSCRIPTION_REPAIR_SWEEP_INTERVAL_MS, 30000, 1000),
    batchLimit: intEnv(env.META_SUBSCRIPTION_REPAIR_BATCH_LIMIT, 5, 1),
    leaseMs: intEnv(env.META_SUBSCRIPTION_REPAIR_LEASE_MS, 120000, 30000),
    healthyCheckMs: intEnv(
      env.META_SUBSCRIPTION_REPAIR_HEALTHY_CHECK_MS, 6 * 60 * 60 * 1000, 60000,
    ),
    sweeperEnabled: bool(env.META_SUBSCRIPTION_REPAIR_SWEEPER_ENABLED, true),
  },

  // Facebook Lead Ads → customer sweeper (Day 111). Drains ai_inbound_jobs out-of-band — the webhook
  // only ENQUEUES + 200-acks; this does the Graph fetch + dedup + route + create. In-process
  // setInterval, mirrors the other sweepers. Disable in CI via LEADGEN_SWEEPER_ENABLED=false.
  leadgen: {
    sweepIntervalMs: intEnv(env.LEADGEN_SWEEP_INTERVAL_MS, 20000, 1000),
    batchLimit: intEnv(env.LEADGEN_BATCH_LIMIT, 25, 1),
    maxAttempts: intEnv(env.LEADGEN_MAX_ATTEMPTS, 5, 1),
    sweeperEnabled: bool(env.LEADGEN_SWEEPER_ENABLED, true),
  },

  socialInbox: {
    sweepIntervalMs: intEnv(env.SOCIAL_INBOX_SWEEP_INTERVAL_MS, 5000, 1000),
    batchLimit: intEnv(env.SOCIAL_INBOX_BATCH_LIMIT, 50, 1),
    maxAttempts: intEnv(env.SOCIAL_INBOX_MAX_ATTEMPTS, 5, 1),
    sweeperEnabled: bool(env.SOCIAL_INBOX_SWEEPER_ENABLED, true),
    // Best-effort first-connect history. The service applies immutable hard
    // ceilings (30 days / 50 conversations / 20 messages per conversation /
    // 1,000 messages) even when an environment value is larger.
    historyCutoffDays: intEnv(env.META_HISTORY_CUTOFF_DAYS, 30, 1),
    historyMaxConversations: intEnv(env.META_HISTORY_MAX_CONVERSATIONS, 50, 1),
    historyMaxMessagesPerConversation: intEnv(
      env.META_HISTORY_MAX_MESSAGES_PER_CONVERSATION, 20, 1,
    ),
    historyMaxMessages: intEnv(env.META_HISTORY_MAX_MESSAGES, 1000, 1),
    historyMaxAttempts: intEnv(env.META_HISTORY_MAX_ATTEMPTS, 8, 1),
    historyLeaseMs: intEnv(env.META_HISTORY_LEASE_MS, 2 * 60 * 1000, 30000),
  },

  // Google Sheets → customer sweeper (Day 116). POLLS active sheet_sync_bindings (Sheets has NO
  // row-change webhook), refreshes the per-tenant Google token, reads each bound sheet, and ingests
  // NEW rows as leads via services/leadIngest. In-process setInterval, mirrors the other sweepers.
  // Disable in CI via GOOGLE_SHEETS_SWEEPER_ENABLED=false. sweepIntervalMs = how often the timer
  // fires (responsive); pollEveryMs = the per-binding re-read cadence (next_poll_at stagger).
  googleSheets: {
    sweepIntervalMs: intEnv(env.GOOGLE_SHEETS_SWEEP_INTERVAL_MS, 60 * 1000, 10000),
    pollEveryMs: intEnv(env.GOOGLE_SHEETS_POLL_EVERY_MS, 5 * 60 * 1000, 30000),
    batchLimit: intEnv(env.GOOGLE_SHEETS_BATCH_LIMIT, 5, 1),          // bindings processed per tick
    maxRowsPerTick: intEnv(env.GOOGLE_SHEETS_MAX_ROWS_PER_TICK, 200, 1),
    maxRows: intEnv(env.GOOGLE_SHEETS_MAX_ROWS, 10000, 100),         // bounded A1 range ceiling (a big sheet drains across ticks)
    tokenSkewMs: intEnv(env.GOOGLE_SHEETS_TOKEN_SKEW_MS, 60 * 1000, 0), // refresh this early before expiry
    sweeperEnabled: bool(env.GOOGLE_SHEETS_SWEEPER_ENABLED, true),
    // D117 outbound CRM→sheet status mirror (a 2nd pass in the SAME sweeper tick, after inbound).
    // outboundEnabled is a global kill-switch; per-binding outbound_enabled (default FALSE) + the write
    // scope still gate every write. maxPushRowsPerTick caps writes so one binding can't exhaust the
    // shared per-project Sheets write quota.
    outboundEnabled: bool(env.GOOGLE_SHEETS_OUTBOUND_ENABLED, true),
    maxPushRowsPerTick: intEnv(env.GOOGLE_SHEETS_MAX_PUSH_ROWS_PER_TICK, 200, 1),
  },

  // Cloudflare Turnstile — spam protection for the PUBLIC website-form submit (Day 113). siteKey is
  // public (rendered into the embed snippet); secret is server-only (siteverify). When the secret is
  // UNSET, Turnstile is SKIPPED so dev/internal forms still work — set both in prod to gate bot spam.
  turnstile: {
    siteKey: env.TURNSTILE_SITE_KEY || null,
    secret: env.TURNSTILE_SECRET || null,
  },
};

// Returns a list of missing critical settings (empty = OK).
function missingCritical() {
  const missing = [];
  if (!config.db.connectionString && !config.db.host) {
    missing.push('DATABASE_URL or PGHOST');
  }
  if (!config.jwt.tenantSecret) missing.push('JWT_SECRET_TENANT or JWT_SECRET');
  // Day 106: if email is flipped to Resend in PRODUCTION but the key is missing, every transactional
  // email (OTP/verify/reset/invoice/dunning) would silently no-op — refuse to boot rather than half-run.
  if (config.isProd && config.email.provider === 'resend' && !config.email.resendApiKey) {
    missing.push('RESEND_API_KEY (required when EMAIL_PROVIDER=resend)');
  }
  return missing;
}

module.exports = {
  config,
  directDatabaseHost,
  directDatabaseUrl,
  missingCritical,
  ownerDatabaseEndpoint,
  runtimeSessionDatabaseEndpoint,
};
