# Sprint 7 — Razorpay subscriptions + billing (decisions & PENDING owner actions)

Week 7 (Day 31–35): plan catalog → Razorpay subscriptions API → UPI AutoPay → plan limits + dunning.

## Day-31 DB FOUNDATION — BUILT (this is the part that needs NO Razorpay account)

`db/schema.sql` (idempotent, re-runnable):
- **`subscription_plans`** — GLOBAL catalog (no tenant_id → RLS-FREE; every tenant reads it).
  Columns: `code` (unique: free/starter/growth/enterprise), `name`, `price_monthly`/`price_yearly`
  (INR, **per seat/user**), `razorpay_plan_id_monthly`/`_yearly` (NULL until mapped from the
  Razorpay dashboard), `limits` JSONB (hard caps, null=unlimited), `features` JSONB (bool flags),
  `is_active`, `is_public` (Enterprise=false → hidden from self-serve), `sort_order`.
  **Seeded (ON CONFLICT keeps current):**
  | code | ₹/seat/mo | max_users | max_leads | rate/min | whatsapp/calls/ai/erp |
  | --- | --- | --- | --- | --- | --- |
  | free | 0 | 3 | 500 | 60 | – / – / – / – |
  | starter | 799 | 10 | 2000 | 300 | ✓ / – / – / – |
  | growth | 999 | 50 | 20000 | 1000 | ✓ / ✓ / ✓ / – |
  | enterprise | 1499 | ∞(null) | ∞(null) | 5000 | ✓ / ✓ / ✓ / ✓ |

  (Pricing revised 2026-06-02: Starter 1499→799, Growth 2999→999, Enterprise 4999→1499; yearly = ×10.)
- **`anvatrix.subscription_status`** enum: trial / active / past_due / suspended / expired / cancelled.
- **`tenant_subscriptions`** — per-tenant (RLS-scoped), `UNIQUE(tenant_id)` (one current sub, UPDATE in
  place on plan change): `plan_id` FK, `status`, `billing_cycle`, `seats`, `razorpay_customer_id`/
  `_subscription_id`/`_plan_id` (NULL until the Day-32 flow), `trial_ends_at`, `current_period_end`,
  `cancel_at_period_end`. `db/rls.sql` loop now includes `tenant_subscriptions`.

### PENDING — Vipin's hand
1. `cd backend && npm run migrate` — creates the 2 tables + enum + seeds the 4 plans.
2. `npm run migrate:rls` — enables RLS + the tenant policy on `tenant_subscriptions` (and re-grants).
3. Restart backend.
> Verified by `backend/test/billing.test.js` (seed + RLS isolation) — runs green AFTER step 1+2.

## Day-31 T1 — Razorpay ACCOUNT (Vipin's hand, do in parallel — KYC takes time)
- Create/verify the **Razorpay account** (KYC + GST upload).
- Generate **TEST keys** first (`RAZORPAY_KEY_ID` / `RAZORPAY_KEY_SECRET` → `backend/.env`), live keys later.
- Configure the **webhook endpoint URL** + webhook secret (`RAZORPAY_WEBHOOK_SECRET`) — used Day 32-33.
- In the Razorpay dashboard, create **Plans** for Starter/Growth (monthly + yearly) → copy each
  `plan_id` into `subscription_plans.razorpay_plan_id_monthly/_yearly` (a later UPDATE / admin action).

## Day 32+ (after the account + test keys exist)
- `POST /v1/billing/customer` (Razorpay customer), `POST /v1/billing/subscription` (UPI AutoPay mandate),
  webhook handler (status updates), plan-limit middleware (`SELECT … FOR UPDATE` anti-TOCTOU), 402 +
  upgrade prompt, the 3-strike dunning state machine (trial→past_due→suspended→expired over 14 days).
  These need the Razorpay test keys — built fresh once they're in `.env`.
