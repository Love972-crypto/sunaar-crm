// ============================================================================
// Razorpay API wrapper (subscriptions/billing, §7.15) — thin REST client, no SDK.
// ============================================================================
// The Razorpay REST API is plain HTTPS + Basic Auth (key_id : key_secret), so we call it
// with the built-in fetch — no extra dependency. The SECRET never leaves the server; the
// client opens Razorpay Checkout with the public key_id + the subscription_id we return.
// Webhook payloads are verified by an HMAC-SHA256 signature (timing-safe compare).

const crypto = require('crypto');
const { config } = require('../config');

const rzp = config.razorpay;
const BASE = 'https://api.razorpay.com/v1';

function isConfigured() {
  return Boolean(rzp.keyId && rzp.keySecret);
}

class RazorpayError extends Error {
  constructor(message, status, code) {
    super(message);
    this.name = 'RazorpayError';
    this.status = status;
    this.code = code || null;
  }
}

async function rzpFetch(path, { method = 'GET', body } = {}) {
  if (!isConfigured()) {
    throw new RazorpayError('Razorpay not configured (RAZORPAY_KEY_ID / RAZORPAY_KEY_SECRET)', 503, 'unconfigured');
  }
  // Node's fetch has NO default timeout — a stalled Razorpay endpoint would otherwise hang the
  // admin request (and pin a DB connection) for minutes. Abort after 15s → a clean 504.
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 15000);
  let res;
  try {
    res = await fetch(`${BASE}${path}`, {
      method,
      headers: {
        authorization: `Basic ${Buffer.from(`${rzp.keyId}:${rzp.keySecret}`).toString('base64')}`,
        ...(body ? { 'content-type': 'application/json' } : {}),
      },
      body: body ? JSON.stringify(body) : undefined,
      signal: controller.signal,
    });
  } catch (e) {
    if (e.name === 'AbortError') throw new RazorpayError('Razorpay request timed out', 504, 'timeout');
    throw new RazorpayError(`Razorpay request failed: ${e.message}`, 502, 'network');
  } finally {
    clearTimeout(timer);
  }
  const text = await res.text();
  let json = null;
  if (text) { try { json = JSON.parse(text); } catch { json = null; } }
  if (!res.ok) {
    const err = (json && json.error) || {};
    throw new RazorpayError(err.description || `Razorpay request failed (${res.status})`, res.status, err.code);
  }
  return json;
}

/** Create a Razorpay PLAN (the recurring price the subscription bills against). amount is in
 *  PAISE (₹799 → 79900). period: 'daily'|'weekly'|'monthly'|'yearly'. Returns { id: 'plan_…' }. */
const createPlan = ({ name, amount, period, interval = 1, currency = 'INR', notes }) =>
  rzpFetch('/plans', {
    method: 'POST',
    body: { period, interval, item: { name, amount, currency }, ...(notes ? { notes } : {}) },
  });

/** Create (or reuse) a Razorpay customer. fail_existing:0 → returns the existing one if the
 *  email/contact already maps to a customer, instead of erroring. */
const createCustomer = ({ name, email, contact, notes }) =>
  rzpFetch('/customers', { method: 'POST', body: { name, email, contact, fail_existing: 0, notes } });

/** Create a subscription against a Razorpay PLAN (plan_id from the dashboard, mapped into
 *  subscription_plans.razorpay_plan_id_*). total_count = number of billing cycles; quantity =
 *  seats. The returned subscription.id + short_url drive the UPI-AutoPay mandate at checkout. */
const createSubscription = ({ planId, customerId, totalCount = 120, quantity = 1, notes, startAt }) =>
  rzpFetch('/subscriptions', {
    method: 'POST',
    body: {
      plan_id: planId,
      ...(customerId ? { customer_id: customerId } : {}),
      total_count: totalCount,
      quantity,
      customer_notify: 1,
      ...(startAt ? { start_at: startAt } : {}),
      ...(notes ? { notes } : {}),
    },
  });

const fetchSubscription = (id) => rzpFetch(`/subscriptions/${encodeURIComponent(id)}`);

const cancelSubscription = (id, cancelAtCycleEnd = false) =>
  rzpFetch(`/subscriptions/${encodeURIComponent(id)}/cancel`, {
    method: 'POST', body: { cancel_at_cycle_end: cancelAtCycleEnd ? 1 : 0 },
  });

/** Verify an inbound webhook: HMAC-SHA256(rawBody, webhookSecret) must equal the
 *  X-Razorpay-Signature header. Timing-safe. Returns false if unconfigured / mismatched. */
function verifyWebhookSignature(rawBody, signature) {
  if (!rzp.webhookSecret || !signature || rawBody == null) return false;
  const expected = crypto.createHmac('sha256', rzp.webhookSecret).update(rawBody).digest('hex');
  const a = Buffer.from(expected);
  const b = Buffer.from(String(signature));
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

/** Verify a Standard-Checkout SUBSCRIPTION authorization: the checkout success handler
 *  returns razorpay_signature = HMAC-SHA256(`${payment_id}|${subscription_id}`, KEY_SECRET)
 *  (note: the KEY secret, and payment_id FIRST — both differ from the webhook scheme).
 *  Timing-safe. Returns false if unconfigured / missing fields / mismatched. */
function verifyCheckoutSignature(paymentId, subscriptionId, signature) {
  if (!isConfigured() || !paymentId || !subscriptionId || !signature) return false;
  const expected = crypto.createHmac('sha256', rzp.keySecret)
    .update(`${paymentId}|${subscriptionId}`).digest('hex');
  const a = Buffer.from(expected);
  const b = Buffer.from(String(signature));
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

/** Read-only connectivity check (creates NOTHING) — confirms the keys authenticate. */
async function ping() {
  await rzpFetch('/payments?count=1');
  return true;
}

/** True when RAZORPAY_WEBHOOK_SECRET is set, so inbound webhook signatures can be verified.
 *  Lets callers distinguish "secret missing" (retryable) from "signature invalid" (reject). */
function webhookConfigured() {
  return !!rzp.webhookSecret;
}

module.exports = {
  isConfigured, createPlan, createCustomer, createSubscription, fetchSubscription, cancelSubscription,
  verifyWebhookSignature, webhookConfigured, verifyCheckoutSignature, ping, RazorpayError,
};
