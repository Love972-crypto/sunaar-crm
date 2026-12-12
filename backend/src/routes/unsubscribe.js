// ============================================================================
// Anvatrix AI CRM — PUBLIC one-click email unsubscribe  (Day 66 T4)
// ============================================================================
//   GET  /v1/unsubscribe?tenant=<id>&token=<hmac>   render the (re)subscribe page — READ-ONLY
//   POST /v1/unsubscribe?tenant=<id>&token=<hmac>   unsubscribe (or action=resubscribe)
//
// PUBLIC + UNAUTHENTICATED — there is NO JWT here. The link is mailed to a tenant admin and
// must work straight from an email client, so it cannot require authRequired/tenantContext or
// any CSRF token / session. It is secured ENTIRELY by the stateless HMAC in mail.js
// (verifyUnsubscribeToken — constant-time). tenants is platform-level / RLS-free, so adminPool
// is correct (never req.db — there's no tenant context to set).
//
// 🔴 GET MUST NOT WRITE. Email-scanner prefetch and the RFC-8058 List-Unsubscribe-POST one-click
// header both hit this URL automatically — a GET that mutated would unsubscribe people who merely
// opened the email. GET only reads + renders; the actual opt-out happens on POST.
//
// The one POST handler serves both the human "Confirm unsubscribe" form submit AND a direct
// programmatic POST from `List-Unsubscribe-Post: List-Unsubscribe=One-Click` (the client POSTs
// with no prior GET and no form), so it must not depend on anything beyond ?tenant + token.

const express = require('express');

const { adminPool } = require('../db');
const mail = require('../mail');
const logger = require('../logger');

const router = express.Router();

// ── tiny HTML helpers ─────────────────────────────────────────────────────────
function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])
  );
}

// Branded shell mirroring mail.js's wrapper: #F1F4F8 bg, white rounded card, #4B39EF accent.
// Self-contained inline styles (this page is rendered standalone in a browser, not an email).
function page({ title, bodyHtml }) {
  return `<!doctype html><html lang="en"><head>
    <meta charset="utf-8">
    <meta name="viewport" content="width=device-width, initial-scale=1">
    <meta name="robots" content="noindex,nofollow">
    <title>${escapeHtml(title)} · Anvatrix</title>
  </head>
  <body style="margin:0;background:#F1F4F8;font-family:Inter,Arial,sans-serif;color:#14181B">
    <div style="max-width:480px;margin:0 auto;padding:48px 24px">
      <div style="background:#fff;border-radius:16px;padding:32px;box-shadow:0 8px 24px rgba(0,0,0,.04);text-align:center">
        ${bodyHtml}
      </div>
      <p style="text-align:center;color:#57636C;font-size:12px;margin-top:16px">
        &copy; ${new Date().getFullYear()} Anvatrix AI CRM
      </p>
    </div>
  </body></html>`;
}

// A POST form back to THIS route (token re-passed as hidden fields). `action` is optional —
// omit for the unsubscribe form, pass 'resubscribe' for the re-subscribe button.
function form({ tenant, token, action, label, accent }) {
  const hiddenAction = action
    ? `<input type="hidden" name="action" value="${escapeHtml(action)}">`
    : '';
  // The form posts to the same path; tenant+token also travel in the query string so a
  // one-click client that ignores the body still authenticates.
  const q = `?tenant=${encodeURIComponent(tenant)}&token=${encodeURIComponent(token)}`;
  return `<form method="POST" action="/v1/unsubscribe${q}" style="margin:24px 0 0">
      <input type="hidden" name="tenant" value="${escapeHtml(tenant)}">
      <input type="hidden" name="token" value="${escapeHtml(token)}">
      ${hiddenAction}
      <button type="submit" style="background:${accent};color:#fff;border:0;cursor:pointer;text-decoration:none;padding:12px 22px;border-radius:10px;display:inline-block;font-weight:600;font-size:15px">
        ${escapeHtml(label)}
      </button>
    </form>`;
}

function sendHtml(res, status, html) {
  res.status(status).type('html').send(html);
}

// Read tenant + token from query first, falling back to the body (a one-click POST may put
// them in either). Always coerce to a clean string for the constant-time compare.
function readParams(req) {
  const q = req.query || {};
  const b = req.body || {};
  const tenant = (q.tenant != null ? q.tenant : b.tenant);
  const token = (q.token != null ? q.token : b.token);
  const action = (q.action != null ? q.action : b.action);
  return {
    tenant: tenant != null ? String(tenant) : '',
    token: token != null ? String(token) : '',
    action: action != null ? String(action) : '',
  };
}

// ── shared rendered pages ───────────────────────────────────────────────────────
function invalidPage(res) {
  return sendHtml(res, 400, page({
    title: 'Invalid link',
    bodyHtml: `
      <h2 style="color:#14181B;margin:0 0 12px;font-size:20px">Invalid or expired link</h2>
      <p style="line-height:1.55;color:#57636C;margin:0">
        This unsubscribe link is invalid or has expired. If you keep receiving emails you'd
        rather not, reply to any Anvatrix email and we'll sort it out.
      </p>`,
  }));
}

function errorPage(res) {
  return sendHtml(res, 500, page({
    title: 'Something went wrong',
    bodyHtml: `
      <h2 style="color:#FF5963;margin:0 0 12px;font-size:20px">Something went wrong</h2>
      <p style="line-height:1.55;color:#57636C;margin:0">
        We couldn't update your email preferences just now. Please try again in a few minutes.
      </p>`,
  }));
}

// ── GET — render only, NEVER writes ───────────────────────────────────────────────
router.get('/', async (req, res) => {
  const { tenant, token } = readParams(req);
  if (!mail.verifyUnsubscribeToken(tenant, token)) return invalidPage(res);
  try {
    const { rows } = await adminPool.query(
      'SELECT name, marketing_email_unsubscribed_at FROM anvatrix.tenants WHERE id = $1',
      [tenant]
    );
    // A valid HMAC for a non-existent tenant is effectively impossible, but treat a missing
    // row as a bad link rather than 500.
    if (!rows.length) return invalidPage(res);
    const tenantName = rows[0].name || 'your workspace';
    const alreadyUnsubscribed = rows[0].marketing_email_unsubscribed_at != null;

    if (alreadyUnsubscribed) {
      return sendHtml(res, 200, page({
        title: "You're unsubscribed",
        bodyHtml: `
          <h2 style="color:#4B39EF;margin:0 0 12px;font-size:20px">You're already unsubscribed</h2>
          <p style="line-height:1.55;color:#57636C;margin:0">
            <strong>${escapeHtml(tenantName)}</strong> is not receiving Anvatrix marketing emails.
            You'll still get invoices, security, and account-critical email.
          </p>
          ${form({ tenant, token, action: 'resubscribe', label: 'Re-subscribe', accent: '#4B39EF' })}`,
      }));
    }

    // Default: a confirmation page with a POST form (the GET itself made no change).
    return sendHtml(res, 200, page({
      title: 'Unsubscribe',
      bodyHtml: `
        <h2 style="color:#4B39EF;margin:0 0 12px;font-size:20px">Unsubscribe from marketing emails</h2>
        <p style="line-height:1.55;color:#57636C;margin:0">
          Stop sending onboarding tips &amp; product emails to <strong>${escapeHtml(tenantName)}</strong>?
          You'll still receive invoices, security, and account-critical email.
        </p>
        ${form({ tenant, token, label: 'Confirm unsubscribe', accent: '#4B39EF' })}`,
    }));
  } catch (e) {
    logger.error({ err: e.message, tenant }, '[unsubscribe] GET render failed');
    return errorPage(res);
  }
});

// ── POST — the only mutating path (form submit OR RFC-8058 one-click) ─────────────
router.post('/', async (req, res) => {
  const { tenant, token, action } = readParams(req);
  if (!mail.verifyUnsubscribeToken(tenant, token)) return invalidPage(res);

  const resubscribe = action === 'resubscribe';
  try {
    if (resubscribe) {
      const { rows } = await adminPool.query(
        `UPDATE anvatrix.tenants
            SET marketing_optin = TRUE, marketing_email_unsubscribed_at = NULL
          WHERE id = $1
        RETURNING name`,
        [tenant]
      );
      if (!rows.length) return invalidPage(res);
      const tenantName = rows[0].name || 'your workspace';
      logger.info({ tenant }, '[unsubscribe] tenant re-subscribed to marketing');
      return sendHtml(res, 200, page({
        title: "You're re-subscribed",
        bodyHtml: `
          <h2 style="color:#1B9E5A;margin:0 0 12px;font-size:20px">You're re-subscribed</h2>
          <p style="line-height:1.55;color:#57636C;margin:0">
            <strong>${escapeHtml(tenantName)}</strong> will receive Anvatrix onboarding tips &amp;
            product emails again. You can unsubscribe at any time from the footer of those emails.
          </p>`,
      }));
    }

    const { rows } = await adminPool.query(
      `UPDATE anvatrix.tenants
          SET marketing_optin = FALSE, marketing_email_unsubscribed_at = now()
        WHERE id = $1
      RETURNING name`,
      [tenant]
    );
    if (!rows.length) return invalidPage(res);
    const tenantName = rows[0].name || 'your workspace';
    logger.info({ tenant }, '[unsubscribe] tenant unsubscribed from marketing');
    return sendHtml(res, 200, page({
      title: "You've unsubscribed",
      bodyHtml: `
        <h2 style="color:#4B39EF;margin:0 0 12px;font-size:20px">You've unsubscribed</h2>
        <p style="line-height:1.55;color:#57636C;margin:0">
          You've unsubscribed from Anvatrix marketing emails for
          <strong>${escapeHtml(tenantName)}</strong>. You'll still receive invoices, security,
          and account-critical email.
        </p>
        ${form({ tenant, token, action: 'resubscribe', label: 'Re-subscribe', accent: '#4B39EF' })}`,
    }));
  } catch (e) {
    logger.error({ err: e.message, tenant, resubscribe }, '[unsubscribe] POST update failed');
    return errorPage(res);
  }
});

module.exports = router;
