const crypto = require('crypto');
const nodemailer = require('nodemailer');
const { Resend } = require('resend');
const { config } = require('./config');
const logger = require('./logger');
const r2 = require('./services/r2');
const suppression = require('./services/emailSuppression');

// Transporter is only created if SMTP is configured. When it isn't, sends are
// skipped (and logged) instead of crashing — handy in early dev.
let transporter = null;
if (config.smtp.enabled) {
  transporter = nodemailer.createTransport({
    host: config.smtp.host,
    port: config.smtp.port,
    secure: config.smtp.secure,
    auth: { user: config.smtp.user, pass: config.smtp.password },
    // Fail fast when the SMTP host is unreachable instead of nodemailer's multi-second
    // default hang — a slow/blocked SMTP must not make /auth/otp/send block ~22s then 500.
    connectionTimeout: 10000,
    greetingTimeout: 10000,
    socketTimeout: 15000,
  });
}

// Resend HTTP transport (Day 106). Built ONLY when EMAIL_PROVIDER=resend + a key is set AND not under
// the test suite — config.email.enabled bakes in `!isTest` FIRST, so a stray RESEND_API_KEY in CI can
// never make the suite hit the live API. require('resend') is safe at module load (no network on
// import); only the client construction is gated. SMTP stays initialised in parallel for a one-env-var
// rollback (EMAIL_PROVIDER=smtp). When neither transport is active, send() is a logged no-op as before.
let resendClient = null;
if (config.email.enabled) {
  resendClient = new Resend(config.email.resendApiKey);
}

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])
  );
}

// Single sending identity (admin@anvatrix.org) for BOTH transports — the owner runs one mailbox
// (owner's Day-106 choice). Resend verifies the anvatrix.org domain; the From stays the exact same
// address the SMTP path used, so replies still land in the admin inbox and nothing visible changes.
function from() {
  const name = config.email.fromName || config.smtp.fromName;
  const addr = config.email.fromEmail || config.smtp.fromEmail;
  return `"${name}" <${addr}>`;
}

// Optional per-tenant branding header (Day 66 T3). The logo is re-validated against OUR R2 public
// base (escapeHtml alone does NOT neutralise a javascript:/data: URL attribute, and a migration/
// admin could write a bad logo_url that bypassed the PATCH-time guard) → fall back to no logo on a
// mismatch. ALWAYS render an escaped text brand line too: Gmail/Outlook block remote images by
// default, so the sender name must read even with the logo suppressed. No branding → '' (the plain
// Anvatrix shell — the pre-tenant OTP/verify path must never block on a logo lookup).
function brandHeader({ tenantName, logoUrl } = {}) {
  const safeLogo = logoUrl && r2.isOwnPublicUrl(logoUrl) ? logoUrl : null;
  const name = tenantName ? escapeHtml(tenantName) : '';
  if (!safeLogo && !name) return '';
  const img = safeLogo
    ? `<img src="${safeLogo}" alt="${name}" height="34" style="max-height:34px;border:0;display:block;margin-bottom:6px">`
    : '';
  const txt = name ? `<div style="font-size:13px;font-weight:700;color:#57636C">${name}</div>` : '';
  return `<div style="margin:0 0 20px;padding-bottom:16px;border-bottom:1px solid #E0E3E7">${img}${txt}</div>`;
}

// `opts` (all optional): { tenantName, logoUrl } → the per-tenant header; { unsubscribeUrl } → a
// VISIBLE marketing unsubscribe footer (passed ONLY by the marketing senders, never transactional).
function wrapper(innerHtml, opts = {}) {
  const unsub = opts.unsubscribeUrl
    ? `<p style="text-align:center;color:#57636C;font-size:12px;margin-top:8px">
         You're getting Anvatrix onboarding tips. <a href="${opts.unsubscribeUrl}" style="color:#57636C">Unsubscribe</a>
       </p>`
    : '';
  return `<!doctype html><html><body style="margin:0;background:#F1F4F8;font-family:Inter,Arial,sans-serif;color:#14181B">
    <div style="max-width:560px;margin:0 auto;padding:24px">
      <div style="background:#fff;border-radius:16px;padding:32px;box-shadow:0 8px 24px rgba(0,0,0,.04)">
        ${brandHeader(opts)}
        ${innerHtml}
      </div>
      <p style="text-align:center;color:#57636C;font-size:12px;margin-top:16px">
        &copy; ${new Date().getFullYear()} Anvatrix AI CRM
      </p>
      ${unsub}
    </div>
  </body></html>`;
}

// Reserved, never-deliverable address domains (RFC 2606 / RFC 6761). Test fixtures and seed
// tenants use these (e.g. `@zz13test.invalid`, `@example.com`), so a live sweeper that picks up
// leftover test data must NEVER actually mail them — every such send bounces to our own
// from-address, which is the PUBLISHED grievance/compliance inbox (admin@anvatrix.org). A real
// customer can never own one of these, so this guard can only ever skip fixtures, never a lead.
const UNDELIVERABLE_DOMAIN = /(?:\.(?:invalid|test|example|localhost)|@example\.(?:com|net|org))$/i;

function isUndeliverableAddress(addr) {
  return typeof addr === 'string' && UNDELIVERABLE_DOMAIN.test(addr.trim());
}

// Build the provider-agnostic outbound payload. resend@6's input Attachment shape
// ({ content: Buffer, filename, contentType }) matches nodemailer's EXACTLY (verified against the
// installed SDK types), so the GST-invoice PDF buffer and the List-Unsubscribe headers pass straight
// through to either transport — NO base64 conversion, NO key rename. Exported for unit testing.
function buildPayload(to, subject, html, attachments, headers) {
  return {
    from: from(),
    to,
    subject,
    html,
    ...(attachments && attachments.length ? { attachments } : {}),
    ...(headers ? { headers } : {}),
  };
}

// Send via Resend. The SDK uses fetch and resolves with { data, error } — it does NOT throw on an API
// error and has NO per-call timeout. So: (1) bound it with Promise.race on config.email.sendTimeoutMs
// so /auth/otp/send can never hang on a Resend stall (the old SMTP timeouts are gone); (2) surface
// result.error as a thrown Error so a transactional caller's await rejects exactly as the SMTP path
// threw (best-effort callers already swallow). idempotencyKey (invoice/dunning) makes a webhook
// redelivery a no-op at Resend instead of a duplicate email.
async function sendViaResend(payload, idempotencyKey) {
  const opts = idempotencyKey ? { idempotencyKey } : undefined;
  let timer;
  const deadline = new Promise((_, reject) => {
    timer = setTimeout(
      () => reject(Object.assign(new Error('resend_timeout'), { code: 'ETIMEDOUT' })),
      config.email.sendTimeoutMs,
    );
  });
  try {
    const result = await Promise.race([resendClient.emails.send(payload, opts), deadline]);
    if (result && result.error) {
      const err = new Error(result.error.message || 'resend_send_failed');
      err.code = result.error.name;
      err.statusCode = result.error.statusCode;
      throw err;
    }
    return { id: result && result.data ? result.data.id : null };
  } finally {
    clearTimeout(timer);
  }
}

// `opts` (optional): { idempotencyKey } for the Resend path.
async function send(to, subject, html, attachments, headers, opts) {
  if (!transporter && !resendClient) {
    logger.warn({ to, subject }, '[mail] no email transport configured — email skipped');
    return { skipped: true };
  }
  if (isUndeliverableAddress(to)) {
    // Reserved non-routable recipient (test fixture / seed tenant). Sending would only generate
    // a bounce into the grievance inbox — skip so a sweeper over leftover test data never floods it.
    logger.debug({ to, subject }, '[mail] skipped — reserved non-deliverable address');
    return { skipped: 'undeliverable_address' };
  }
  // Pre-send suppression gate (Day 106 T5). A MARKETING send is the only kind carrying List-Unsubscribe
  // → it is blocked by a hard_bounce OR a complaint; a TRANSACTIONAL send is blocked ONLY by a
  // hard_bounce and fails OPEN on a DB error (a blip must never silence an OTP/reset/invoice). Skipped
  // under isTest inside the service so the suite never touches the DB here.
  const isMarketing = !!(headers && (headers['List-Unsubscribe'] || headers['list-unsubscribe']));
  if (await suppression.isSuppressed(to, { marketing: isMarketing })) {
    logger.debug({ to, subject, isMarketing }, '[mail] skipped — suppressed address');
    return { skipped: 'suppressed' };
  }
  const payload = buildPayload(to, subject, html, attachments, headers);
  if (resendClient) {
    return sendViaResend(payload, opts && opts.idempotencyKey);
  }
  return transporter.sendMail(payload);
}

async function sendVerificationEmail(to, name, link) {
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Welcome to Anvatrix AI CRM</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name)},</p>
    <p style="line-height:1.55">Your account has been created. Verify your email and set a password to activate it.</p>
    <p style="margin:24px 0">
      <a href="${link}" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">
        Verify email &amp; set password
      </a>
    </p>
    <p style="font-size:12px;color:#57636C">This link expires in 24 hours.</p>
    <p style="font-size:12px;color:#57636C">If the button doesn't work, paste this URL into your browser:<br>${escapeHtml(link)}</p>
  `);
  return send(to, 'Verify your Anvatrix CRM account', html);
}

async function sendResetPasswordEmail(to, name, link) {
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Password reset</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">We received a request to reset your password. Click below to choose a new one:</p>
    <p style="margin:24px 0">
      <a href="${link}" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">
        Reset password
      </a>
    </p>
    <p style="font-size:12px;color:#57636C">This link expires in 1 hour. If you didn't request this, ignore this email.</p>
  `);
  return send(to, 'Reset your Anvatrix CRM password', html);
}

async function sendInvoiceEmail(to, name, invoice, pdfBuffer) {
  const total = (Number(invoice.total_paise || 0) / 100).toLocaleString('en-IN', {
    minimumFractionDigits: 2,
    maximumFractionDigits: 2,
  });
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Payment received — invoice attached</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">Thank you for your Anvatrix subscription. Your tax invoice
      <strong>${escapeHtml(invoice.invoice_number)}</strong> for <strong>Rs. ${total}</strong>
      (incl. GST) is attached as a PDF.</p>
    <p style="font-size:12px;color:#57636C">HSN/SAC ${escapeHtml(invoice.hsn_sac || '998314')} &middot; GST 18%.
      Keep this invoice for your records and input-tax-credit claims.</p>
  `);
  const attachments = pdfBuffer
    ? [{ filename: `${invoice.invoice_number}.pdf`, content: pdfBuffer, contentType: 'application/pdf' }]
    : undefined;
  // Idempotency-Key (Resend path): a Razorpay webhook redelivery re-runs the invoice path, but the
  // invoice_number is unique per charge → Resend de-dupes, so the customer never gets a double invoice.
  return send(to, `Your Anvatrix invoice ${invoice.invoice_number}`, html, attachments, undefined, {
    idempotencyKey: `invoice:${invoice.invoice_number}`,
  });
}

// Dunning cadence copy (Day 35 T4): T+0 failed · T+3 warning · T+7 final · suspended.
const DUNNING_COPY = {
  failed: {
    subject: 'Payment failed — action needed',
    heading: 'Your payment didn’t go through',
    body: 'We couldn’t process your latest Anvatrix subscription payment. Please update your payment method to avoid any interruption.',
    tone: '#EE8B60',
  },
  warning: {
    subject: 'Reminder: update your payment method',
    heading: 'Your subscription is past due',
    body: 'Your Anvatrix payment is still pending. Update your payment method in the next few days to keep your account active.',
    tone: '#EE8B60',
  },
  final: {
    subject: 'Final notice: subscription about to be suspended',
    heading: 'Final reminder',
    body: 'This is the final reminder — your Anvatrix subscription will be suspended soon if payment isn’t completed. Please update your payment method now.',
    tone: '#FF5963',
  },
  suspended: {
    subject: 'Your Anvatrix subscription is suspended',
    heading: 'Subscription suspended',
    body: 'Your Anvatrix subscription has been suspended due to non-payment. Complete your payment to reactivate — your data is safe and waiting.',
    tone: '#FF5963',
  },
  // Day 40 — card-free trial lapsed → tenant is now on the Free plan. Must NOT say
  // "payment failed" (they never entered a card); invite an upgrade instead. Overrides
  // the generic CTA/footer so the copy reads right for someone who never paid.
  trial_expired: {
    subject: 'Your Anvatrix trial has ended',
    heading: 'Your 7-day trial is over',
    body: 'Your free trial has ended and your workspace is now on the Free plan — your data is safe and still here. Add a plan anytime to unlock higher limits and all features.',
    cta: 'open Anvatrix → <strong>Billing</strong> to see plans and upgrade whenever you’re ready.',
    foot: 'No payment was taken — you can keep using the Free plan for as long as you like.',
    tone: '#4B39EF',
  },
};

async function sendDunningEmail(to, name, kind) {
  const c = DUNNING_COPY[kind] || DUNNING_COPY.failed;
  const html = wrapper(`
    <h2 style="color:${c.tone};margin:0 0 12px">${c.heading}</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">${c.body}</p>
    <p style="margin:20px 0;line-height:1.55"><strong>What to do:</strong> ${c.cta || 'open Anvatrix → <strong>Billing</strong> and update your payment method or complete the pending payment.'}</p>
    <p style="font-size:12px;color:#57636C">${c.foot || 'If you’ve already paid, you can ignore this message.'}</p>
  `);
  return send(to, c.subject, html);
}

// Email OTP for self-serve signup (Day 36) — a 6-digit code, big + spaced for easy copy.
async function sendOtpEmail(to, name, code) {
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Your verification code</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">Use this code to verify your email and continue creating your Anvatrix workspace:</p>
    <p style="margin:24px 0;text-align:center">
      <span style="display:inline-block;font-size:30px;font-weight:800;letter-spacing:8px;color:#14181B;background:#F1F4F8;border-radius:12px;padding:14px 22px">${escapeHtml(code)}</span>
    </p>
    <p style="font-size:12px;color:#57636C">This code expires in 10 minutes. If you didn't request it, you can ignore this email.</p>
  `);
  return send(to, `${code} is your Anvatrix verification code`, html);
}

// Day 143 — parental-consent verification code (DPDP §9). Sent to the GUARDIAN's email when an
// edu-tech business needs verifiable consent before processing a child's data. Distinct copy from
// the signup OTP — this addresses a parent/guardian, names the business, and explains the purpose.
async function sendParentalConsentOtpEmail(to, guardianName, code, businessName) {
  const biz = escapeHtml(businessName || 'an education provider');
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Parental consent verification</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(guardianName || 'there')},</p>
    <p style="line-height:1.55">${biz} would like your consent to process your child's details. Indian data-protection law (DPDP Act §9) requires us to verify a parent or guardian first. Use this code to confirm:</p>
    <p style="margin:24px 0;text-align:center">
      <span style="display:inline-block;font-size:30px;font-weight:800;letter-spacing:8px;color:#14181B;background:#F1F4F8;border-radius:12px;padding:14px 22px">${escapeHtml(code)}</span>
    </p>
    <p style="font-size:12px;color:#57636C">This code expires in 10 minutes. If you did not expect this, you can safely ignore this email and no data will be processed.</p>
  `);
  return send(to, `${code} is your parental consent code`, html);
}

// Day 146 — tenant data export ready (DPDP §11 right to access/portability). The ZIP is encrypted
// and stored in R2; this emails the admin a presigned download link that expires in `days` days.
async function sendDataExportEmail(to, name, downloadUrl, days = 7) {
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Your data export is ready</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">Your Anvatrix workspace data export has finished. It contains your customers, contacts, employees, calls, tasks and related records as JSON, packaged in an encrypted ZIP.</p>
    <p style="margin:24px 0">
      <a href="${escapeHtml(downloadUrl)}" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">
        Download export
      </a>
    </p>
    <p style="font-size:12px;color:#57636C">This secure link expires in ${escapeHtml(String(days))} days. Keep the file safe — it contains personal data.</p>
  `);
  return send(to, 'Your Anvatrix data export is ready', html);
}

// Day 149 — DPA v2 re-sign request. Sent to every existing tenant's admin when the Data Processing
// Agreement is updated (new sub-processor list). Links to the DPA page where they accept the new version.
async function sendDpaResignEmail(to, name, dpaUrl, version) {
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Please review our updated Data Processing Agreement</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">We've updated our Data Processing Agreement (DPA ${escapeHtml(version || '')}) to publish our full list of sub-processors and keep it aligned with the DPDP Act, 2023. Please review and accept the new version to continue using Anvatrix.</p>
    <p style="margin:24px 0">
      <a href="${escapeHtml(dpaUrl)}" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">
        Review &amp; accept the DPA
      </a>
    </p>
    <p style="font-size:12px;color:#57636C">If you have questions, reply to this email or contact our Grievance Officer at admin@anvatrix.org.</p>
  `);
  return send(to, 'Action needed: review our updated Data Processing Agreement', html);
}

// Day 42 — trial-EXPIRING reminder (T-2 / T-1 / T-0). DISTINCT from the trial_expired mail
// (which fires AFTER the trial lapses). Card-free trial → a friendly nudge, never "payment failed".
async function sendTrialExpiringEmail(to, name, daysLeft) {
  const when = daysLeft <= 0 ? 'today' : (daysLeft === 1 ? 'tomorrow' : `in ${daysLeft} days`);
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Your free trial ends ${escapeHtml(when)}</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">Your 7-day Anvatrix trial ends ${escapeHtml(when)}. Add a plan to keep your higher limits and all features — or do nothing and your workspace simply moves to the Free plan (your data stays safe).</p>
    <p style="margin:24px 0">
      <a href="${config.appBaseUrl}/app/billing" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">
        See plans &amp; upgrade
      </a>
    </p>
    <p style="font-size:12px;color:#57636C">No card was taken for the trial — you only pay if you choose a plan.</p>
  `);
  return send(to, `Your Anvatrix trial ends ${when}`, html);
}

// Day 42 — plan-UPGRADE confirmation. Fires on a GENUINE upgrade (trial→active / plan change),
// NOT a monthly renewal. Best-effort — never fails the billing webhook.
async function sendUpgradeEmail(to, name, planName) {
  const plan = planName || 'a paid';
  const html = wrapper(`
    <h2 style="color:#1B9E5A;margin:0 0 12px">You're now on the ${escapeHtml(plan)} plan 🎉</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">Your Anvatrix subscription is active on the <strong>${escapeHtml(plan)}</strong> plan — your higher limits and features are live right away. Thank you for upgrading!</p>
    <p style="margin:24px 0">
      <a href="${config.appBaseUrl}/app" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">
        Open Anvatrix
      </a>
    </p>
    <p style="font-size:12px;color:#57636C">Your GST invoice is emailed separately on each successful charge.</p>
  `);
  return send(to, `You're now on the ${plan} plan`, html);
}

// ── Marketing lifecycle emails (Day 66) — welcome / check-in / feature-highlight ──────────────
// SUPPRESSIBLE (the send-side gate) + carry a visible Unsubscribe + List-Unsubscribe. The
// transactional senders above (OTP, verify, reset, invoice, dunning, trial-expiring) NEVER pass the
// gate and NEVER carry List-Unsubscribe — a user must not unsubscribe from security/billing mail.

// Stateless one-click-unsubscribe token: HMAC(tenantId) under the server secret.
function unsubscribeToken(tenantId) {
  return crypto.createHmac('sha256', config.jwt.tenantSecret).update(`unsub:${tenantId}`).digest('hex');
}
function verifyUnsubscribeToken(tenantId, token) {
  if (typeof token !== 'string' || !tenantId) return false;
  const a = Buffer.from(token);
  const b = Buffer.from(unsubscribeToken(tenantId));
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}
function unsubscribeUrl(tenantId) {
  return `${config.apiBaseUrl}/v1/unsubscribe?tenant=${encodeURIComponent(tenantId)}&token=${unsubscribeToken(tenantId)}`;
}
const marketingHeaders = (tenantId) => ({
  'List-Unsubscribe': `<${unsubscribeUrl(tenantId)}>`,
  'List-Unsubscribe-Post': 'List-Unsubscribe=One-Click',
});

// The send-side gate — without it the unsubscribe is cosmetic. adminPool (tenants is platform-level/
// RLS-free). FAILS CLOSED on a query error so a DB blip can't email an opted-out tenant.
async function emailMarketingAllowed(pool, tenantId) {
  if (!tenantId) return false;
  try {
    const { rows } = await pool.query(
      'SELECT marketing_optin, marketing_email_unsubscribed_at FROM anvatrix.tenants WHERE id = $1',
      [tenantId]
    );
    if (!rows.length) return false;
    // Onboarding lifecycle email is SERVICE onboarding (a fresh signup expects getting-started
    // guidance), gated ONLY by the explicit one-click unsubscribe — NOT tenants.marketing_optin.
    // marketing_optin DEFAULTS FALSE (auth.js signup: z.boolean().default(false)) and is the
    // PROMOTIONAL-newsletter consent (a separate, future concern); gating the drip on it would
    // silently suppress it for every tenant who didn't tick the promo box (i.e. almost all of them).
    return rows[0].marketing_email_unsubscribed_at == null;
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[mail] marketing gate query failed — suppressing send');
    return false;
  }
}

// Tenant name + (validated) logo for the email header. NEVER throws — a branding failure must not
// block a send (→ {} → the plain Anvatrix shell).
async function tenantBranding(pool, tenantId) {
  try {
    const { rows } = await pool.query('SELECT name, logo_url FROM anvatrix.tenants WHERE id = $1', [tenantId]);
    return rows.length ? { tenantName: rows[0].name, logoUrl: rows[0].logo_url } : {};
  } catch (e) {
    logger.warn({ err: e.message, tenantId }, '[mail] branding fetch failed — plain shell');
    return {};
  }
}

// welcome (T+0) — fired in provisionTenant after COMMIT; the drip stamps stage='welcome'.
async function sendWelcomeEmail(pool, { to, name, tenantId }) {
  if (!(await emailMarketingAllowed(pool, tenantId))) return { skipped: 'unsubscribed' };
  const brand = await tenantBranding(pool, tenantId);
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Welcome to Anvatrix 🎉</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">Your workspace is ready — we've added a few sample leads so it isn't empty. Add your first real lead to get going.</p>
    <p style="margin:24px 0">
      <a href="${config.appBaseUrl}/app/leads/new" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">Add your first lead</a>
    </p>
  `, { ...brand, unsubscribeUrl: unsubscribeUrl(tenantId) });
  return send(to, 'Welcome to Anvatrix AI CRM', html, undefined, marketingHeaders(tenantId));
}

// check-in (T+1) — conditional on the onboarding progress (importedLeads).
async function sendCheckInEmail(pool, { to, name, tenantId, importedLeads }) {
  if (!(await emailMarketingAllowed(pool, tenantId))) return { skipped: 'unsubscribed' };
  const brand = await tenantBranding(pool, tenantId);
  const cta = importedLeads
    ? { url: `${config.appBaseUrl}/app/users/new`, label: 'Invite a teammate', line: 'Bring your team in so leads get assigned and nothing slips through.' }
    : { url: `${config.appBaseUrl}/app/import`, label: 'Import your leads', line: 'Bring your existing list in from Excel — it takes a couple of minutes.' };
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">How's it going so far?</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">${cta.line}</p>
    <p style="margin:24px 0"><a href="${cta.url}" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">${cta.label}</a></p>
  `, { ...brand, unsubscribeUrl: unsubscribeUrl(tenantId) });
  return send(to, 'Getting started with Anvatrix', html, undefined, marketingHeaders(tenantId));
}

// feature-highlight (T+3) — a SHIPPED feature (attendance/leave). NEVER WhatsApp ("coming soon").
async function sendFeatureHighlightEmail(pool, { to, name, tenantId }) {
  if (!(await emailMarketingAllowed(pool, tenantId))) return { skipped: 'unsubscribed' };
  const brand = await tenantBranding(pool, tenantId);
  const html = wrapper(`
    <h2 style="color:#4B39EF;margin:0 0 12px">Anvatrix runs your team's attendance too</h2>
    <p style="line-height:1.55">Hi ${escapeHtml(name || '')},</p>
    <p style="line-height:1.55">Beyond leads, Anvatrix gives you GPS punch-in, leave &amp; holidays, and a live branch roster — your whole field team in one place.</p>
    <p style="margin:24px 0"><a href="${config.appBaseUrl}/app/attendance" style="background:#4B39EF;color:#fff;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600">See attendance</a></p>
  `, { ...brand, unsubscribeUrl: unsubscribeUrl(tenantId) });
  return send(to, 'A feature you might have missed', html, undefined, marketingHeaders(tenantId));
}

module.exports = {
  send,
  sendVerificationEmail,
  sendTrialExpiringEmail,
  sendUpgradeEmail,
  sendResetPasswordEmail,
  sendInvoiceEmail,
  sendDunningEmail,
  sendOtpEmail,
  sendParentalConsentOtpEmail, // Day 143 — DPDP §9 guardian OTP
  sendDataExportEmail, // Day 146 — DPDP §11 data export link
  sendDpaResignEmail, // Day 149 — DPA v2 re-sign request
  // Day 66 — marketing lifecycle drip (gated + List-Unsubscribe) + the unsubscribe primitives.
  sendWelcomeEmail,
  sendCheckInEmail,
  sendFeatureHighlightEmail,
  emailMarketingAllowed,
  unsubscribeToken,
  verifyUnsubscribeToken,
  unsubscribeUrl,
  DUNNING_COPY, // exported so tests can assert a kind's copy exists (guards the silent .failed fallback)
  // Day 106: widened to cover the Resend transport — if this still only checked `transporter`, every
  // caller that gates on mail.isEnabled() (billing/dunning/invoice/OTP) would silently skip email even
  // with a valid Resend key configured. All 7 call sites + the auth.js re-export keep working unchanged.
  isEnabled: () => !!(transporter || resendClient),
  isUndeliverableAddress, // exported for the deliverability-guard test
  buildPayload, // exported for the Day-106 attachment/header passthrough unit test
};
