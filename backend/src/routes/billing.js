// ============================================================================
// Anvatrix AI CRM — billing reads (plan catalog + current subscription)  (§7.15)
// ============================================================================
//   GET /v1/billing/plans         the public plan catalog (any member — for the picker)
//   GET /v1/billing/subscription  THIS tenant's current subscription + its plan (admin-tier)
//
// READ-ONLY + account-independent (no Razorpay keys needed). The WRITE flow (create
// customer / subscription / UPI AutoPay / webhooks) lands in Day 32 once the Razorpay
// test keys are in .env. subscription_plans is a GLOBAL (RLS-free) catalog;
// tenant_subscriptions is RLS-scoped, so the per-tenant read is policy-filtered.

const express = require('express');
const { z } = require('zod');

const { config } = require('../config');
const logger = require('../logger');
const { adminPool } = require('../db');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const razorpay = require('../services/razorpay');
const { issueInvoiceForCharge } = require('../services/issueInvoice');
const dunning = require('../services/dunning');
const planRateCache = require('../services/planRateCache');
const planCache = require('../services/planCache');
const { planFor } = require('../services/planLimits');
const mail = require('../mail');

const router = express.Router();

// Number of billing cycles the subscription runs for (Razorpay requires total_count).
// ~10 years of cycles → effectively "until cancelled" without an early auto-expiry.
const TOTAL_COUNT = { monthly: 120, yearly: 10 };

const subscribeSchema = z
  .object({
    // Every PAID plan is self-serve + transparently priced (no "contact sales" tier).
    plan_code: z.enum(['starter', 'growth', 'enterprise']),
    billing_cycle: z.enum(['monthly', 'yearly']),
    seats: z.number().int().min(1).max(1000).optional(),
  })
  .strict();

// Map a Razorpay subscription status → our subscription_status enum.
function mapStatus(rzpStatus) {
  switch (rzpStatus) {
    case 'active':
    case 'charged':
      return 'active';
    case 'pending':
      return 'past_due';
    case 'halted':
      return 'suspended';
    case 'cancelled':
      return 'cancelled';
    case 'completed':
    case 'expired':
      return 'expired';
    case 'paused':
      // Razorpay pause (owner/dashboard-initiated) — treat as suspended, NOT 'trial'
      // (the default would mislabel a previously-active plan as "Pending activation").
      return 'suspended';
    default:
      // 'created' / 'authenticated' — the UPI-AutoPay mandate may be authorized but NO money
      // has been charged yet, so the tenant is NOT paid/active until the first charge lands.
      return 'trial';
  }
}

// A tenant-scoped email alias (plus-addressing) so Razorpay's email-based customer dedup
// cannot merge two tenants that share a billing_email onto one customer / payment instrument.
function tenantScopedEmail(email, tenantId) {
  if (!email || !email.includes('@')) return undefined;
  const [local, domain] = email.split('@');
  return `${local}+t${String(tenantId).replace(/-/g, '').slice(0, 12)}@${domain}`;
}

// NUMERIC → node-pg String; cast to double so the JSON carries a number. limits/features
// are JSONB (returned already parsed).
const PLAN_COLS = `code, name,
  price_monthly::double precision AS price_monthly,
  price_yearly::double precision  AS price_yearly,
  currency, limits, features, is_public, sort_order`;

// ── GET /v1/billing/plans ────────────────────────────────────────────────────
// Every signed-in member can see the catalog (an "upgrade" prompt may surface anywhere).
router.get('/plans', authRequired, tenantContext, async (req, res, next) => {
  try {
    const { rows } = await req.db.query(
      `SELECT ${PLAN_COLS} FROM anvatrix.subscription_plans
        WHERE is_active = TRUE ORDER BY sort_order ASC`
    );
    return res.json({ plans: rows });
  } catch (e) {
    return next(e);
  }
});

// ── GET /v1/billing/subscription ─────────────────────────────────────────────
// The tenant's CURRENT subscription (joined to its plan), or null when none exists yet
// (a fresh tenant before the Day-32 subscribe flow). Admin-tier — billing is admin-managed.
router.get('/subscription', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    try {
      const { rows } = await req.db.query(
        `SELECT s.id, s.status, s.billing_cycle, s.seats,
                s.trial_ends_at, s.current_period_end, s.cancel_at_period_end,
                p.code AS plan_code, p.name AS plan_name,
                p.price_monthly::double precision AS price_monthly,
                p.limits, p.features
           FROM anvatrix.tenant_subscriptions s
           JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
          WHERE s.tenant_id = $1`,
        [req.auth.tenantId]
      );
      return res.json({ subscription: rows[0] || null });
    } catch (e) {
      return next(e);
    }
  });

// GET /v1/billing/usage (Day 202 · docs/DAY202-PLAN.md)
// Tenant-facing LIVE plan-cap consumption on honest, already-existing data — zero DDL.
// Counts use the EXACT predicates the enforcement layer uses on create (planLimits.js):
// seats = users is_active=TRUE vs limits.max_users; leads = customers deleted_at IS NULL vs
// limits.max_leads. null cap = unlimited (Enterprise). WhatsApp numbers deliberately do NOT
// live here — the page reads GET /wa-usage in parallel (ONE source, never re-derived), and
// recording storage likewise comes from GET /v1/calls/storage-summary. All reads on req.db
// (RLS) — a tenant-facing endpoint never touches adminPool.
router.get('/usage', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const tenantId = req.auth.tenantId;
    try {
      const plan = await planFor(req.db, tenantId);
      const { rows: seatRows } = await req.db.query(
        `SELECT count(*)::int AS n FROM anvatrix.users WHERE tenant_id = $1 AND is_active = TRUE`,
        [tenantId]
      );
      const { rows: leadRows } = await req.db.query(
        `SELECT count(*)::int AS n FROM anvatrix.customers WHERE tenant_id = $1 AND deleted_at IS NULL`,
        [tenantId]
      );
      // Subscription context (status + purchased seats). Same active-status set planFor uses.
      const { rows: subRows } = await req.db.query(
        `SELECT s.status, s.seats FROM anvatrix.tenant_subscriptions s
          WHERE s.tenant_id = $1 AND s.status IN ('active', 'trial', 'past_due', 'suspended')
          ORDER BY s.created_at DESC LIMIT 1`,
        [tenantId]
      );
      // The current IST billing month — the page labels itself with this (live counts under
      // any other month's label would lie).
      const { rows: mrows } = await req.db.query(
        "SELECT to_char(now() AT TIME ZONE 'Asia/Kolkata', 'YYYY-MM') AS m"
      );
      const maxUsers = plan.limits && plan.limits.max_users != null ? Number(plan.limits.max_users) : null;
      const maxLeads = plan.limits && plan.limits.max_leads != null ? Number(plan.limits.max_leads) : null;
      return res.json({
        plan_code: plan.code,
        whatsapp_enabled: Boolean(plan.features && plan.features.whatsapp === true),
        period_label: mrows[0].m,
        seats: { used: seatRows[0].n, max: maxUsers },
        leads: { used: leadRows[0].n, max: maxLeads },
        subscription: subRows[0]
          ? { status: subRows[0].status, seats: subRows[0].seats == null ? null : Number(subRows[0].seats) }
          : null,
      });
    } catch (e) {
      return next(e);
    }
  });

// GET /v1/billing/wa-usage?month=YYYY-MM
// Tenant-facing WhatsApp Cloud API usage + ESTIMATED pass-through charges for a month.
// Meta bills per delivered message by recipient market/category. Local sends are recorded
// before Meta's final invoice, so this remains an estimate until delivery/billing reconciliation.
const WA_MONTH_RE = /^\d{4}-(0[1-9]|1[0-2])$/;
const WA_PAID_CATEGORIES = ['marketing', 'utility', 'authentication'];
const WA_PRICING_SOURCE = 'Meta WhatsApp Business Platform rate card';
const WA_PRICING_SOURCE_URL = 'https://whatsappbusiness.com/products/platform-pricing/';
function roundInr(n) {
  return Math.round(Number(n || 0) * 100) / 100;
}
router.get('/wa-usage', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    const tenantId = req.auth.tenantId;
    const month = typeof req.query.month === 'string' && WA_MONTH_RE.test(req.query.month) ? req.query.month : null;
    try {
      // The billing month (first-of-month DATE) in IST — defaults to the current month.
      const { rows: mrow } = await req.db.query(
        month
          ? "SELECT ($1 || '-01')::date AS bm"
          : "SELECT date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata')::date AS bm",
        month ? [month] : []
      );
      const billingMonth = mrow[0].bm;
      const monthLabel = String(billingMonth).slice(0, 7);

      const plan = await planFor(req.db, tenantId);
      const includedRaw = plan.limits ? plan.limits.wa_msgs_per_mo : null;
      const included = includedRaw == null ? null : Number(includedRaw);
      // Free has whatsapp:false (NOT entitled); Enterprise has whatsapp:true + no allowance (unlimited).
      // Keep them DISTINCT — never collapse "not entitled" and "unlimited" into one state.
      const whatsappEnabled = Boolean(plan.features && plan.features.whatsapp === true);

      const { rows: agg } = await req.db.query(
        `SELECT category,
                COUNT(*) FILTER (WHERE cost_inr > 0) AS billable_messages,
                COUNT(*) AS sends,
                COALESCE(SUM(cost_inr),0)::double precision AS cost_inr
           FROM anvatrix.communication_costs
          WHERE tenant_id = $1 AND billing_month = $2
          GROUP BY category`,
        [tenantId, billingMonth]
      );
      const { rows: rateRows } = await req.db.query(
        `SELECT category, currency, rate_inr::double precision AS rate_inr,
                effective_from::text AS effective_from, created_at::text AS created_at
           FROM anvatrix.messaging_rate_cards
          WHERE effective_to IS NULL
          ORDER BY category`
      );
      const rateByCat = {};
      for (const r of rateRows) {
        rateByCat[r.category] = {
          rate: Number(r.rate_inr),
          currency: r.currency || 'INR',
          effectiveFrom: r.effective_from || null,
          createdAt: r.created_at || null,
        };
      }
      const byCat = {};
      for (const r of agg) byCat[r.category] = r;

      let billableTotal = 0;
      let totalCostInr = 0;
      const categories = [];
      for (const cat of WA_PAID_CATEGORIES) {
        const r = byCat[cat];
        const messages = r ? Number(r.billable_messages) : 0;
        const costInr = r ? Number(r.cost_inr) : 0;
        const card = rateByCat[cat];
        billableTotal += messages;
        totalCostInr += costInr;
        categories.push({
          category: cat,
          messages,
          conversations: messages,
          rate_inr: card ? card.rate : null,
          currency: card ? card.currency : 'INR',
          estimated_cost_inr: roundInr(costInr),
        });
      }
      const freeServiceMessages = byCat.service ? Number(byCat.service.sends) : 0;

      const overageMessages = included == null ? 0 : Math.max(0, billableTotal - included);
      const overageInr = billableTotal > 0 ? (totalCostInr * overageMessages) / billableTotal : 0;
      const activeCards = rateRows.filter((r) => WA_PAID_CATEGORIES.includes(r.category));
      const rateCurrency = (activeCards[0] && activeCards[0].currency) || 'INR';
      const ratesEffectiveFrom = activeCards
        .map((r) => r.effective_from)
        .filter(Boolean)
        .sort()
        .at(-1) || null;
      const ratesUpdatedAt = activeCards
        .map((r) => r.created_at)
        .filter(Boolean)
        .sort()
        .at(-1) || null;

      return res.json({
        month: monthLabel,
        estimated: true, // recorded at BSP-accept; final charges reconcile with WhatsApp
        whatsapp_enabled: whatsappEnabled,
        plan_code: plan.code,
        included, // legacy alias
        included_messages: included,
        unlimited: whatsappEnabled && included == null,
        billable_messages: billableTotal,
        billable_conversations: billableTotal,
        free_service_messages: freeServiceMessages,
        overage_messages: overageMessages,
        overage_conversations: overageMessages,
        estimated_meta_charges_inr: roundInr(totalCostInr),
        overage_estimate_inr: roundInr(overageInr),
        pricing_model: 'meta_cloud_api_delivered_message',
        charge_event: 'delivered',
        rate_basis: 'per_delivered_message',
        rate_currency: rateCurrency,
        rates_effective_from: ratesEffectiveFrom,
        rates_updated_at: ratesUpdatedAt,
        pricing_source: WA_PRICING_SOURCE,
        pricing_source_url: WA_PRICING_SOURCE_URL,
        auto_update_note: 'Usage reads active messaging_rate_cards rows; when Meta rate cards are synced, this page updates on refresh.',
        categories,
      });
    } catch (e) {
      return next(e);
    }
  });

// ── POST /v1/billing/subscription ────────────────────────────────────────────
// Admin subscribes the tenant to a paid plan: ensure a Razorpay customer, create the
// Razorpay subscription against the plan's mapped plan_id, UPSERT our row, and return what
// the client needs to open Razorpay Checkout (the UPI-AutoPay mandate is authorized there).
router.post('/subscription', authRequired, tenantContext, requireRole('super_admin', 'admin'),
  async (req, res, next) => {
    if (!razorpay.isConfigured()) return res.status(503).json({ error: 'billing_unconfigured' });
    const parsed = subscribeSchema.safeParse(req.body);
    if (!parsed.success) {
      return res.status(400).json({ error: 'invalid_body', details: parsed.error.flatten() });
    }
    const { plan_code: planCode, billing_cycle: cycle, seats = 1 } = parsed.data;
    const planCol = cycle === 'yearly' ? 'razorpay_plan_id_yearly' : 'razorpay_plan_id_monthly';
    try {
      const { rows: planRows } = await req.db.query(
        `SELECT id, name, ${planCol} AS rzp_plan_id FROM anvatrix.subscription_plans
          WHERE code = $1 AND is_active = TRUE`,
        [planCode]
      );
      const plan = planRows[0];
      if (!plan) return res.status(404).json({ error: 'plan_not_found' });
      if (!plan.rzp_plan_id) return res.status(400).json({ error: 'plan_not_configured' });

      const { rows: tRows } = await req.db.query(
        `SELECT name, billing_email FROM anvatrix.tenants WHERE id = $1`, [req.auth.tenantId]
      );
      const tenant = tRows[0];
      if (!tenant) return res.status(404).json({ error: 'not_found' });

      // Read any existing subscription — to REUSE the Razorpay customer AND to cancel a prior
      // subscription below (Razorpay has no in-place plan change; a 2nd create would otherwise
      // leave the old UPI-AutoPay mandate billing in parallel = a double charge).
      const { rows: subRows } = await req.db.query(
        `SELECT razorpay_customer_id, razorpay_subscription_id, status
           FROM anvatrix.tenant_subscriptions WHERE tenant_id = $1`,
        [req.auth.tenantId]
      );
      const existing = subRows[0];
      let customerId = existing && existing.razorpay_customer_id;
      if (!customerId) {
        // tenantScopedEmail makes the Razorpay customer email unique per tenant so Razorpay's
        // email-based dedup can NEVER alias two tenants onto one customer / payment instrument.
        const customer = await razorpay.createCustomer({
          name: tenant.name || 'Anvatrix tenant',
          email: tenantScopedEmail(tenant.billing_email || req.auth.email, req.auth.tenantId),
          notes: { tenant_id: req.auth.tenantId },
        });
        customerId = customer.id;
      }

      const sub = await razorpay.createSubscription({
        planId: plan.rzp_plan_id,
        customerId,
        totalCount: TOTAL_COUNT[cycle],
        quantity: seats,
        notes: { tenant_id: req.auth.tenantId, plan_code: planCode, billing_cycle: cycle },
      });

      // Cancel the PREVIOUS subscription so it stops billing. Best-effort: an already-
      // cancelled / never-authorized one may reject — log for reconciliation, don't block.
      if (existing && existing.razorpay_subscription_id
          && existing.razorpay_subscription_id !== sub.id
          && !['cancelled', 'expired'].includes(existing.status)) {
        try {
          await razorpay.cancelSubscription(existing.razorpay_subscription_id);
        } catch (cancelErr) {
          (req.log || console).warn?.(
            { err: cancelErr.message, old: existing.razorpay_subscription_id },
            '[billing] could not cancel the previous subscription');
        }
      }

      try {
        await req.db.query(
          `INSERT INTO anvatrix.tenant_subscriptions
             (tenant_id, plan_id, status, billing_cycle, seats,
              razorpay_customer_id, razorpay_subscription_id, razorpay_plan_id, updated_at)
           VALUES ($1,$2,$3,$4,$5,$6,$7,$8, now())
           ON CONFLICT (tenant_id) DO UPDATE SET
             plan_id = EXCLUDED.plan_id, status = EXCLUDED.status, billing_cycle = EXCLUDED.billing_cycle,
             seats = EXCLUDED.seats, razorpay_customer_id = EXCLUDED.razorpay_customer_id,
             razorpay_subscription_id = EXCLUDED.razorpay_subscription_id,
             razorpay_plan_id = EXCLUDED.razorpay_plan_id, updated_at = now()`,
          [req.auth.tenantId, plan.id, mapStatus(sub.status), cycle, seats, customerId, sub.id, plan.rzp_plan_id]
        );
        // Day 204 — invalidate BOTH plan caches after the checkout upsert COMMITs (afterCommit,
        // never inside the txn: a concurrent read-back would re-cache the OLD plan). This also
        // closes the pre-existing planRateCache gap at this write site (it only invalidated on
        // the webhook + dunning paths before).
        req.afterCommit.push(() => {
          planRateCache.invalidate(req.auth.tenantId);
          planCache.invalidate(req.auth.tenantId);
        });
      } catch (dbErr) {
        // We created a Razorpay subscription but couldn't record it — cancel it so it can't
        // become an untracked billable mandate, then surface the error.
        try { await razorpay.cancelSubscription(sub.id); } catch (_) { /* best-effort */ }
        throw dbErr;
      }

      // key_id is the PUBLIC Razorpay key — safe to hand the client for Checkout.
      // checkout_url = OUR Standard-Checkout bridge page (preferred): Razorpay's own
      // rzp.io hosted page (short_url) is not enabled on every account.
      return res.status(201).json({
        key_id: config.razorpay.keyId,
        subscription_id: sub.id,
        short_url: sub.short_url || null,
        checkout_url: `${config.apiBaseUrl}/v1/billing/checkout?sid=${encodeURIComponent(sub.id)}`,
        status: sub.status,
      });
    } catch (e) {
      if (e instanceof razorpay.RazorpayError) {
        return res.status(502).json({ error: 'razorpay_error', message: e.message });
      }
      return next(e);
    }
  });

// ── GET /v1/billing/checkout?sid=sub_… — PUBLIC Standard-Checkout bridge ───────
// Razorpay's own rzp.io hosted page is NOT enabled on this account ("Hosted page is not
// available"); Razorpay's prescribed path is Standard Checkout (checkout.js). This serves a
// tiny branded page that opens Checkout against the ALREADY-created subscription. PUBLIC +
// UNAUTHENTICATED by design — it opens in a fresh tab/browser carrying no bearer token, and
// it exposes only the PUBLIC key_id + a subscription id (paying someone's subscription is
// not an attack). The DB status flip stays with the WEBHOOK below (the source of truth) —
// /checkout/verify is purely a UX confirmation and never writes.
const SID_RE = /^sub_[A-Za-z0-9]{8,40}$/;
router.get('/checkout', async (req, res) => {
  if (!razorpay.isConfigured()) {
    return res.status(503).type('html').send('<h3>Billing is not configured on this server.</h3>');
  }
  const sid = String(req.query.sid || '');
  if (!SID_RE.test(sid)) return res.status(400).type('html').send('<h3>Invalid checkout link.</h3>');
  // Prefill the form with the tenant's CLEAN billing email. The Razorpay CUSTOMER stays the
  // tenant-scoped "+tag" address (the cross-tenant dedup guard) — prefill only fixes what the
  // box DISPLAYS. Cross-tenant single-row read by an unguessable sid → adminPool. Best-effort:
  // a miss (stale sid / re-subscribe overwrote the row) just renders without prefill.
  let prefillEmail = null;
  try {
    const { rows } = await adminPool.query(
      `SELECT t.billing_email FROM anvatrix.tenant_subscriptions s
         JOIN anvatrix.tenants t ON t.id = s.tenant_id
        WHERE s.razorpay_subscription_id = $1 LIMIT 1`,
      [sid]
    );
    prefillEmail = (rows[0] && rows[0].billing_email) || null;
  } catch { /* prefill is cosmetic — never block checkout on it */ }
  // helmet's default CSP would block checkout.js — override for THIS page only, per
  // Razorpay's documented CSP requirements (script/frame/img on razorpay domains).
  res.set('Content-Security-Policy',
    "default-src 'self'; script-src 'unsafe-inline' https://checkout.razorpay.com; "
    + 'frame-src https://api.razorpay.com https://checkout.razorpay.com; '
    + "img-src 'self' data: https://*.razorpay.com; style-src 'unsafe-inline'; "
    + "connect-src 'self' https://api.razorpay.com https://lumberjack.razorpay.com");
  const page = `<!doctype html><html lang="en"><head>
  <meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
  <meta name="robots" content="noindex,nofollow"><title>Complete your payment · Anvatrix</title>
  <script src="https://checkout.razorpay.com/v1/checkout.js"></script></head>
  <body style="margin:0;background:#F1F4F8;font-family:Inter,Arial,sans-serif;color:#14181B">
    <div style="max-width:440px;margin:0 auto;padding:48px 24px">
      <div style="background:#fff;border-radius:16px;padding:32px;box-shadow:0 8px 24px rgba(0,0,0,.04);text-align:center">
        <div style="font-size:22px;font-weight:700;margin-bottom:6px">Anvatrix AI CRM</div>
        <p id="state" style="color:#57636C;font-size:14px;line-height:1.5;margin:0 0 20px">
          Opening secure Razorpay checkout&hellip;</p>
        <button id="pay" style="background:#4B39EF;color:#fff;border:0;cursor:pointer;padding:12px 26px;border-radius:10px;font-weight:600;font-size:15px">
          Pay now</button>
      </div>
      <p style="text-align:center;color:#57636C;font-size:12px;margin-top:16px">
        Payments are processed securely by Razorpay.</p>
    </div>
    <script>
      var state = document.getElementById('state');
      var btn = document.getElementById('pay');
      var rzp = new Razorpay({
        key: ${JSON.stringify(config.razorpay.keyId)},
        subscription_id: ${JSON.stringify(sid)},
        name: 'Anvatrix AI CRM',
        description: 'Subscription payment',
        theme: { color: '#4B39EF' },
        ${prefillEmail ? `prefill: { email: ${JSON.stringify(prefillEmail)} },` : ''}
        handler: function (resp) {
          state.textContent = 'Verifying your payment\\u2026';
          btn.style.display = 'none';
          fetch('/v1/billing/checkout/verify', {
            method: 'POST',
            headers: { 'content-type': 'application/json' },
            body: JSON.stringify(resp)
          }).then(function (r) { return r.json(); }).then(function (j) {
            if (j && j.verified) {
              state.innerHTML = '<b style="color:#1B9E5A">Payment received!</b><br>'
                + 'Your plan activates within a minute \\u2014 you can close this tab and return to the app.';
            } else {
              state.innerHTML = 'Payment captured \\u2014 final confirmation is on its way. '
                + 'You can close this tab and check the app in a minute.';
            }
          }).catch(function () {
            state.innerHTML = 'Payment captured \\u2014 final confirmation is on its way. '
              + 'You can close this tab and check the app in a minute.';
          });
        },
        modal: { ondismiss: function () {
          state.textContent = 'Checkout was closed before payment \\u2014 tap Pay now to try again.';
          btn.style.display = '';
        } }
      });
      btn.onclick = function () {
        state.textContent = 'Opening secure Razorpay checkout\\u2026';
        rzp.open();
      };
      rzp.open();
    </script>
  </body></html>`;
  return res.status(200).type('html').send(page);
});

// ── POST /v1/billing/checkout/verify — Standard-Checkout success confirmation ──
// HMAC-SHA256(payment_id|subscription_id, KEY_SECRET) — see razorpay.verifyCheckoutSignature.
// PUBLIC (the page above posts it without a JWT). NEVER writes the DB: the authoritative
// status change arrives via the signed webhook (subscription.activated / .charged).
router.post('/checkout/verify', (req, res) => {
  if (!razorpay.isConfigured()) return res.status(503).json({ error: 'billing_unconfigured' });
  const b = req.body || {};
  const ok = razorpay.verifyCheckoutSignature(
    b.razorpay_payment_id, b.razorpay_subscription_id, b.razorpay_signature
  );
  if (!ok) return res.status(400).json({ verified: false, error: 'invalid_signature' });
  return res.json({ verified: true });
});

// ── POST /v1/billing/webhook ──────────────────────────────────────────────────
// Razorpay → us. NO auth (Razorpay can't send a JWT) — secured by the HMAC signature over
// the RAW body. Updates the subscription status by razorpay_subscription_id (cross-tenant →
// adminPool). Razorpay delivery is at-least-once and NOT order-guaranteed, so the UPDATE
// guards against a stale/re-delivered 'active' event RESURRECTING a terminal (cancelled/
// expired) subscription — a non-paying tenant must not be flipped back to active.
router.post('/webhook', async (req, res) => {
  const signature = req.get('x-razorpay-signature');
  // A MISSING webhook secret must NOT be reported like a bad signature: Razorpay treats a
  // 4xx as permanent and stops retrying, silently dropping EVERY billing event (activated/
  // charged/cancelled). Return 503 so Razorpay retries once the secret is restored.
  if (!razorpay.webhookConfigured()) {
    logger.error('[billing] RAZORPAY_WEBHOOK_SECRET unset — cannot verify webhook; returning 503 so Razorpay retries (events not dropped)');
    return res.status(503).json({ error: 'webhook_not_configured' });
  }
  if (!razorpay.verifyWebhookSignature(req.rawBody, signature)) {
    return res.status(400).json({ error: 'invalid_signature' });
  }
  const sub = req.body && req.body.payload && req.body.payload.subscription
    && req.body.payload.subscription.entity;
  if (!sub || !sub.id) return res.json({ ok: true, ignored: true }); // not a subscription event
  const newStatus = mapStatus(sub.status);
  try {
    // Resurrection guard: a TERMINAL row (cancelled/expired) is final — block EVERY
    // transition out of it, not just incoming 'active'. Razorpay delivery is at-least-once
    // and out-of-order, so a stale halted/pending/active redelivery arriving after the
    // terminal event must NOT revive a non-paying tenant to a recoverable state.
    await adminPool.query(
      `UPDATE anvatrix.tenant_subscriptions
          SET status = $1,
              current_period_end = COALESCE(to_timestamp($2::double precision), current_period_end),
              updated_at = now()
        WHERE razorpay_subscription_id = $3
          AND status NOT IN ('cancelled', 'expired')
          -- F2: never DEMOTE a healthy active (paid) sub to 'trial' on an out-of-order redelivery of
          -- an earlier-lifecycle event (mapStatus → 'trial' for created/authenticated). A real
          -- activation/charge/halt/cancel still moves an 'active' row; only a stale 'trial' is blocked.
          -- The ::enum cast on the literal keeps $1 inferred as subscription_status (so SET status=$1
          -- stays enum, not text).
          AND NOT (status = 'active' AND $1 = 'trial'::anvatrix.subscription_status)`,
      [newStatus, sub.current_end || null, sub.id]
    );
    // Dunning side-effects of the status change (strike counter, T+0 "failed" email,
    // reset on recovery). Best-effort: the columns come from migrate-dunning-state.sql,
    // so pre-migration this throws + is swallowed and the webhook still succeeds.
    try {
      await dunning.applyTransition(adminPool, sub, newStatus, req.log);
    } catch (e) {
      (req.log || console).error?.({ err: e.message }, '[billing] dunning update skipped');
    }
    // On a successful charge, issue the GST invoice (idempotent). Best-effort: a
    // failure here must NOT fail the webhook (that would force Razorpay to retry the
    // whole event + re-run the status update) — log + move on; it can be re-issued.
    if (req.body.event === 'subscription.charged') {
      try {
        const payment =
          req.body.payload && req.body.payload.payment && req.body.payload.payment.entity;
        await issueInvoiceForCharge(adminPool, { subscription: sub, payment, log: req.log });
      } catch (e) {
        (req.log || console).error?.({ err: e.message }, '[billing] invoice issue failed');
      }
    }
    // Day 42 — on ACTIVATION (a genuine upgrade: trial/free → paid, fired ONCE), send the
    // upgrade confirmation. NOT subscription.charged (that's a renewal). Best-effort — a send
    // failure must never fail the webhook (→ Razorpay would retry the whole event).
    if (req.body.event === 'subscription.activated') {
      try {
        const { rows } = await adminPool.query(
          `SELECT s.tenant_id, p.name AS plan_name, u.email AS admin_email, u.name AS admin_name
             FROM anvatrix.tenant_subscriptions s
             JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
             LEFT JOIN LATERAL (
               SELECT email, name FROM anvatrix.users
                WHERE tenant_id = s.tenant_id AND role = 'super_admin' AND is_active = TRUE
                ORDER BY created_at LIMIT 1
             ) u ON TRUE
            WHERE s.razorpay_subscription_id = $1 LIMIT 1`,
          [sub.id]
        );
        const r = rows[0];
        // Day 67 — an upgrade RAISES the rate cap (e.g. free 60 → growth 1000). Drop the stale
        // cached cap so the very next /v1 request reads the new ceiling instead of waiting out
        // the 120s TTL. Unconditional (NOT gated on mail) so the cap lifts even when SMTP is off.
        if (r && r.tenant_id) planRateCache.invalidate(r.tenant_id);
        if (r && r.tenant_id) planCache.invalidate(r.tenant_id); // Day 204 — plan change is visible NOW
        if (r && r.admin_email && mail.isEnabled()) {
          await mail.sendUpgradeEmail(r.admin_email, r.admin_name, r.plan_name);
        }
      } catch (e) {
        (req.log || console).error?.({ err: e.message }, '[billing] upgrade email/invalidate failed');
      }
    }
    return res.json({ ok: true });
  } catch (e) {
    // 500 → Razorpay retries the webhook (don't swallow a transient DB error).
    (req.log || console).error?.({ err: e.message }, '[billing] webhook update failed');
    return res.status(500).json({ error: 'webhook_failed' });
  }
});

module.exports = router;
