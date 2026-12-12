const express = require('express');
const rateLimit = require('express-rate-limit');
const bcrypt = require('bcryptjs');
const { z } = require('zod');
const crypto = require('crypto');
const fs = require('fs');
const path = require('path');

const { config } = require('../config');
const { adminPool } = require('../db');
const logger = require('../logger');
const {
  signAccessToken,
  authRequired,
  invalidatePurposeTokenRevalidation,
  requireRole,
} = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const {
  sha256,
  randomToken,
  issueRefreshToken,
  rotateRefreshToken,
  revokeRefreshToken,
  peekRefreshToken,
} = require('../services/tokens');
const tenantSecurity = require('../services/tenantSecurity');
const {
  revokeMobileDeviceCredentials,
} = require('../services/mobileReliability');
const {
  sendVerificationEmail,
  sendResetPasswordEmail,
  sendOtpEmail,
  isEnabled: mailEnabled,
} = require('../mail');
const r2 = require('../services/r2');
const { assertUserCapacity, PlanLimitError } = require('../services/planLimits');
const { provisionTenant } = require('../services/provisionTenant');

// The Anvatrix mark, embedded as a base64 data-URI so the email-link landing pages
// (verify / reset) show the REAL logo with NO external image — helmet's CSP allows
// `img-src 'self' data:` but blocks cross-origin images. Read ONCE at boot; if the asset
// isn't on disk we fall back to the CSS gradient tile in htmlShell (never breaks the page).
let LOGO_DATA_URI = '';
try {
  const logoPath = path.resolve(__dirname, '../../../app/web/icons/Icon-192.png');
  LOGO_DATA_URI = `data:image/png;base64,${fs.readFileSync(logoPath).toString('base64')}`;
} catch (e) {
  logger.warn({ err: e.message }, '[auth] brand logo asset not found — using the fallback mark');
}

const router = express.Router();

// Stricter limiter for credential / token endpoints — 30 attempts per 15 min, keyed per
// IP+email (§7.1.6) so one shared office IP can't lock out a second legit user, while
// brute-force on a single account stays capped. config.isTest bypass keeps the bug-bash
// (repeated login/refresh/otp from one founder IP) from locking out the demo.
const sensitiveLimiter = rateLimit({
  windowMs: 15 * 60 * 1000,
  max: config.isTest ? 100000 : 30,
  standardHeaders: true,
  legacyHeaders: false,
  keyGenerator: (req) => `${req.ip}:${(req.body?.email || '').toLowerCase()}`,
  message: { error: 'too_many_requests' },
});

const VERIFY_TTL_HOURS = 24;
const RESET_TTL_HOURS = 1;
const BCRYPT_ROUNDS = 10;

const ISO_DATE_RE = /^\d{4}-(0[1-9]|1[0-2])-([0-2]\d|3[01])$/;
const isoDate = z.string().regex(ISO_DATE_RE).refine((value) => {
  const date = new Date(`${value}T00:00:00Z`);
  return !Number.isNaN(date.getTime()) && date.toISOString().slice(0, 10) === value;
}, 'invalid_date');

// ── helpers ──────────────────────────────────────────────────────────────────

function escapeHtml(s) {
  return String(s ?? '').replace(/[&<>"']/g, (c) =>
    ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c])
  );
}

// Public-safe shape of a user row (never leaks password_hash).
function publicUser(u) {
  return {
    id: u.id,
    tenant_id: u.tenant_id,
    branch_id: u.branch_id,
    role: u.role,
    name: u.name,
    email: u.email,
    mobile: u.mobile,
    avatar_url: u.avatar_url || null,
    emp_code: u.emp_code,
    partner_type: u.partner_type,
    is_crm_user: u.is_crm_user,
    is_email_verified: u.is_email_verified,
    is_active: u.is_active,
    // Office-SIM-only call tracking: a privacy-safe MIRROR (display label + state),
    // never a raw hardware id. The device-side filter is authoritative.
    office_sim_label: u.office_sim_label ?? null,
    office_sim_status: u.office_sim_status ?? null,
  };
}

function hoursFromNow(h) {
  return new Date(Date.now() + h * 3600 * 1000);
}

function firstName(name) {
  return String(name || '').trim().split(/\s+/)[0] || 'User';
}

const USER_COLS = `id, tenant_id, branch_id, role, name, email, mobile, password_hash,
  avatar_url, emp_code, partner_type, is_crm_user, is_email_verified, is_active, token_version,
  office_sim_label, office_sim_status`;

// Branded HTML shell for the email-link landing pages (verify / reset) — the
// dark "premium glow" look that matches the app's login / sign-up screens.
function htmlShell(innerHtml) {
  const brandMark = LOGO_DATA_URI
    ? `<img src="${LOGO_DATA_URI}" alt="Anvatrix" width="34" height="34">`
    : '<i></i>';
  // Browser-tab favicon — same in-page data-URI logo (no external request; allowed by
  // helmet's `img-src 'self' data:`). Without this the tab falls back to a generic globe.
  const favicon = LOGO_DATA_URI
    ? `<link rel="icon" type="image/png" href="${LOGO_DATA_URI}">`
    : '';
  return `<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>Anvatrix AI CRM</title>
${favicon}
<link rel="preconnect" href="https://fonts.googleapis.com">
<link rel="preconnect" href="https://fonts.gstatic.com" crossorigin>
<link href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;700;800&display=swap" rel="stylesheet">
<style>
  *{box-sizing:border-box}
  body{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;padding:40px 20px;color:#F6F6FF;
    font-family:'Inter',system-ui,-apple-system,'Segoe UI',Arial,sans-serif;-webkit-font-smoothing:antialiased;
    background:radial-gradient(1100px 560px at 18% -12%,rgba(124,92,255,.20),transparent 60%),
      radial-gradient(900px 560px at 100% 112%,rgba(57,210,192,.16),transparent 60%),
      linear-gradient(160deg,#0B0A1A,#0D0B22 55%,#070610)}
  .wrap{width:100%;max-width:440px}
  .brand{display:flex;align-items:center;justify-content:center;gap:10px;margin:0 0 22px}
  .brand i{display:block;width:30px;height:30px;border-radius:9px;background:linear-gradient(135deg,#FF7A59,#7C5CFF 55%,#39D2C0)}
  .brand img{display:block;width:34px;height:34px;object-fit:contain}
  .brand b{font-size:20px;font-weight:800;letter-spacing:-.3px;background:linear-gradient(90deg,#CBBEFF,#F6F6FF);
    -webkit-background-clip:text;background-clip:text;color:transparent}
  .card{background:rgba(20,19,41,.78);border:1px solid rgba(255,255,255,.10);border-radius:20px;padding:30px 28px;
    box-shadow:0 30px 70px rgba(0,0,0,.45)}
  h1{margin:0 0 8px;font-size:23px;font-weight:800;letter-spacing:-.4px;color:#F6F6FF}
  .intro{margin:0 0 4px;font-size:14.5px;line-height:1.55;color:#C2C0DC}
  label{display:block;margin:16px 0 7px;font-size:12.5px;font-weight:600;color:#C2C0DC}
  .field{position:relative}
  input{width:100%;padding:13px 64px 13px 14px;font-size:15px;color:#F6F6FF;font-family:inherit;
    background:rgba(255,255,255,.04);border:1px solid rgba(255,255,255,.12);border-radius:12px;outline:none;
    transition:border-color .15s,box-shadow .15s}
  input::placeholder{color:#8A87A8}
  input:focus{border-color:rgba(124,92,255,.85);box-shadow:0 0 0 3px rgba(124,92,255,.18)}
  .toggle{position:absolute;right:6px;top:50%;transform:translateY(-50%);background:none;border:0;color:#8A87A8;
    font-size:12px;font-weight:600;cursor:pointer;padding:8px 10px}
  .toggle:hover{color:#C2C0DC}
  button.submit{margin-top:22px;width:100%;border:0;border-radius:12px;padding:14px;font-size:15px;font-weight:700;color:#fff;
    cursor:pointer;font-family:inherit;background:linear-gradient(90deg,#7C5CFF,#4B39EF,#39D2C0);
    box-shadow:0 12px 26px rgba(75,57,239,.42);transition:filter .15s,opacity .15s}
  button.submit:hover{filter:brightness(1.06)}
  button.submit:disabled{opacity:.65;cursor:default;box-shadow:none}
  .msg{margin:14px 0 2px;font-size:13.5px;line-height:1.5;min-height:18px;color:#C2C0DC}
  .foot{margin:18px 0 0;text-align:center;color:#6E6B8C;font-size:12px}
  a{color:#9B86FF}
</style></head>
<body>
  <div class="wrap">
    <div class="brand">${brandMark}<b>Anvatrix</b></div>
    <div class="card">${innerHtml}</div>
    <p class="foot">&copy; ${new Date().getFullYear()} Anvatrix AI CRM</p>
  </div>
</body></html>`;
}

function messagePage(heading, message, ok = true) {
  return htmlShell(`
    <h1${ok ? '' : ' style="color:#FF8DA1"'}>${escapeHtml(heading)}</h1>
    <p class="intro" style="margin-bottom:0">${escapeHtml(message)}</p>
  `);
}

// Embed a value as a JS string literal inside an inline <script>. JSON.stringify ALONE is not
// enough: a literal `</script>` (or `<!--`) inside the value ends the <script> element
// regardless of JS string context. Escaping `<` → < keeps the runtime value identical
// (the JS engine decodes it) while making a markup breakout impossible.
function jsLiteral(v) {
  return JSON.stringify(v).replace(/</g, '\\u003c');
}

// A self-contained password form that POSTs JSON {token,password} to `action`. The token
// (from the reset/verify URL — user-controlled) is injected via jsLiteral, so a crafted
// token can't break out of the <script> into markup.
function passwordFormPage({ heading, intro, action, token, nonce }) {
  return htmlShell(`
    <h1>${escapeHtml(heading)}</h1>
    <p class="intro">${escapeHtml(intro)}</p>
    <form id="f" novalidate>
      <label for="p1">New password</label>
      <div class="field">
        <input id="p1" type="password" autocomplete="new-password" minlength="8" placeholder="At least 8 characters" required>
        <button type="button" class="toggle" data-for="p1" aria-label="Show password">Show</button>
      </div>
      <label for="p2">Confirm password</label>
      <div class="field">
        <input id="p2" type="password" autocomplete="new-password" minlength="8" placeholder="Re-enter password" required>
        <button type="button" class="toggle" data-for="p2" aria-label="Show password">Show</button>
      </div>
      <button type="submit" class="submit">Set password</button>
      <p id="msg" class="msg"></p>
    </form>
    <script nonce="${nonce}">
      var TOKEN = ${jsLiteral(token)};
      var ACTION = ${jsLiteral(action)};
      var f = document.getElementById('f');
      var msg = document.getElementById('msg');
      var btn = f.querySelector('button.submit');
      var toggles = document.querySelectorAll('.toggle');
      for (var i = 0; i < toggles.length; i++) {
        toggles[i].addEventListener('click', function () {
          var inp = document.getElementById(this.getAttribute('data-for'));
          var show = inp.type === 'password';
          inp.type = show ? 'text' : 'password';
          this.textContent = show ? 'Hide' : 'Show';
          this.setAttribute('aria-label', show ? 'Hide password' : 'Show password');
        });
      }
      var ERRORS = {
        invalid_or_expired: 'This link is invalid or has expired. Request a new one from the app.',
        invalid_body: 'Password must be at least 8 characters.',
        too_many_requests: 'Too many attempts. Please wait a few minutes and try again.'
      };
      function fail(text) { msg.style.color = '#FF8DA1'; msg.textContent = text; }
      f.addEventListener('submit', async function (e) {
        e.preventDefault();
        var p1 = document.getElementById('p1').value;
        var p2 = document.getElementById('p2').value;
        if (p1.length < 8) { fail('Password must be at least 8 characters.'); return; }
        if (p1 !== p2) { fail('Passwords do not match.'); return; }
        btn.disabled = true;
        msg.style.color = '#C2C0DC';
        msg.textContent = 'Setting your password…';
        try {
          var r = await fetch(ACTION, {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify({ token: TOKEN, password: p1 }),
          });
          var data = await r.json().catch(function () { return {}; });
          if (r.ok && data.ok) {
            msg.style.color = '#5BE3B0';
            msg.textContent = 'Done! You can now sign in from the app.';
            btn.textContent = 'Password updated';
            return;
          }
          btn.disabled = false;
          fail(ERRORS[data.error] || 'Something went wrong. Please try again.');
        } catch (_) {
          btn.disabled = false;
          fail('Network error. Please check your connection and try again.');
        }
      });
    </script>
  `);
}

// ── login ─────────────────────────────────────────────────────────────────────

// Emails are lowercased at every edge (owner order 22-Aug-2026): the DB stores them lowercase
// (migrate-email-lowercase.sql triggers) and a login typed in ANY case must still match.
const lowerEmail = z.string().trim().email().transform((v) => v.toLowerCase());

const loginSchema = z.object({
  email: lowerEmail,
  password: z.string().min(1),
});

// Cross-tenant email lookup that runs BEFORE any tenant context exists, so it uses
// the cross-tenant adminPool (anvatrix_platform_app — sees every tenant's rows via the
// permissive platform_all_* RLS policies, NOT a BYPASSRLS attribute). Under enforced RLS the app pool
// would see zero user rows here — app.tenant_id isn't set yet. The same email can in
// theory exist in multiple tenants, so we compare the password against every match.
router.post('/login', sensitiveLimiter, async (req, res, next) => {
  const parsed = loginSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const { email, password } = parsed.data;
  try {
    const { rows } = await adminPool.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE email = $1 AND is_active = TRUE`,
      [email]
    );
    let user = null;
    for (const candidate of rows) {
      // eslint-disable-next-line no-await-in-loop
      if (await bcrypt.compare(password, candidate.password_hash)) {
        user = candidate;
        break;
      }
    }
    if (!user) return res.status(401).json({ error: 'invalid_credentials' });
    if (!user.is_email_verified) return res.status(403).json({ error: 'email_not_verified' });

    const accessToken = signAccessToken(user);
    const refresh = await issueRefreshToken(adminPool, {
      userId: user.id,
      tenantId: user.tenant_id,
      userType: 'tenant',
      userAgent: req.headers['user-agent'] || null,
      ip: req.ip || null,
    });
    await adminPool.query(`UPDATE anvatrix.users SET last_login_at = now() WHERE id = $1`, [user.id]);

    res.json({
      access_token: accessToken,
      refresh_token: refresh.token,
      refresh_expires_at: refresh.expiresAt,
      user: publicUser(user),
    });
  } catch (e) {
    next(e);
  }
});

// ── signup (admin-created users) ───────────────────────────────────────────────

const signupSchema = z
  .object({
    name: z.string().min(1).max(120),
    email: lowerEmail,
    mobile: z.string().min(6).max(20),
    role: z.enum(['admin', 'manager', 'user']).default('user'),
    partner_type: z.enum(['employee', 'partner']).default('employee'),
    emp_code: z.string().max(50).optional(),
    branch_id: z.string().uuid().optional(),
    department_id: z.string().uuid().optional(),
    designation_id: z.string().uuid().optional(),
    is_crm_user: z.boolean().default(false),
    // Payroll V2 onboarding fields. Salary itself is never written to
    // users.monthly_salary; a supplied basis/rate pair creates version 1 of the
    // employee's effective-dated compensation contract in the same transaction.
    pay_basis: z.enum(['monthly', 'daily']).optional(),
    rate_amount: z.number().positive().max(1e11).optional(),
    payroll_group_id: z.string().uuid().nullable().optional(),
    compensation_effective_from: isoDate.optional(),
    compensation_reason: z.string().trim().min(1).max(1000).optional(),
    pf_applicable: z.boolean().optional(),
    esi_applicable: z.boolean().optional(),
  })
  .superRefine((val, ctx) => {
    if (val.partner_type === 'employee' && !val.emp_code) {
      ctx.addIssue({ code: z.ZodIssueCode.custom, path: ['emp_code'], message: 'emp_code is required for employees' });
    }
    if ((val.pay_basis === undefined) !== (val.rate_amount === undefined)) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: val.pay_basis === undefined ? ['pay_basis'] : ['rate_amount'],
        message: 'pay_basis and rate_amount must be supplied together',
      });
    }
    const hasCompensation = val.pay_basis !== undefined && val.rate_amount !== undefined;
    if (!hasCompensation && (val.compensation_effective_from !== undefined
      || val.compensation_reason !== undefined)) {
      ctx.addIssue({
        code: z.ZodIssueCode.custom,
        path: ['pay_basis'],
        message: 'compensation metadata requires pay_basis and rate_amount',
      });
    }
  });

// Signup predates the optional HR/payroll migrations and must remain usable
// during an owner-run deploy window. Probe the exact optional relations/columns
// once, then build the INSERT only from columns that actually exist. A request
// that explicitly opts into payroll data is gated below instead of falling
// through to an undefined-column/relation 500.
async function signupPayrollCapabilities(db) {
  const { rows } = await db.query(
    `SELECT
       EXISTS (
         SELECT 1 FROM information_schema.columns
          WHERE table_schema = 'anvatrix' AND table_name = 'users'
            AND column_name = 'payroll_group_id'
       ) AS user_payroll_group,
       EXISTS (
         SELECT 1 FROM information_schema.columns
          WHERE table_schema = 'anvatrix' AND table_name = 'users'
            AND column_name = 'pf_applicable'
       ) AS user_pf_applicable,
       EXISTS (
         SELECT 1 FROM information_schema.columns
          WHERE table_schema = 'anvatrix' AND table_name = 'users'
            AND column_name = 'esi_applicable'
       ) AS user_esi_applicable,
       to_regclass('anvatrix.payroll_groups') AS payroll_groups,
       to_regclass('anvatrix.employee_compensation_versions') AS compensation`
  );
  const row = rows[0] || {};
  return {
    userPayrollGroup: row.user_payroll_group === true,
    userPfApplicable: row.user_pf_applicable === true,
    userEsiApplicable: row.user_esi_applicable === true,
    payrollGroups: row.payroll_groups != null,
    compensation: row.compensation != null,
  };
}

// Create a user inside the caller's tenant. The new user starts unverified with a
// placeholder password (`<FirstName>@123`); they activate by clicking the email
// link and choosing their own password.
router.post('/signup', authRequired, requireRole('super_admin', 'admin'), tenantContext, async (req, res, next) => {
  const parsed = signupSchema.safeParse(req.body);
  if (!parsed.success) {
    return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
  }
  const data = parsed.data;

  // An admin cannot mint another admin; only a super_admin can.
  if (data.role === 'admin' && req.auth.role !== 'super_admin') {
    return res.status(403).json({ error: 'forbidden_role' });
  }

  // A manager MUST have a branch — otherwise scope.js sends them to 'own' scope and they
  // cannot see their branch's customers / users / leave (the recurring no-branch bug class). Reject
  // at creation so a manager is never provisioned blind. (Policy: Vipin, 2026-06-19.)
  if (data.role === 'manager' && !data.branch_id) {
    return res.status(422).json({ error: 'manager_without_branch' });
  }

  const defaultPassword = `${firstName(data.name)}@123`;
  try {
    // Plan-limit gate: a tenant at its plan's max_users gets a 402 (upgrade prompt).
    await assertUserCapacity(req.db, req.auth.tenantId);

    // HR placement (Day-46): department/designation must be ACTIVE rows of THIS tenant
    // (req.db → RLS; a foreign id isn't found) AND coherent — the department in the new
    // user's branch, the designation in that department. Postgres FK checks BYPASS RLS,
    // so without this an admin could link a foreign-tenant dept/designation (a leak).
    if (data.branch_id) {
      const { rows: b } = await req.db.query(
        `SELECT 1 FROM anvatrix.branches WHERE id = $1 AND is_active`,
        [data.branch_id]
      );
      if (!b.length) return res.status(400).json({ error: 'invalid_branch' });
    }
    if (data.department_id) {
      const { rows: d } = await req.db.query(
        `SELECT branch_id FROM anvatrix.departments WHERE id = $1 AND is_active`,
        [data.department_id]
      );
      if (!d.length) return res.status(400).json({ error: 'invalid_department' });
      if (d[0].branch_id !== (data.branch_id ? data.branch_id.toLowerCase() : null)) {
        return res.status(409).json({ error: 'department_branch_mismatch' });
      }
    }
    if (data.designation_id) {
      const { rows: g } = await req.db.query(
        `SELECT department_id FROM anvatrix.designations WHERE id = $1 AND is_active`,
        [data.designation_id]
      );
      if (!g.length) return res.status(400).json({ error: 'invalid_designation' });
      if (g[0].department_id !==
          (data.department_id ? data.department_id.toLowerCase() : null)) {
        return res.status(409).json({ error: 'designation_department_mismatch' });
      }
    }

    const hasCompensation = data.pay_basis !== undefined && data.rate_amount !== undefined;
    const payrollCaps = await signupPayrollCapabilities(req.db);
    if (hasCompensation && !payrollCaps.compensation) {
      return res.status(503).json({ error: 'compensation_not_migrated' });
    }
    // The V2 resolver reads the employee override + both statutory flags even
    // when this invite leaves their values at defaults. Do not create a
    // partially-payroll-enabled employee that the run resolver cannot read.
    if ((hasCompensation || data.payroll_group_id != null)
        && (!payrollCaps.payrollGroups || !payrollCaps.userPayrollGroup)) {
      return res.status(503).json({ error: 'payroll_group_assignment_not_migrated' });
    }
    if ((hasCompensation || data.pf_applicable !== undefined || data.esi_applicable !== undefined)
        && (!payrollCaps.userPfApplicable || !payrollCaps.userEsiApplicable)) {
      return res.status(503).json({ error: 'statutory_profile_not_migrated' });
    }
    if (data.payroll_group_id) {
      const { rows: groups } = await req.db.query(
        `SELECT id FROM anvatrix.payroll_groups
          WHERE tenant_id = $1 AND id = $2 AND is_active`,
        [req.auth.tenantId, data.payroll_group_id]
      );
      if (!groups.length) return res.status(400).json({ error: 'invalid_payroll_group' });
    }

    const passwordHash = await bcrypt.hash(defaultPassword, BCRYPT_ROUNDS);
    const insertColumns = [
      'tenant_id', 'branch_id', 'department_id', 'designation_id', 'role', 'name',
      'mobile', 'email', 'password_hash', 'emp_code', 'partner_type', 'is_crm_user',
      'is_email_verified',
    ];
    const insertValues = [
      req.auth.tenantId,
      data.branch_id || null,
      data.department_id || null,
      data.designation_id || null,
      data.role,
      data.name,
      data.mobile,
      data.email,
      passwordHash,
      data.emp_code || null,
      data.partner_type,
      data.is_crm_user,
      false,
    ];
    const addOptionalUserColumn = (column, value) => {
      insertColumns.push(column);
      insertValues.push(value);
    };
    if (payrollCaps.userPayrollGroup) {
      addOptionalUserColumn('payroll_group_id', data.payroll_group_id || null);
    }
    if (payrollCaps.userPfApplicable) {
      addOptionalUserColumn('pf_applicable', data.pf_applicable ?? true);
    }
    if (payrollCaps.userEsiApplicable) {
      addOptionalUserColumn('esi_applicable', data.esi_applicable ?? true);
    }

    const { rows } = await req.db.query(
      `INSERT INTO anvatrix.users
         (${insertColumns.join(', ')})
       VALUES (${insertValues.map((_, index) => `$${index + 1}`).join(', ')})
       RETURNING ${USER_COLS}`,
      insertValues
    );
    const user = rows[0];

    let compensation = null;
    if (hasCompensation) {
      const { rows: compensationRows } = await req.db.query(
        `INSERT INTO anvatrix.employee_compensation_versions
           (tenant_id, user_id, version, effective_from, pay_basis, rate_amount,
            payroll_group_id, reason, source, created_by)
         VALUES ($1,$2,1,COALESCE($3::date,CURRENT_DATE),$4,$5,$6,$7,'manual',$8)
         RETURNING id, user_id, version,
                   to_char(effective_from,'YYYY-MM-DD') AS effective_from,
                   to_char(effective_to,'YYYY-MM-DD') AS effective_to,
                   pay_basis, rate_amount, payroll_group_id, reason, source,
                   created_by, created_at`,
        [req.auth.tenantId, user.id, data.compensation_effective_from ?? null,
          data.pay_basis, data.rate_amount, data.payroll_group_id ?? null,
          data.compensation_reason || 'Set during employee invite', req.auth.userId]
      );
      compensation = compensationRows[0];
    }

    // Issue a hashed, expiring verification token.
    const rawToken = randomToken();
    await req.db.query(
      `INSERT INTO anvatrix.email_verification_tokens (tenant_id, user_id, token_hash, expires_at)
       VALUES ($1, $2, $3, $4)`,
      [req.auth.tenantId, user.id, sha256(rawToken), hoursFromNow(VERIFY_TTL_HOURS)]
    );

    const link = `${config.apiBaseUrl}/auth/verify?token=${rawToken}`;
    let emailed = false;
    try {
      const result = await sendVerificationEmail(user.email, user.name, link);
      emailed = !(result && result.skipped);
    } catch (mailErr) {
      logger.warn({ err: mailErr.message }, '[auth] verification email failed to send');
    }

    const body = { ok: true, user: publicUser(user), emailed };
    if (compensation) body.compensation = compensation;
    // When email can't be delivered (e.g. SMTP off in dev), hand the admin the
    // fallbacks so onboarding isn't blocked.
    if (!emailed) {
      body.verification_link = link;
      body.default_password = defaultPassword;
    }
    res.status(201).json(body);
  } catch (e) {
    if (e instanceof PlanLimitError) {
      return res.status(402).json({
        error: 'plan_limit_reached', resource: e.resource, limit: e.limit, current: e.current,
      });
    }
    if (e.code === '23505') {
      const field = /email/.test(e.constraint || '')
        ? 'email'
        : /mobile/.test(e.constraint || '')
          ? 'mobile'
          : /emp_code/.test(e.constraint || '')
            ? 'emp_code'
            : 'field';
      return res.status(409).json({ error: 'duplicate', field });
    }
    next(e);
  }
});

// ── email verification ─────────────────────────────────────────────────────────

// Landing page for the link in the verification email. Pre-checks the token so we
// can show a friendly "expired" page before the user types a password.
router.get('/verify', async (req, res) => {
  const token = String(req.query.token || '');
  if (!token) return res.status(400).send(messagePage('Invalid link', 'This verification link is missing its token.', false));
  try {
    const { rows } = await adminPool.query(
      `SELECT 1 FROM anvatrix.email_verification_tokens
        WHERE token_hash = $1 AND used_at IS NULL AND expires_at > now()`,
      [sha256(token)]
    );
    if (rows.length === 0) {
      return res.status(410).send(messagePage('Link expired', 'This verification link is invalid or has expired. Ask your admin to resend it.', false));
    }
  } catch (e) {
    return res.status(503).send(messagePage('Service unavailable', 'Please try again in a moment.', false));
  }
  res.send(
    passwordFormPage({
      heading: 'Verify your account',
      intro: 'Set a password to activate your Anvatrix CRM account.',
      action: '/auth/verify-confirm',
      token,
      nonce: res.locals.cspNonce,
    })
  );
});

const confirmSchema = z.object({ token: z.string().min(1), password: z.string().min(8).max(200) });

router.post('/verify-confirm', sensitiveLimiter, async (req, res, next) => {
  const parsed = confirmSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const { token, password } = parsed.data;
  try {
    const { rows } = await adminPool.query(
      `SELECT id, user_id FROM anvatrix.email_verification_tokens
        WHERE token_hash = $1 AND used_at IS NULL AND expires_at > now()`,
      [sha256(token)]
    );
    const row = rows[0];
    if (!row) return res.status(400).json({ error: 'invalid_or_expired' });

    const passwordHash = await bcrypt.hash(password, BCRYPT_ROUNDS);
    await adminPool.query(
      `UPDATE anvatrix.users SET password_hash = $1, is_email_verified = TRUE WHERE id = $2`,
      [passwordHash, row.user_id]
    );
    await adminPool.query(`UPDATE anvatrix.email_verification_tokens SET used_at = now() WHERE id = $1`, [row.id]);
    res.json({ ok: true });
  } catch (e) {
    next(e);
  }
});

// ── password reset ──────────────────────────────────────────────────────────────

const forgotSchema = z.object({ email: lowerEmail });

// Always responds ok — never reveals whether the email exists (anti-enumeration).
router.post('/forgot-password', sensitiveLimiter, async (req, res) => {
  const parsed = forgotSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const { email } = parsed.data;
  try {
    const { rows } = await adminPool.query(
      `SELECT id, tenant_id, name, email FROM anvatrix.users WHERE email = $1 AND is_active = TRUE`,
      [email]
    );
    for (const user of rows) {
      const rawToken = randomToken();
      // eslint-disable-next-line no-await-in-loop
      await adminPool.query(
        `INSERT INTO anvatrix.password_reset_tokens (tenant_id, user_id, token_hash, expires_at)
         VALUES ($1, $2, $3, $4)`,
        [user.tenant_id, user.id, sha256(rawToken), hoursFromNow(RESET_TTL_HOURS)]
      );
      const link = `${config.apiBaseUrl}/auth/reset?token=${rawToken}`;
      try {
        // eslint-disable-next-line no-await-in-loop
        await sendResetPasswordEmail(user.email, user.name, link);
      } catch (mailErr) {
        logger.warn({ err: mailErr.message }, '[auth] reset email failed to send');
      }
    }
  } catch (e) {
    logger.error({ err: e.message }, '[auth] forgot-password failed');
  }
  res.json({ ok: true });
});

router.get('/reset', async (req, res) => {
  const token = String(req.query.token || '');
  if (!token) return res.status(400).send(messagePage('Invalid link', 'This reset link is missing its token.', false));
  try {
    const { rows } = await adminPool.query(
      `SELECT 1 FROM anvatrix.password_reset_tokens
        WHERE token_hash = $1 AND used_at IS NULL AND expires_at > now()`,
      [sha256(token)]
    );
    if (rows.length === 0) {
      return res.status(410).send(messagePage('Link expired', 'This password reset link is invalid or has expired. Request a new one from the app.', false));
    }
  } catch (e) {
    return res.status(503).send(messagePage('Service unavailable', 'Please try again in a moment.', false));
  }
  res.send(
    passwordFormPage({
      heading: 'Choose a new password',
      intro: 'Enter a new password for your Anvatrix CRM account.',
      action: '/auth/reset-confirm',
      token,
      nonce: res.locals.cspNonce,
    })
  );
});

// Resets the password, bumps token_version, and revokes outstanding refresh
// tokens so every existing session is invalidated.
router.post('/reset-confirm', sensitiveLimiter, async (req, res, next) => {
  const parsed = confirmSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const { token, password } = parsed.data;
  let client;
  let settled = false;
  try {
    const passwordHash = await bcrypt.hash(password, BCRYPT_ROUNDS);
    client = await adminPool.connect();
    await client.query('BEGIN');
    const { rows } = await client.query(
      `SELECT id, tenant_id, user_id FROM anvatrix.password_reset_tokens
        WHERE token_hash = $1 AND used_at IS NULL AND expires_at > now()
        FOR UPDATE`,
      [sha256(token)]
    );
    const row = rows[0];
    if (!row) {
      await client.query('ROLLBACK'); settled = true;
      return res.status(400).json({ error: 'invalid_or_expired' });
    }
    await client.query(
      `UPDATE anvatrix.users
          SET password_hash = $1, token_version = token_version + 1, is_email_verified = TRUE
        WHERE id = $2 AND tenant_id=$3`,
      [passwordHash, row.user_id, row.tenant_id]
    );
    await client.query(`UPDATE anvatrix.password_reset_tokens SET used_at = now() WHERE id = $1`, [row.id]);
    await client.query(
      `UPDATE anvatrix.refresh_tokens
          SET revoked_at = now(), revoked_reason = 'password_reset'
        WHERE user_id = $1 AND tenant_id=$2 AND revoked_at IS NULL`,
      [row.user_id, row.tenant_id]
    );
    await revokeMobileDeviceCredentials(client, {
      tenantId: row.tenant_id,
      userId: row.user_id,
      reason: 'password_reset',
      healthStatus: 'token_expired',
    });
    await client.query('COMMIT'); settled = true;
    invalidatePurposeTokenRevalidation(row.user_id);
    res.json({ ok: true });
  } catch (e) {
    if (client && !settled) await client.query('ROLLBACK').catch(() => {});
    next(e);
  } finally {
    if (client) client.release();
  }
});

// ── session: me / refresh / logout ───────────────────────────────────────────────

router.get('/me', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE id = $1`,
      [req.auth.userId]
    );
    if (rows.length === 0) return res.status(404).json({ error: 'not_found' });
    res.json({ user: publicUser(rows[0]) });
  } catch (e) {
    next(e);
  }
});

const updateMeSchema = z
  .object({
    name: z.string().trim().min(1).max(120),
    mobile: z.string().trim().min(6).max(20),
    // Profile photo: a public URL under OUR R2 bucket (validated below), or null to clear.
    avatar_url: z.string().url().max(600).nullable(),
    // Office-SIM-only call tracking: a privacy-safe MIRROR of the agent's choice.
    // label is a display string ("Airtel · SIM 1 · ••3344"), never a raw hardware id —
    // null clears it. status is the agent's current office-SIM state (audit / admin).
    office_sim_label: z.string().trim().min(1).max(120).nullable(),
    office_sim_status: z
      .enum(['selected_present', 'selected_absent', 'unset', 'no_permission', 'disabled'])
      .nullable(),
  })
  .partial()
  .strict();

// Self-service profile edit (apptask Day-28 T2). Any signed-in user updates their OWN
// name / mobile — no role gate; the row is pinned to req.auth.userId, so a user can
// never touch anyone else here (that's what /v1/users PATCH is for, admin-gated).
router.patch('/me', authRequired, tenantContext, async (req, res, next) => {
  const parsed = updateMeSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const data = parsed.data;
  if (Object.keys(data).length === 0) return res.status(400).json({ error: 'empty_update' });
  // An avatar_url, when set, MUST point at THIS user's own avatar path in our public bucket
  // (never an external/inline URL, nor another user's object).
  if (data.avatar_url != null
      && !r2.isOwnTenantPublicUrl(data.avatar_url, { tenantId: req.auth.tenantId, purpose: 'avatar', scope: req.auth.userId })) {
    return res.status(400).json({ error: 'invalid_body' });
  }
  const sets = [];
  const params = [];
  const add = (c, v) => { params.push(v); sets.push(`${c} = $${params.length}`); };
  if (data.name !== undefined) add('name', data.name);
  if (data.mobile !== undefined) add('mobile', data.mobile);
  if (data.avatar_url !== undefined) add('avatar_url', data.avatar_url);
  if (data.office_sim_label !== undefined) add('office_sim_label', data.office_sim_label);
  if (data.office_sim_status !== undefined) add('office_sim_status', data.office_sim_status);
  params.push(req.auth.userId);
  try {
    await req.db.query(
      `UPDATE anvatrix.users SET ${sets.join(', ')} WHERE id = $${params.length}`,
      params
    );
    const { rows } = await req.db.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE id = $1`,
      [req.auth.userId]
    );
    res.json({ user: publicUser(rows[0]) });
  } catch (e) {
    if (e.code === '23505') {
      return res.status(409).json({
        error: 'duplicate',
        field: /mobile/.test(e.constraint || '') ? 'mobile' : 'field',
      });
    }
    next(e);
  }
});

const refreshSchema = z.object({ refresh_token: z.string().min(1) });

router.post('/refresh', sensitiveLimiter, async (req, res, next) => {
  const parsed = refreshSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  try {
    // Day 183 — apply the tenant's IP allowlist to the refresh BEFORE rotating, so a blocked IP can't
    // re-mint access tokens (and we don't consume the rotation chain from a disallowed network). Peek the
    // token's owner; platform tokens (no tenant) and reuse attempts (already revoked) skip the gate and
    // fall through to the normal rotate handling.
    const owner = await peekRefreshToken(adminPool, parsed.data.refresh_token);
    if (owner && owner.tenant_id && !owner.revoked_at) {
      const security = await tenantSecurity.getSecurity(owner.tenant_id);
      if (!tenantSecurity.ipAllowed(security.ipAllowlist, req.ip)) {
        return res.status(403).json({ error: 'ip_not_allowed' });
      }
    }
    const result = await rotateRefreshToken(adminPool, parsed.data.refresh_token, {
      userAgent: req.headers['user-agent'] || null,
      ip: req.ip || null,
    });
    if (!result.ok) return res.status(401).json({ error: result.reason });

    const { rows } = await adminPool.query(
      `SELECT ${USER_COLS} FROM anvatrix.users WHERE id = $1 AND is_active = TRUE`,
      [result.userId]
    );
    const user = rows[0];
    if (!user) return res.status(401).json({ error: 'user_inactive' });

    res.json({
      access_token: signAccessToken(user),
      refresh_token: result.token,
      refresh_expires_at: result.expiresAt,
      user: publicUser(user),
    });
  } catch (e) {
    next(e);
  }
});

router.post('/logout', async (req, res, next) => {
  const parsed = refreshSchema.safeParse(req.body);
  if (!parsed.success) return res.json({ ok: true }); // logout is idempotent/best-effort
  const client = await adminPool.connect().catch((error) => {
    logger.warn({ err: error.message }, '[auth] logout DB connection failed');
    return null;
  });
  if (!client) return res.json({ ok: true });
  let settled = false;
  let revokedUserId = null;
  try {
    await client.query('BEGIN');
    // Serialize retries so an idempotent logout cannot bump token_version twice.
    const owner = (await client.query(
      `SELECT tenant_id, user_id, user_type, revoked_at
         FROM anvatrix.refresh_tokens
        WHERE token_hash=$1
        FOR UPDATE`,
      [sha256(parsed.data.refresh_token)]
    )).rows[0];
    await revokeRefreshToken(client, parsed.data.refresh_token, 'logout');

    // Background purpose tokens do not use the rotating foreground refresh token. Explicit logout
    // must therefore bump their version and revoke all installation credentials for the old user.
    if (owner && !owner.revoked_at && owner.user_type === 'tenant'
        && owner.tenant_id && owner.user_id) {
      const updated = await client.query(
        `UPDATE anvatrix.users
            SET token_version=token_version+1
          WHERE id=$1 AND tenant_id=$2
          RETURNING id`,
        [owner.user_id, owner.tenant_id]
      );
      if (updated.rowCount > 0) {
        revokedUserId = owner.user_id;
        await revokeMobileDeviceCredentials(client, {
          tenantId: owner.tenant_id,
          userId: owner.user_id,
          reason: 'explicit_logout',
          healthStatus: 'stopped_by_user',
        });
      }
    }
    await client.query('COMMIT');
    settled = true;
    invalidatePurposeTokenRevalidation(revokedUserId);
  } catch (e) {
    if (!settled) await client.query('ROLLBACK').catch(() => {});
    logger.warn({ err: e.message }, '[auth] logout revoke failed');
  } finally {
    client.release();
  }
  res.json({ ok: true });
});

// ── Self-serve signup: EMAIL OTP (Sprint 8, Day 36) ─────────────────────────────
// Pre-auth (no tenant yet). A 6-digit code is EMAILED (real, same SMTP as verify/reset
// — NO SMS/MSG91) and its sha256 stored in otp_verifications, keyed by email. Verifying
// it proves the email is owned (doubles as email verification). adminPool (platform).
const otpSendSchema = z.object({
  email: z.string().email(),
  name: z.string().max(120).optional(),
});

router.post('/otp/send', sensitiveLimiter, async (req, res) => {
  const parsed = otpSendSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const email = parsed.data.email.toLowerCase();
  const name = parsed.data.name;
  try {
    // Resend rate-limit: <= 1 per 30s AND <= 5 per 15min per email (anti email-bomb).
    const recent = await adminPool.query(
      `SELECT count(*)::int AS n, max(created_at) AS last
         FROM anvatrix.otp_verifications
        WHERE email = $1 AND created_at > now() - interval '15 minutes'`,
      [email]
    );
    const { n, last } = recent.rows[0];
    if (last && Date.now() - new Date(last).getTime() < 30000) {
      return res.status(429).json({ error: 'otp_too_soon' });
    }
    if (n >= 5) return res.status(429).json({ error: 'otp_rate_limited' });

    const code = crypto.randomInt(0, 1000000).toString().padStart(6, '0');
    await adminPool.query(
      `INSERT INTO anvatrix.otp_verifications (email, code_hash, expires_at)
       VALUES ($1, $2, now() + interval '10 minutes')`,
      [email, sha256(code)]
    );
    if (mailEnabled()) await sendOtpEmail(email, name, code);
    // Dev convenience ONLY — the code is NEVER returned in the response.
    if (!config.isProd) logger.info({ email, code }, '[otp] dev code (email channel)');
    return res.json({ ok: true });
  } catch (e) {
    logger.error({ err: e.message }, '[otp] send failed');
    return res.status(500).json({ error: 'otp_send_failed' });
  }
});

const otpVerifySchema = z.object({
  email: z.string().email(),
  code: z.string().regex(/^\d{6}$/),
});

router.post('/otp/verify', sensitiveLimiter, async (req, res) => {
  const parsed = otpVerifySchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const email = parsed.data.email.toLowerCase();
  const { code } = parsed.data;
  try {
    const { rows } = await adminPool.query(
      `SELECT id, code_hash, attempts FROM anvatrix.otp_verifications
        WHERE email = $1 AND used_at IS NULL AND expires_at > now()
        ORDER BY created_at DESC LIMIT 1`,
      [email]
    );
    if (rows.length === 0) return res.status(400).json({ error: 'otp_expired' });
    const row = rows[0];
    // Brute-force cap: on the 3rd wrong attempt, burn the code (force a fresh send).
    if (row.attempts >= 3) {
      await adminPool.query(`UPDATE anvatrix.otp_verifications SET used_at = now() WHERE id = $1`, [row.id]);
      return res.status(429).json({ error: 'otp_too_many_attempts' });
    }
    if (sha256(code) !== row.code_hash) {
      await adminPool.query(
        `UPDATE anvatrix.otp_verifications SET attempts = attempts + 1 WHERE id = $1`,
        [row.id]
      );
      return res.status(400).json({ error: 'otp_invalid', attempts_left: Math.max(0, 2 - row.attempts) });
    }
    // Correct → burn the code so it can't be replayed.
    await adminPool.query(`UPDATE anvatrix.otp_verifications SET used_at = now() WHERE id = $1`, [row.id]);
    return res.json({ ok: true, verified: true, email });
  } catch (e) {
    logger.error({ err: e.message }, '[otp] verify failed');
    return res.status(500).json({ error: 'otp_verify_failed' });
  }
});

// ── Self-serve tenant provisioning (Day 39 · §7.1.5) ────────────────────────────
// Public, pre-auth, ONE atomic txn (services/provisionTenant.js). Free + the 7-day
// Starter trial BOTH provision immediately, card-free (Razorpay deferred to in-app
// upgrade). Edu-tech is rejected (DPDP child-consent ship-block, §10.2.1).
const provisionLimiter = rateLimit({
  windowMs: 60 * 60 * 1000, // 1 hour
  // §7.1.5: 5 signups/hour/IP in prod. Relaxed under the test suite (all calls share
  // one IP, 127.0.0.1) so the many provision tests don't trip the limiter with a 429.
  max: config.isTest ? 100000 : 5,
  standardHeaders: true,
  legacyHeaders: false,
  message: { error: 'too_many_requests' },
});

// The Terms/Privacy version the signup form presents. Bump when the policy pages change
// so each tenant's consent record pins the exact version they agreed to (DPDP §10.11).
const TERMS_VERSION = 'v1.0';

const provisionSchema = z.object({
  company: z.string().min(1).max(120),
  city: z.string().max(100).optional(),
  state_code: z.string().max(4).optional(),
  gstin: z.string().max(15).optional(),
  employee_band: z.string().max(20).optional(),
  name: z.string().min(1).max(120),
  mobile: z.string().min(10).max(20),
  email: z.string().email(),
  password: z.string().min(8).max(72), // matches the UI cap + bcrypt's 72-byte limit
  industry_key: z.enum(['real_estate', 'loan_dsa', 'jewellery', 'edutech']), // edutech enabled 2026-06-16 per owner decision — DPDP §10.2.1 child-data parental-consent UX NOT yet built (accepted risk); jewellery 2026-06-11
  plan_key: z.enum(['free', 'starter']), // starter = 7-day trial; there is NO 'trial' plan code
  // Day 142 (DPDP §13.3) — the tenant (Data Fiduciary) MUST name a Grievance Officer whose
  // contact is published in its privacy policy. Mandatory at signup: required here so a curl
  // that omits them is rejected server-side, exactly like the consent gates below. Stored in
  // tenants.settings; editable later via PATCH /v1/settings.
  grievance_officer_name: z.string().trim().min(1).max(160),
  grievance_officer_email: z.string().trim().email().max(254),
  // DPDP §10.3/§10.11 — consent is captured AND persisted (not UI-only). The two gates
  // MUST be exactly true (z.literal), so a curl that omits them is rejected server-side;
  // marketing is a SEPARATE, default-false opt-in (never bundled, never pre-ticked).
  terms_accepted: z.literal(true),
  data_authority_confirmed: z.literal(true),
  marketing_optin: z.boolean().optional().default(false),
});

router.post('/provision', provisionLimiter, async (req, res, next) => {
  const parsed = provisionSchema.safeParse(req.body);
  if (!parsed.success) return res.status(400).json({ error: 'invalid_body' });
  const d = parsed.data;
  const email = d.email.toLowerCase();
  try {
    // 1. Proof the email was OTP-verified recently (the code is BURNED on verify → key on used_at).
    const otp = await adminPool.query(
      `SELECT 1 FROM anvatrix.otp_verifications
        WHERE email = $1 AND used_at IS NOT NULL AND used_at > now() - interval '30 minutes' LIMIT 1`,
      [email]
    );
    if (!otp.rows.length) return res.status(400).json({ error: 'email_not_verified' });

    // 2. One workspace per email (self-serve). Cross-tenant check on adminPool.
    const exists = await adminPool.query('SELECT 1 FROM anvatrix.users WHERE email = $1 LIMIT 1', [email]);
    if (exists.rows.length) return res.status(409).json({ error: 'email_already_registered' });

    // 3. bcrypt ONLY after the cheap rejections (CPU-DoS guard).
    const passwordHash = await bcrypt.hash(d.password, BCRYPT_ROUNDS);

    // 4. Atomic provision (tenant + branch + super_admin + subscription + template).
    const { user } = await provisionTenant(adminPool, {
      company: d.company,
      billingEmail: email,
      industryKey: d.industry_key,
      planKey: d.plan_key,
      branchCity: d.city,
      branchState: d.state_code,
      // Day 142 — the Grievance Officer lands in tenants.settings at signup (published in the
      // privacy policy; surfaced + editable via /v1/settings). Email lowercased for consistency.
      settings: {
        gstin: d.gstin || null,
        employee_band: d.employee_band || null,
        grievance_officer_name: d.grievance_officer_name,
        grievance_officer_email: d.grievance_officer_email.toLowerCase(),
      },
      admin: { name: d.name, mobile: d.mobile, email, passwordHash },
      consent: { termsVersion: TERMS_VERSION, marketingOptin: d.marketing_optin, ip: req.ip || null },
    });

    // 5. Auto-login — SAME token shape as /auth/login (tokens AFTER commit, on adminPool).
    const accessToken = signAccessToken(user);
    const refresh = await issueRefreshToken(adminPool, {
      userId: user.id,
      tenantId: user.tenant_id,
      userType: 'tenant',
      userAgent: req.headers['user-agent'] || null,
      ip: req.ip || null,
    });
    return res.json({
      access_token: accessToken,
      refresh_token: refresh.token,
      refresh_expires_at: refresh.expiresAt,
      user: publicUser(user),
    });
  } catch (e) {
    if (e.message === 'plan_not_found') return res.status(503).json({ error: 'plan_not_seeded' });
    if (e.message === 'template_not_found') return res.status(503).json({ error: 'template_not_seeded' });
    return next(e);
  }
});

module.exports = router;
