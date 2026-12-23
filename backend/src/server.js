// Tracing FIRST (Day 201) — initTracing() owns the ONE OpenTelemetry provider and, when
// OTLP export is configured, initializes Sentry ITSELF (skipOpenTelemetrySetup — Sentry v8
// is OTel-based and must not register a second provider). It must run before Express/pg
// are first required so instrumentation patches cleanly. Complete no-op unless
// OTEL_EXPORTER_OTLP_ENDPOINT is set and we're not under the test suite (src/tracing.js).
const tracing = require('./tracing');
tracing.initTracing();
// Sentry next — initSentry() installs the SDK's auto-instrumentation, which must be
// set up before Express (and ideally before other requires) so HTTP/request hooks
// wrap cleanly. It is a complete no-op unless SENTRY_DSN is set and we're not under
// the test suite (see src/sentry.js) — and a no-op here when initTracing() already
// initialized it above (the `initialized` guard).
const { initSentry, Sentry, captureFatal } = require('./sentry');
initSentry();

const express = require('express');
const helmet = require('helmet');
const cors = require('cors');
const rateLimit = require('express-rate-limit');
const pinoHttp = require('pino-http');
const crypto = require('node:crypto');

const { config, missingCritical } = require('./config');
const logger = require('./logger');
const { redactUrl } = require('./logRedact');
const tenantRateLimit = require('./middleware/tenantRateLimit');

const healthRoutes = require('./routes/health');
const authRoutes = require('./routes/auth');
const ssoRoutes = require('./routes/sso');
const ssoConfigRoutes = require('./routes/ssoConfig');
const scimConfigRoutes = require('./routes/scimConfig'); // Day 182 — SCIM admin config
const scimRoutes = require('./routes/scim'); // Day 182 — SCIM 2.0 public provisioning endpoints
const tenantDocumentRoutes = require('./routes/tenantDocuments'); // Day 189 — per-tenant custom DPA / contract addenda
const platformTenantRoutes = require('./routes/platformTenants'); // Day 188 — platform tenant entitlements
const whiteLabelRoutes = require('./routes/whiteLabel'); // Day 186 — white-label config (admin)
const whiteLabel = require('./services/whiteLabel'); // Day 186 — dynamic-CORS active-domain resolver
const platformAuthRoutes = require('./routes/platformAuth');
const fcmRoutes = require('./routes/fcm');
const mobileDeviceRoutes = require('./routes/mobileDevices');
const customerRoutes = require('./routes/customers');
const customFieldRoutes = require('./routes/customFields');
const taskRoutes = require('./routes/tasks');
const callRoutes = require('./routes/calls');
const notificationRoutes = require('./routes/notifications');
const importRoutes = require('./routes/imports');
const dashboardRoutes = require('./routes/dashboard');
const reportRoutes = require('./routes/reports');
const reportScheduleRoutes = require('./routes/reportSchedules');
const savedReportRoutes = require('./routes/savedReports');
const securityRoutes = require('./routes/security');
const { adminRouter: embedAdminRouter, publicRouter: embedPublicRouter } = require('./routes/embed');
const branchRoutes = require('./routes/branches');
const userRoutes = require('./routes/users');
const userDocumentRoutes = require('./routes/userDocuments'); // HRMS Phase 1 (Day 3) — employee documents + per-employee leave reads
const geocodeRoutes = require('./routes/geocode');
const settingsRoutes = require('./routes/settings');
const departmentRoutes = require('./routes/departments');
const designationRoutes = require('./routes/designations');
const payrollGroupRoutes = require('./routes/payrollGroups'); // HRMS Phase 3 (Day 2) — payroll group templates (config storage)
const payrollRunRoutes = require('./routes/payrollRuns'); // HRMS Phase 3 (Day 5) — payroll run engine (create/recompute/finalize/pay)
const payslipRoutes = require('./routes/payslips'); // HRMS Phase 3 (Day 8) — payslip PDF generate + self-service / admin distribution
const fnfRoutes = require('./routes/fnf'); // HRMS Phase 4 (Day 8 · ⚠ MONEY) — Full-&-Final exit settlements
const assetRoutes = require('./routes/assets');
const assetTypeRoutes = require('./routes/assetTypes');
const assetAssignmentRoutes = require('./routes/assetAssignments');
const assetRequestRoutes = require('./routes/assetRequests');
const assetRecoveryRoutes = require('./routes/assetRecoveries');
const assetAttachmentRoutes = require('./routes/assetAttachments');
const assetImportRoutes = require('./routes/assetImports');
const assetLabelRoutes = require('./routes/assetLabels');
const loansRoutes = require('./routes/loans'); // HRMS Phase 4 (Day 7 · ⚠ MONEY) — employee loans/advances CRUD
const arrearsRoutes = require('./routes/arrears'); // HRMS Phase 4 (Day 7 · ⚠ MONEY) — employee arrears (back-pay) CRUD
const shiftRoutes = require('./routes/shifts');
const uploadRoutes = require('./routes/uploads');
const billingRoutes = require('./routes/billing');
const unsubscribeRoutes = require('./routes/unsubscribe');
const onboardingRoutes = require('./routes/onboarding');
const attendanceRoutes = require('./routes/attendance');
const attendancePermissionRoutes = require('./routes/attendancePermissions'); // HRMS Phase 4 (Day 1) — per-employee attendance permissions matrix
const leaveRoutes = require('./routes/leave');
const movementRoutes = require('./routes/movement'); // GPStacking — out-of-branch movement tracking (request→approve; Phase 1)
const leaveTypeRoutes = require('./routes/leaveTypes'); // Leave Policy — tenant leave-type CRUD (G8/A8)
const holidayRoutes = require('./routes/holidays');
const webhookRoutes = require('./routes/webhooks');
const metaWebhookRoutes = require('./routes/metaWebhooks');
const metaComplianceCallbackRoutes = require('./routes/metaComplianceCallbacks');
const socialRoutes = require('./routes/social');
const googleSheetsRoutes = require('./routes/googleSheets');
const { adminRouter: leadFormAdminRoutes, publicRouter: leadFormPublicRoutes } = require('./routes/leadForms');
const { adminRouter: leadWebhookAdminRoutes, publicRouter: leadWebhookPublicRoutes } = require('./routes/leadWebhooks');
const emailSuppressionRoutes = require('./routes/emailSuppression');
const whatsappTemplateRoutes = require('./routes/whatsappTemplates');
const aiAgentRoutes = require('./routes/aiAgents'); // 22-Aug-2026 — AI agents (BYO-LLM chatbots)
const whatsappBroadcastRoutes = require('./routes/whatsappBroadcasts');
const messageRoutes = require('./routes/messages');
const leadConversionRoutes = require('./routes/leadConversions'); // Conversion Details of a Won lead
const incentiveRoutes = require('./routes/incentives'); // CRM incentive + Conversion report CSV
const crmPerformanceRoutes = require('./routes/crmPerformance'); // leaderboard, daily report, per-CRM dashboard
const erpRoutes = require('./routes/erp'); // ERP link: mirrored showroom bills + the admin's decisions
const callingRoutes = require('./routes/calling'); // CRM-Lite calling list, duties and report
const eventsRoutes = require('./routes/events');
const automationRoutes = require('./routes/automations'); // Day 123 — workflow automation rule CRUD
// Day 131/136 — outbound tenant webhooks: subscription CRUD + delivery ledger (admin-tier).
const { subscriptionsRouter: webhookSubscriptionRoutes, deliveriesRouter: webhookDeliveryRoutes } = require('./routes/tenantWebhooks');
const auditLogRoutes = require('./routes/auditLog'); // Day 139 — tenant audit log (admin-tier)
const dpdpRequestRoutes = require('./routes/dpdpRequests'); // Day 141 — DPDP data subject request (DSR) register
const parentalConsentRoutes = require('./routes/parentalConsent'); // Day 143 — children's consent (parental OTP)
const dpdpExportRoutes = require('./routes/dpdpExport'); // Day 146 — tenant data export (DPDP §11)
const dpaRoutes = require('./routes/dpa'); // Day 149 — DPA v2 acceptance / re-sign status
const { apiVersion } = require('./middleware/apiVersion'); // Day 138 — Anvatrix-Api-Version negotiation
const realtime = require('./services/realtime');
const reminderSweeper = require('./jobs/reminderSweeper');
const slaSweeper = require('./jobs/slaSweeper');
const reportScheduleSweeper = require('./jobs/reportScheduleSweeper');
const leadScoringSweeper = require('./jobs/leadScoringSweeper'); // D166 — rule-based lead scoring
const importCleanupSweeper = require('./jobs/importCleanupSweeper');
const followupDigestSweeper = require('./jobs/followupDigestSweeper'); // morning "Today's follow-ups" list
const erpSyncSweeper = require('./jobs/erpSyncSweeper'); // ERP link: bills every 10 min, calling list daily
const callRecordingCleanupSweeper = require('./jobs/callRecordingCleanupSweeper');
const callRecordingExpirySweeper = require('./jobs/callRecordingExpirySweeper');
const callLogRetentionSweeper = require('./jobs/callLogRetentionSweeper');
const tenantAuditRetentionSweeper = require('./jobs/tenantAuditRetentionSweeper'); // D-357 — audit-log partitions + 400-day window
const callHealthAlertSweeper = require('./jobs/callHealthAlertSweeper');
const dunningSweeper = require('./jobs/dunningSweeper');
const attendanceReminderSweeper = require('./jobs/attendanceReminderSweeper');
const leaveAccrualSweeper = require('./jobs/leaveAccrualSweeper');
const minWageRefreshSweeper = require('./jobs/minWageRefreshSweeper'); // Day 154 — quarterly min-wage refresh
const onboardingDripSweeper = require('./jobs/onboardingDripSweeper');
const staleAttendanceSweeper = require('./jobs/staleAttendanceSweeper');
const movementWatcherSweeper = require('./jobs/movementWatcherSweeper'); // GPStacking Phase 4 — movement force-complete/offline/purge
const monthEndOverageSweeper = require('./jobs/monthEndOverageSweeper');
const waBroadcastSweeper = require('./jobs/waBroadcastSweeper');
const leadgenSweeper = require('./jobs/leadgenSweeper');
const socialEventSweeper = require('./jobs/socialEventSweeper');
const metaWebhookSpoolSweeper = require('./jobs/metaWebhookSpoolSweeper');
const metaSubscriptionRepairSweeper = require('./jobs/metaSubscriptionRepairSweeper');
const googleSheetsSyncSweeper = require('./jobs/googleSheetsSyncSweeper');
// Day 122 — time-trigger cron: per-minute birthday/anniversary scan that EMITS domain events.
// DISABLED by default until Day 123's rule matcher lands (see config.timeTriggers.sweeperEnabled).
const timeTriggerSweeper = require('./jobs/timeTriggerSweeper');
// Day 121 — workflow automation dispatcher: drains the domain-event ledger (catch-up
// sweep) AND owns the dedicated bus LISTEN connection (services/eventBus.js) for low-
// latency wake. Started in start() only, so test requires never open a LISTEN socket.
const automationDispatcher = require('./jobs/automationDispatcher');
// Day 132-134 — outbound tenant webhooks dispatcher: fans subscribed domain events out to
// webhook_deliveries then POSTs each (signed, with exponential-backoff retry). Interval-only.
const webhookDispatcher = require('./jobs/webhookDispatcher');
// Day 146 — tenant data export sweeper: drains pending exports → encrypted ZIP → R2 → emailed link.
const tenantExportSweeper = require('./jobs/tenantExportSweeper');
// Day 147 — right-to-erasure sweeper: hard-deletes customers for approved erasure DSRs + audits it.
const erasureSweeper = require('./jobs/erasureSweeper');
const aiReplySweeper = require('./jobs/aiReplySweeper'); // 22-Aug-2026 — AI agents reply queue
require('./services/aiSocialReply'); // registers the Facebook / Instagram DM runtime with the reply queue

// Fail fast if a critical setting is missing — better a loud boot crash than a
// half-working server that 500s on the first DB or auth call.
const missing = missingCritical();
if (missing.length > 0) {
  logger.error({ missing }, '[boot] missing critical configuration — refusing to start');
  process.exit(1);
}

const app = express();

// Trust the first proxy hop (hosting load balancer) so req.ip and rate limiting
// see the real client address.
app.set('trust proxy', 1);
app.disable('x-powered-by');
// Disable ETags. The Flutter web client (dio) treats a 304 Not Modified as an ERROR
// (its default validateStatus accepts only 200–299), so a browser-revalidated GET that
// the server answers 304 surfaces in-app as "could not load". Always return 200 + the
// full body instead — the bandwidth saved by ETags is negligible for this JSON API.
app.set('etag', false);

// Per-request CSP nonce so the server-rendered auth pages (verify / reset) can run their
// ONE inline <script> (the show/hide toggle + the submit fetch) under helmet's strict CSP.
// helmet's default `script-src 'self'` blocks inline scripts outright — which silently broke
// those pages (Show did nothing; the form fell back to a native GET that dropped the token).
app.use((req, res, next) => {
  res.locals.cspNonce = crypto.randomBytes(16).toString('base64');
  next();
});
app.use(
  helmet({
    contentSecurityPolicy: {
      useDefaults: true,
      directives: {
        'script-src': ["'self'", (req, res) => `'nonce-${res.locals.cspNonce}'`],
      },
    },
  })
);
// PUBLIC website-form submit (Day 113) — mounted BEFORE the fail-closed global cors() because the
// embed runs on the tenant's OWN (arbitrary) origin. It carries its OWN permissive CORS (origin:'*',
// no credentials — it never reads cookies/JWT), its own body parser, and a strict per-IP rate limit.
// Placing it here lets it answer the CORS preflight the global allowlist would otherwise reject.
app.use('/v1/public/lead-forms', leadFormPublicRoutes);
// PUBLIC inbound lead webhook (Day 118) — same rationale: an external sender (Zapier/landing page)
// posts from an arbitrary origin. Carries its OWN origin:'*' CORS + body parser WITH rawBody capture
// (for HMAC) + per-IP/per-key rate limits. Mounted before the fail-closed global cors().
app.use('/v1/public/lead-webhooks', leadWebhookPublicRoutes);
// PUBLIC SCIM 2.0 provisioning (Day 182) — the tenant's IdP (Azure AD / Okta) calls these with a
// per-tenant BEARER token, from Microsoft/Okta cloud IPs (an arbitrary, non-browser origin). Mounted
// before the fail-closed global cors() like the other machine-called routers. It resolves the tenant
// from the bearer token itself (no session), carries its own per-token rate limiter + SCIM error
// envelope, and does every DB op on adminPool scoped MANUALLY to the resolved tenant.
app.use('/scim/v2', scimRoutes);

// CORS: an explicit allowlist in prod. The empty-list fallback is fail-CLOSED in production
// (origin:false → deny) so a forgotten CORS_ORIGINS can't dark-launch a wildcard that reflects ANY
// origin with credentials (a cross-origin PII leak). Dev/test stay permissive (origin:true) — the
// test suite + flutter-web dev never set CORS_ORIGINS. Guard on isProd, NOT isTest.
//
// Day 186 (white-label custom domains): the static CORS_ORIGINS list is joined by a DYNAMIC check —
// an Origin that is a tenant's ACTIVE white-label custom domain is also allowed. whiteLabel resolves
// it against a 60s-cached set of active domains and FAILS CLOSED (serves last-good, never widens on a
// DB error). No-origin requests (server-to-server, curl) pass through as before (cb(null, true)).
app.use(
  cors({
    origin(origin, cb) {
      if (!origin) return cb(null, true); // non-browser / same-origin
      if (config.corsOrigins.length > 0 && config.corsOrigins.includes(origin)) return cb(null, true);
      if (config.corsOrigins.length === 0 && !config.isProd) return cb(null, true); // dev/test permissive
      // Fall through to the dynamic white-label domain check (async).
      whiteLabel.isActiveCustomOrigin(origin)
        .then((ok) => cb(null, ok))
        .catch(() => cb(null, false)); // fail closed
    },
    credentials: true,
  })
);
if (config.isProd && config.corsOrigins.length === 0) {
  logger.error(
    '[boot] CORS_ORIGINS is UNSET in production — all browser cross-origin requests will be DENIED. ' +
    'Set CORS_ORIGINS=https://crm.anvatrix.org,https://admin.anvatrix.org'
  );
}
// Day 202 — config.js falls platformSecret back to the TENANT secret when JWT_SECRET_PLATFORM is
// unset, which would let anything holding JWT_SECRET forge platform-staff tokens. Surface it loudly
// (not fatal — /platform is unused until the owner starts using platform staff auth in prod).
if (config.isProd && !process.env.JWT_SECRET_PLATFORM) {
  logger.warn(
    '[boot] JWT_SECRET_PLATFORM is UNSET — platform tokens are signed with the TENANT secret. ' +
    'Set a DISTINCT JWT_SECRET_PLATFORM before using any /platform endpoint in production.'
  );
}
// Capture the RAW body buffer (req.rawBody) so the Razorpay webhook can HMAC-verify the
// exact bytes it received — JSON.parse re-serialization would not match the signature.
// HMAC-check the exact Meta callback body before the global JSON parser. Only
// POST /v1/webhooks/meta matches; compliance callback subpaths continue below.
app.post('/v1/webhooks/meta', metaWebhookRoutes.hmacJsonGate);
app.use(express.json({ limit: '1mb', verify: (req, _res, buf) => { req.rawBody = buf; } }));
app.use(express.urlencoded({ extended: false, limit: '1mb' }));
app.use(
  pinoHttp({
    logger,
    // The embed token (Day 179) rides in the URL PATH — redact it so it never lands in access logs.
    serializers: {
      req(req) {
        return {
          id: req.id,
          method: req.method,
          url: redactUrl(req.url),
          remoteAddress: req.socket && req.socket.remoteAddress,
        };
      },
    },
  })
);

// A coarse anti-DDoS FLOOR keyed on IP. The per-tenant limiter (mounted on /v1 below) does the
// fair, plan-stamped throttling; this only catches an egregious single-IP flood. Raised from the
// old 300/15min — which a 30-50 person branch behind ONE office NAT IP exhausted in ~5 min, false-
// 429ing legit users at the 9am punch spike — to a per-minute ceiling well above any real office.
app.use(
  rateLimit({
    windowMs: 60 * 1000,
    max: 3000,
    standardHeaders: true,
    legacyHeaders: false,
    // Day-45 load test ONLY: bypass when LOAD_TEST=1 so a single-machine generator isn't
    // 429-floored (the harness reports 429s itself). NOT tied to isTest; prod is unaffected.
    // Day 106: also skip /v1/webhooks/* — providers (Resend/Meta) deliver from a SHARED pool of
    // egress IPs, so a bounce burst or retry storm from one Resend IP could blow this per-IP floor
    // and 429 legit events → Resend reads 429 as failure → retries → self-amplifying loss. The
    // webhooks are signature-verified, so the IP floor isn't their abuse control.
    skip: (req) => process.env.LOAD_TEST === '1' || req.path.startsWith('/v1/webhooks/'),
  })
);

// Per-tenant rate limiter (Day 67) — the fair, plan-stamped throttle for the whole /v1 API.
// Mounted AFTER the global IP floor above and BEFORE the first /v1/* router so it wraps every
// versioned route. It soft-decodes the Bearer token itself (there is no blanket auth on /v1 —
// each router declares its own authRequired), self-skips the public /v1/unsubscribe + any
// unauth request, and bypasses entirely under the test suite. Fail-open: never 429s on error.
app.use('/v1', tenantRateLimit);

// Per-tenant error/trace attribution happens in middleware/auth.js the moment req.auth
// is assigned (sentry.js tagRequestIdentity — Day 201). The old /v1-mounted sentryTags
// middleware ran BEFORE every router's per-route authRequired, so req.auth was ALWAYS
// undefined here and it never tagged anything — removed.

// Day 138 — API version negotiation. Resolves req.apiVersion from the Anvatrix-Api-Version header
// (absent → latest; unpublished → 400). Mounted after the public lead routers above (which fully
// handle + end their requests, so they're never version-gated) and before the authed /v1 routers.
app.use('/v1', apiVersion);

// Root liveness (kept trivial so uptime checks never touch the DB).
app.get('/', (req, res) => {
  res.json({ ok: true, service: 'anvatrix-backend', env: config.nodeEnv });
});

app.use('/health', healthRoutes);
app.use('/auth/sso', ssoRoutes); // Day 181 — SAML SSO (mounted BEFORE /auth so /auth/sso/* wins)
app.use('/auth', authRoutes);
app.use('/platform/auth', platformAuthRoutes);
app.use('/platform/tenants', platformTenantRoutes); // Day 188 — platform-staff per-tenant rate override
app.use('/fcm', fcmRoutes);

// CRM resource API is versioned (/v1) per blueprint §7.12.1; auth/infra above stay unversioned.
app.use('/v1/customers', customerRoutes);
app.use('/v1/customers', messageRoutes); // POST /:id/messages — gated WhatsApp send (§7.6 Day 74)
app.use('/v1/customers', leadConversionRoutes); // GET/POST /:id/conversions — the bill of a Won lead
app.use('/v1/incentives', incentiveRoutes); // monthly CRM incentive, its rules, Conversion report CSV
app.use('/v1/crm-performance', crmPerformanceRoutes); // leaderboard, daily report, one CRM user's dashboard
app.use('/v1/erp', erpRoutes); // ERP bills: status, list, credit / remove / hand back, sync now
app.use('/v1/calling', callingRoutes); // CRM-Lite: thank-you / birthday-anniversary / kitty calls
app.use('/v1/events', eventsRoutes); // SSE real-time change stream (services/realtime.js)
app.use('/v1/automations', automationRoutes); // Day 123 — workflow automation rules (admin-tier)
app.use('/v1/custom-fields', customFieldRoutes);
app.use('/v1/tasks', taskRoutes);
app.use('/v1/calls', callRoutes);
app.use('/v2/calls', callRoutes.v2Router);
app.use('/v1/mobile/devices', mobileDeviceRoutes);
app.use('/v1/notifications', notificationRoutes);
app.use('/v1/imports', importRoutes);
app.use('/v1/dashboard', dashboardRoutes);
app.use('/v1/reports', reportRoutes); // Day 119 — source-performance analytics + HRMS Phase-4 Day-6 /hr/* reports
app.use('/v1/report-schedules', reportScheduleRoutes); // Day 177 — scheduled report email CRUD (admin)
app.use('/v1/saved-reports', savedReportRoutes); // Day 176 — custom saved lead reports (admin)
app.use('/v1/security', securityRoutes); // Day 183/184 — per-tenant IP allowlist + session timeout (admin)
app.use('/v1/sso-config', ssoConfigRoutes); // Day 181 — SAML SSO config (admin)
app.use('/v1/scim-config', scimConfigRoutes); // Day 182 — SCIM provisioning config (admin)
app.use('/v1/tenant-documents', tenantDocumentRoutes); // Day 189 — per-tenant custom DPA / contract addenda (admin)
app.use('/v1/white-label', whiteLabelRoutes); // Day 186 — white-label config: brand color + custom domain (admin, Enterprise-gated write)
app.use('/v1/embed-tokens', embedAdminRouter); // Day 179 — embed token CRUD (admin)
app.use('/v1/embed', embedPublicRouter); // Day 179 — PUBLIC un-authed read-only aggregate embed (no PII)
app.use('/v1/branches', branchRoutes);
app.use('/v1/users', userRoutes);
// HRMS Phase 1 (Day 3) — employee KYC documents (presign/list/delete) + per-employee leave reads,
// mounted so paths resolve to /v1/users/:id/documents etc. Mounted AFTER userRoutes; no collision
// because users.js matches only /:id exactly (not /:id/documents), so the child paths fall through here.
app.use('/v1/users', userDocumentRoutes);
app.use('/v1/geocode', geocodeRoutes);
app.use('/v1/settings', settingsRoutes);
// Day 111 — social channel connections (Connect Facebook page). Admin-tier; the router declares
// its own authRequired + requireRole, same as settings.
// Day 116 — Google Sheets lead sync (Connect Google + bind a sheet). Admin-tier; the router declares
// its own authRequired + requireRole. Its PUBLIC OAuth callback carries its own tight rate limiter.
// Mounted BEFORE /v1/social (more-specific path first).
app.use('/v1/social/google', googleSheetsRoutes);
app.use('/v1/social', socialRoutes);
app.use('/v1/lead-forms', leadFormAdminRoutes);
app.use('/v1/lead-webhooks', leadWebhookAdminRoutes);
// Day 131/136 — outbound tenant webhooks: subscription CRUD + delivery ledger (admin-tier).
app.use('/v1/webhook-subscriptions', webhookSubscriptionRoutes);
app.use('/v1/webhook-deliveries', webhookDeliveryRoutes);
// Day 139 — tenant audit log over the domain-event ledger (admin-tier, filterable, CSV export).
app.use('/v1/audit-log', auditLogRoutes);
// Day 141 — DPDP Data Subject Request (DSR) register: access/correction/erasure intake (admin-tier).
app.use('/v1/dpdp/dsr', dpdpRequestRoutes);
// Day 143 — children's consent: parental email-OTP verification for edu-tech leads (DPDP §9).
app.use('/v1/dpdp/parental-consent', parentalConsentRoutes);
// Day 146 — tenant data export: queue + status (admin-tier); the sweeper builds the encrypted ZIP.
app.use('/v1/dpdp/export', dpdpExportRoutes);
// Day 149 — Data Processing Agreement acceptance / re-sign status.
app.use('/v1/dpdp/dpa', dpaRoutes);
app.use('/v1/departments', departmentRoutes);
app.use('/v1/designations', designationRoutes);
app.use('/v1/payroll-groups', payrollGroupRoutes); // HRMS Phase 3 (Day 2) — payroll group templates (manager read / admin write)
app.use('/v1/payroll-runs', payrollRunRoutes); // HRMS Phase 3 (Day 5) — payroll run engine (manager read / admin write)
// HRMS Phase 3 (Day 8) — payslip PDF generation + self-service / admin distribution. Mounted at /v1
// (its paths are /payroll-runs/:runId/payslips/generate, /payslips, /users/:id/payslips) AFTER
// payrollRunRoutes; no collision (payrollRuns has no /payslips suffix). Routers declare their own auth.
app.use('/v1', payslipRoutes);
app.use('/v1/fnf', fnfRoutes); // HRMS Phase 4 (Day 8) — Full-&-Final exit settlements (manager read / admin write)
// Company-defined Asset Management. Import + labels precede the `/:id` register
// router so their literal paths can never be interpreted as asset IDs.
app.use('/v1/assets/imports', assetImportRoutes);
app.use('/v1/assets', assetLabelRoutes);
app.use('/v1/assets', assetRoutes);
app.use('/v1/asset-types', assetTypeRoutes);
app.use('/v1/asset-assignments', assetAssignmentRoutes);
app.use('/v1/asset-requests', assetRequestRoutes);
app.use('/v1/asset-recoveries', assetRecoveryRoutes);
app.use('/v1/asset-attachments', assetAttachmentRoutes);
app.use('/v1/loans', loansRoutes); // HRMS Phase 4 (Day 7) — employee loans/advances CRUD (manager read / admin write)
app.use('/v1/arrears', arrearsRoutes); // HRMS Phase 4 (Day 7) — employee arrears CRUD (manager read / admin write)
app.use('/v1/shifts', shiftRoutes);
app.use('/v1/uploads', uploadRoutes);
app.use('/v1/billing', billingRoutes);
// PUBLIC + UNAUTHENTICATED (Day 66): the one-click email unsubscribe. Mailed to tenant admins and
// hit straight from email clients / the RFC-8058 List-Unsubscribe-POST header, so it carries NO
// authRequired/tenantContext and uses adminPool + a stateless HMAC. No blanket auth wraps /v1 here
// (each router declares its own per-route auth), so this mount stays public.
app.use('/v1/unsubscribe', unsubscribeRoutes);
app.use('/v1/onboarding', onboardingRoutes);
// HRMS Phase 4 (Day 1) — mount the dedicated permissions router BEFORE the catch-all attendance
// router so /v1/attendance/permissions resolves to it (Express matches mounts in order).
app.use('/v1/attendance/permissions', attendancePermissionRoutes);
app.use('/v1/attendance', attendanceRoutes);
app.use('/v1/leave/types', leaveTypeRoutes); // mounted BEFORE /v1/leave so /types never falls through
app.use('/v1/leave', leaveRoutes);
app.use('/v1/movement', movementRoutes); // GPStacking Phase 1 — out-of-branch movement request/approval
app.use('/v1/holidays', holidayRoutes);
// PUBLIC + UNAUTHENTICATED (§7.6, Day 71): BSP (WhatsApp) inbound webhooks. Like /v1/unsubscribe,
// NO authRequired/tenantContext — secured by a per-tenant HMAC over the raw body, tenant id in the
// URL path. (tenantRateLimit self-skips it: no Bearer token → no per-tenant key.)
// PUBLIC + UNAUTHENTICATED (Day 111 · shared Meta App): Facebook/Instagram events for ALL tenants
// arrive at this ONE app-level URL (no tenant id in the path) — secured by an HMAC over the raw body
// with the single META_APP_SECRET; the tenant is resolved from the payload page id. Mounted BEFORE
// the per-tenant /v1/webhooks router so /v1/webhooks/meta matches here first. (Both rate limiters
// skip it via the /v1/webhooks/ prefix.)
app.use('/v1/webhooks/meta', metaComplianceCallbackRoutes);
app.use('/v1/webhooks/meta', metaWebhookRoutes);
app.use('/v1/webhooks', webhookRoutes);
app.use('/v1/whatsapp/templates', whatsappTemplateRoutes);
app.use('/v1/ai-agents', aiAgentRoutes.router);
app.use('/v1/whatsapp/broadcasts', whatsappBroadcastRoutes);
// Day 106 — tenant-admin email suppression list (view/remove the tenant's own bounced addresses).
app.use('/v1/email-suppression', emailSuppressionRoutes);

app.use((req, res) => {
  res.status(404).json({ error: 'not_found' });
});

// Sentry error capture — mounted AFTER all routers + the 404 handler, and BEFORE the
// final JSON error middleware below, so Sentry records the exception first and then the
// user still gets the SAME JSON response. The v8 helper tolerates an uninitialized SDK
// (no DSN → safe no-op), so this is unconditional. It captures 5xx-class errors; the
// final middleware decides the actual status/body unchanged.
Sentry.setupExpressErrorHandler(app);

// eslint-disable-next-line no-unused-vars
app.use((err, req, res, next) => {
  const status = err.status || err.statusCode || 500;
  // Map common body-parser failures to clear client-error codes (not an opaque 'error').
  const code =
    err.type === 'entity.parse.failed' ? 'invalid_json' :
    err.type === 'entity.too.large' ? 'payload_too_large' :
    status === 500 ? 'internal_error' :
    err.code || 'error';
  // 5xx = our bug → log loud with stack; 4xx = client's fault → log quietly, no stack spam.
  if (status >= 500) {
    (req.log || logger).error({ err: err.message, stack: err.stack }, '[error] unhandled request error');
  } else {
    (req.log || logger).warn({ err: err.message, code }, '[error] request rejected');
  }
  if (res.headersSent) return;
  const body = { error: code };
  // Day 201 — a findable correlation handle IN the 5xx body (users screenshot the in-app
  // error toast; response headers get lost, rendered bodies do not): the active trace id
  // when tracing is on, else pino-http's per-process req.id counter.
  if (status >= 500) {
    const traceId = tracing.activeTraceId();
    if (traceId) body.error_id = traceId;
    else if (req.id !== undefined && req.id !== null) body.error_id = String(req.id);
  }
  if (!config.isProd && status === 500) body.message = err.message;
  res.status(status).json(body);
});

// Boot the HTTP listener + graceful shutdown. Factored into start() so the app
// can be require()d (e.g. by test/sprint2.test.js, which app.listen(0)s on an
// ephemeral port) WITHOUT auto-binding config.port and colliding with a running
// dev server. Only `node src/server.js` (require.main === module) auto-listens.
function start() {
  const server = app.listen(config.port, () => {
    logger.info({ port: config.port, env: config.nodeEnv }, '[boot] anvatrix-backend listening');
  });

  // Keep-alive tuning — both MUST exceed a typical 60s LB/proxy idle timeout, and
  // headersTimeout MUST be > keepAliveTimeout. Node's default keepAliveTimeout (5s) is
  // shorter than the LB's, so the LB can reuse a socket the instant Node is closing it →
  // the client sees `ERR_CONNECTION_RESET` (the known web /auth/refresh race in Chrome).
  // Raising ours above the LB's eliminates the race. (Android uses fresh connections,
  // so it was never affected.)
  server.keepAliveTimeout = 65000;
  server.headersTimeout = 66000;

  // Day 17 — start the in-process task-reminder sweeper. Only here (inside start())
  // so test requires of the app never spin up a background timer.
  reminderSweeper.start();
  // Day 18 — SLA breach sweeper. Only here (inside start()) so test requires never spin a timer.
  slaSweeper.start();
  // Morning follow-up list (20-Dec-2026). Only here (inside start()) so test requires never spin a timer.
  followupDigestSweeper.start();
  // ERP link (23-Dec-2026). Starts ONLY when ERP_DATABASE_URL + ERP_TENANT_ID are set.
  erpSyncSweeper.start();
  // Day 177 — scheduled report-email sweeper. Only here (inside start()) so test requires never spin a timer.
  reportScheduleSweeper.start();
  // D166 — rule-based lead scoring sweeper (re-scores stale customers → customers.score_computed).
  leadScoringSweeper.start();
  // Day 24+ — purge old import files from R2 (lead data is already in Postgres).
  importCleanupSweeper.start();
  // Day 92 — reap call_recordings stranded in 'pending' past 24h (upload-url→confirm
  // handshake abandoned on battery-restricted OEMs) + detach the dangling recording_id.
  callRecordingCleanupSweeper.start();
  // Day 97 — soft-delete confirmed recordings past their retention window (default 180d) +
  // remove R2 bytes. DISABLED unless RECORDING_EXPIRY_ENABLED=true (deliberate cutover).
  callRecordingExpirySweeper.start();
  // Rolling call-history retention — hard-delete call_logs past the window (default 180d) so old
  // calls drop off the report/timeline. Skips coaching-flagged + still-recorded calls; never
  // orphans R2. DISABLED unless CALL_LOG_RETENTION_ENABLED=true (deliberate, irreversible cutover).
  callLogRetentionSweeper.start();
  // 7-Sep-2026 (D-357) — tenant audit-log partition maintenance + 400-day retention. Partition
  // maintenance is ON by default (AUDIT_LOG_PARTITION_MAINTENANCE_ENABLED); the DROP half is OFF
  // It creates the partitions the coming months need and REPORTS which ones have fallen outside
  // the window. It cannot drop: the owner split the halves (D-360) and the drop function is
  // granted to no runtime role, so retention is `npm run audit:drop-expired`, run by the owner.
  tenantAuditRetentionSweeper.start();
  // Android call metadata health: 60m degraded state, 2h employee alert,
  // 24h same-branch manager escalation, and one recovery per alerted audience.
  callHealthAlertSweeper.start();
  // Day 35 — dunning sweeper: T+3/T+7 emails + expire after the 14-day grace.
  dunningSweeper.start();
  // Day 55 — attendance punch reminders (in-process, branch-local timezone).
  attendanceReminderSweeper.start();
  // Day 61 — monthly leave accrual (in-process, anchor-branch-local, 1st @ >=02:00).
  leaveAccrualSweeper.start();
  // Day 154 — quarterly state minimum-wage refresh (1st of a quarter @ >=02:00 IST, idempotent).
  minWageRefreshSweeper.start();
  // Day 66 — onboarding lifecycle-email drip (welcome→check_in→feature_highlight).
  onboardingDripSweeper.start();
  // v1.1-D5 — auto-close forgotten-punch-out rows (open past 18h) to 'absent'.
  staleAttendanceSweeper.start();
  // GPStacking Phase 4 — movement watcher (parent-close force-complete / offline alerts / points purge).
  movementWatcherSweeper.start();
  // Day 77 — month-end WhatsApp overage → PENDING invoices (1st @ >=02:00 IST, no auto-charge).
  monthEndOverageSweeper.start();
  // WhatsApp bulk-send queue (V1) — selected contacts, approved templates, paced one-by-one.
  waBroadcastSweeper.start();
  // Day 111 — Facebook Lead Ads leadgen → customer (drains ai_inbound_jobs out-of-band).
  leadgenSweeper.start();
  // Facebook/Instagram messages, comments, reactions, mentions, and story replies.
  socialEventSweeper.start();
  // Valid-HMAC Meta batches above the inline cap: encrypted spool -> bounded durable enqueues.
  metaWebhookSpoolSweeper.start();
  // Periodic provider read-back + self-heal for Page/Instagram subscriptions.
  metaSubscriptionRepairSweeper.start();
  // Day 116 — Google Sheets lead sync (polls sheet_sync_bindings; Sheets has NO row webhook).
  googleSheetsSyncSweeper.start();
  // Day 122 — time-trigger cron (birthday/anniversary → domain events). No-op unless enabled.
  timeTriggerSweeper.start();
  // Real-time SSE backbone — open the dedicated LISTEN connection so emit()s fan out to clients.
  realtime.startListener();
  // Day 121 — workflow automation: open the domain-event bus LISTEN connection + start the
  // catch-up dispatcher so domain events are consumed (Day-121 consumer is a no-op observer).
  automationDispatcher.start();
  // Day 132-134 — outbound tenant webhooks: fan subscribed domain events out + deliver (signed,
  // retried). Interval-only (no LISTEN); started after the automation dispatcher.
  webhookDispatcher.start();
  // Day 146 — tenant data export: drain pending exports → encrypted ZIP → R2 → emailed link.
  tenantExportSweeper.start();
  // Day 147 — right-to-erasure: hard-delete customers for approved erasure DSRs + audit-log it.
  erasureSweeper.start();
  aiReplySweeper.start();

  // Graceful shutdown — stop accepting connections, then drain the PG pool.
  async function shutdown(signal) {
    logger.info({ signal }, '[shutdown] closing server');
    server.close(async () => {
      try {
        // Stop the sweeper FIRST and AWAIT any in-flight tick so no processOne()
        // connect() runs against a closing pool (stop() drains the active tick).
        await reminderSweeper.stop();
        await slaSweeper.stop();
        await followupDigestSweeper.stop();
        await erpSyncSweeper.stop();
        await reportScheduleSweeper.stop();
        await leadScoringSweeper.stop();
        await importCleanupSweeper.stop();
        await callRecordingCleanupSweeper.stop();
        await callRecordingExpirySweeper.stop();
        await callLogRetentionSweeper.stop();
        await tenantAuditRetentionSweeper.stop();
        await callHealthAlertSweeper.stop();
        await dunningSweeper.stop();
        await attendanceReminderSweeper.stop();
        await leaveAccrualSweeper.stop();
        await minWageRefreshSweeper.stop();
        await onboardingDripSweeper.stop();
        await staleAttendanceSweeper.stop();
        await movementWatcherSweeper.stop();
        await monthEndOverageSweeper.stop();
        await waBroadcastSweeper.stop();
        // Stop the upstream overflow drain before its downstream queue consumers.
        await metaWebhookSpoolSweeper.stop();
        await metaSubscriptionRepairSweeper.stop();
        await leadgenSweeper.stop();
        await socialEventSweeper.stop();
        await googleSheetsSyncSweeper.stop();
        // Stop the time-trigger producer BEFORE the dispatcher consumer (no in-flight emit races
        // a closing pool, and the producer never feeds a stopped consumer).
        await timeTriggerSweeper.stop();
        await realtime.stopListener();
        // Stop the automation dispatcher (clears its interval, closes the bus LISTEN
        // connection, AND awaits any in-flight tick) before the pools drain.
        await automationDispatcher.stop();
        // Stop the outbound webhook dispatcher (clears its interval + awaits any in-flight tick).
        await webhookDispatcher.stop();
        // Stop the tenant data export sweeper (clears its interval + awaits any in-flight tick).
        await tenantExportSweeper.stop();
        // Stop the right-to-erasure sweeper (clears its interval + awaits any in-flight tick).
        await erasureSweeper.stop();
        await aiReplySweeper.stop();
        // Drain all long-lived pools (app, admin, and direct Meta-session)
        // AND flush the tracing provider IN PARALLEL — the OTLP exporter has a 3s deadline,
        // and running it serially after the pool drain could blow PM2's 10s kill window
        // during an OTLP-backend blip (Day 201).
        const { pool, adminPool, metaSessionPool } = require('./db');
        await Promise.allSettled([
          pool.end(),
          adminPool.end(),
          metaSessionPool.end(),
          tracing.shutdown(),
        ]);
      } catch (e) {
        logger.warn({ err: e.message }, '[shutdown] pool close failed');
      }
      process.exit(0);
    });
    // Hard exit if connections don't drain in time.
    setTimeout(() => process.exit(1), 10000).unref();
  }

  process.on('SIGTERM', () => shutdown('SIGTERM'));
  process.on('SIGINT', () => shutdown('SIGINT'));

  // Process-level crash safety nets. Registered HERE (inside start()) — like the signal
  // handlers above — so a test `require('./server')` never installs a handler that would
  // process.exit() out from under the test runner.
  //
  // uncaughtException = the process is in an undefined state → capture, flush Sentry,
  // then exit(1) so the supervisor restarts a clean process (Node's documented guidance).
  process.on('uncaughtException', (err) => {
    captureFatal(err);
    logger.fatal({ err: err.message, stack: err.stack }, '[fatal] uncaughtException — exiting');
    // Flush buffered Sentry events (2s budget) AND the tracing provider (its exporter has
    // a 3s deadline) in parallel, then exit regardless of outcome — both are bounded, so
    // the supervisor restart is never held hostage by an unreachable backend.
    Promise.allSettled([Sentry.close(2000), tracing.shutdown()]).finally(() => process.exit(1));
  });
  // unhandledRejection = a promise rejected with no catch. Capture + log loud, but do NOT
  // exit — Node does not consider the process corrupted, and a hard exit here would be a
  // self-inflicted outage on a stray rejection. Surface it so it gets fixed.
  process.on('unhandledRejection', (reason) => {
    captureFatal(reason instanceof Error ? reason : new Error(String(reason)));
    logger.error(
      { err: reason && reason.message ? reason.message : String(reason) },
      '[fatal] unhandledRejection'
    );
  });

  return server;
}

if (require.main === module) start();

module.exports = app;
module.exports.start = start;
