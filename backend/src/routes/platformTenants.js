'use strict';
// Day 188 — platform-staff tenant entitlements. A per-tenant API rate-limit OVERRIDE that RAISES the
// ceiling above the plan default (an enterprise deal buys more headroom). Deliberately platform-only:
// a tenant admin must NOT be able to lift their own throttle. Mounted at /platform/tenants; all routes
// require a platform-staff session (platformAuthRequired) — the same identity that manages billing.
//
// Storage: tenants.settings.rate_limit_override_rpm (JSONB, no migration). planRateCache._fetchRpm reads
// it and returns max(plan_rpm, override); setting it here invalidates that tenant's cached cap so the
// next /v1 request feels the change immediately (not after the 120s TTL).
const express = require('express');
const { z } = require('zod');

const { adminPool } = require('../db');
const { platformAuthRequired, requirePlatformRole } = require('../middleware/platformAuth');
const planRateCache = require('../services/planRateCache');
const whiteLabel = require('../services/whiteLabel');
const { writeAudit } = require('../services/platformAudit');

const router = express.Router();
const staffOnly = [platformAuthRequired()];
// Entitlement MUTATIONS (rate-limit override, custom-domain activation, silo marker) are
// owner/admin-only. The lower-trust platform_support role stays read-capable (…staffOnly on the
// GETs) but must NOT change a tenant's entitlements — mirroring the requirePlatformRole gate on
// the cross-tenant /usage report below (support is deliberately excluded from that too).
const staffWrite = [platformAuthRequired(), requirePlatformRole('platform_owner', 'platform_admin')];

// ── GET /platform/tenants/usage (Day 202 · docs/DAY202-PLAN.md) ─────────────────────
// The founder's cross-tenant usage report: one row per tenant with plan + honest live
// consumption (active users, leads, WA billable this IST month). JSON-only — no platform
// UI exists (blueprint puts the admin panel in a separate project); consume via curl.
//
// Registered BEFORE the '/:id/...' routes (Express matches in order). Guards, in order:
//   1. platformAuthRequired() — platform token + MFA (never a tenant super_admin: that is a
//      CUSTOMER role; cross-tenant data lives only behind platform auth).
//   2. requirePlatformRole('platform_owner','platform_admin') — the enum's support role is
//      deliberately excluded from business metrics. FIRST use of this middleware.
//   3. writeAudit() — §7.18.5: every cross-tenant read MUST be logged. WRITE-THEN-SERVE,
//      FAIL-CLOSED (audit INSERT failure → 500, the data never leaves). First-ever
//      platform_audit_log writer.
// Response carries tenant business identity (name/plan/counts) — NEVER tenant-user PII
// (no user names/emails/phones). Correlated subqueries are fine at pre-launch fleet size;
// LIMIT 200 bounds the read regardless.
router.get('/usage', platformAuthRequired(), requirePlatformRole('platform_owner', 'platform_admin'),
  async (req, res, next) => {
    try {
      const { rows } = await adminPool.query(
        `SELECT t.id, t.name, t.status AS tenant_status, t.created_at::date::text AS created_on,
                p.code AS plan_code, s.status AS subscription_status, s.seats,
                (SELECT count(*)::int FROM anvatrix.users u
                  WHERE u.tenant_id = t.id AND u.is_active = TRUE) AS active_users,
                (SELECT count(*)::int FROM anvatrix.customers c
                  WHERE c.tenant_id = t.id AND c.deleted_at IS NULL) AS leads,
                (SELECT count(*)::int FROM anvatrix.communication_costs cc
                  WHERE cc.tenant_id = t.id
                    AND cc.billing_month = date_trunc('month', now() AT TIME ZONE 'Asia/Kolkata')::date
                    AND cc.cost_inr > 0) AS wa_billable_this_month
           FROM anvatrix.tenants t
           LEFT JOIN anvatrix.tenant_subscriptions s
                  ON s.tenant_id = t.id AND s.status IN ('active', 'trial', 'past_due', 'suspended')
           LEFT JOIN anvatrix.subscription_plans p ON p.id = s.plan_id
          ORDER BY t.created_at DESC
          LIMIT 200`
      );
      const { rows: mrows } = await adminPool.query(
        "SELECT to_char(now() AT TIME ZONE 'Asia/Kolkata', 'YYYY-MM') AS m"
      );
      await writeAudit(req, {
        action: 'tenant_usage_report',
        targetResourceType: 'tenant',
        payload: { tenants: rows.length },
      });
      return res.json({ month: mrows[0].m, tenants: rows });
    } catch (e) { return next(e); }
  });

// GET the current override + the effective (plan vs override) cap for one tenant.
router.get('/:id/rate-limit', ...staffOnly, async (req, res, next) => {
  try {
    const t = (await adminPool.query(
      `SELECT id, slug, settings->>'rate_limit_override_rpm' AS override FROM anvatrix.tenants WHERE id = $1`,
      [req.params.id]
    )).rows[0];
    if (!t) return res.status(404).json({ error: 'tenant_not_found' });
    const effective = await planRateCache.getTenantRpm(t.id);
    const ov = Number(t.override);
    return res.json({
      tenant_id: t.id,
      slug: t.slug,
      override_rpm: Number.isFinite(ov) && ov > 0 ? ov : null,
      effective_rpm: effective, // = max(plan cap, override)
    });
  } catch (e) { return next(e); }
});

// A generous safety ceiling so a fat-fingered override can't turn the limiter into a no-op DoS surface.
const MAX_OVERRIDE = 100000;
const putSchema = z
  .object({ override_rpm: z.number().int().min(1).max(MAX_OVERRIDE).nullable() })
  .strict();

// Set (or clear with null) the override. Atomic sub-key merge so a concurrent write to another
// settings key can't clobber it. Clearing removes the key entirely (falls back to the plan cap).
router.put('/:id/rate-limit', ...staffWrite, async (req, res, next) => {
  const p = putSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  try {
    const exists = (await adminPool.query('SELECT 1 FROM anvatrix.tenants WHERE id = $1', [req.params.id])).rowCount;
    if (!exists) return res.status(404).json({ error: 'tenant_not_found' });
    if (p.data.override_rpm == null) {
      await adminPool.query(
        `UPDATE anvatrix.tenants SET settings = settings - 'rate_limit_override_rpm' WHERE id = $1`,
        [req.params.id]
      );
    } else {
      await adminPool.query(
        `UPDATE anvatrix.tenants
            SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{rate_limit_override_rpm}', to_jsonb($2::int))
          WHERE id = $1`,
        [req.params.id, p.data.override_rpm]
      );
    }
    planRateCache.invalidate(req.params.id); // next /v1 request feels the new cap immediately
    const effective = await planRateCache.getTenantRpm(req.params.id);
    return res.json({ ok: true, override_rpm: p.data.override_rpm, effective_rpm: effective });
  } catch (e) { return next(e); }
});

// Day 186 — concierge custom-domain activation. The tenant verified DNS ownership (→
// 'pending_activation'); platform staff run the ops cutover (nginx server block + certbot cert +
// Firebase authorized domain) and then flip the domain 'active' here — which adds it to the dynamic
// CORS allowlist (whiteLabel.activeDomains cache). Deactivate reverts it to 'pending_activation'.
router.post('/:id/domain/activate', ...staffWrite, async (req, res, next) => {
  try {
    const t = (await adminPool.query(
      `SELECT settings->'white_label'->>'domain_status' AS status,
              settings->'white_label'->>'custom_domain' AS domain
         FROM anvatrix.tenants WHERE id = $1`, [req.params.id]
    )).rows[0];
    if (!t) return res.status(404).json({ error: 'tenant_not_found' });
    if (!t.domain) return res.status(400).json({ error: 'no_custom_domain' });
    // Only a DNS-verified domain may be activated (never jump straight from 'pending').
    if (t.status !== 'pending_activation' && t.status !== 'active') {
      return res.status(409).json({ error: 'domain_not_verified', domain_status: t.status });
    }
    await adminPool.query(
      `UPDATE anvatrix.tenants
          SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{white_label,domain_status}', '"active"')
        WHERE id = $1`, [req.params.id]
    );
    whiteLabel.invalidate();
    return res.json({ ok: true, domain: t.domain, domain_status: 'active' });
  } catch (e) { return next(e); }
});

router.post('/:id/domain/deactivate', ...staffWrite, async (req, res, next) => {
  try {
    const exists = (await adminPool.query('SELECT 1 FROM anvatrix.tenants WHERE id = $1', [req.params.id])).rowCount;
    if (!exists) return res.status(404).json({ error: 'tenant_not_found' });
    await adminPool.query(
      `UPDATE anvatrix.tenants
          SET settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{white_label,domain_status}', '"pending_activation"')
        WHERE id = $1 AND settings->'white_label'->>'custom_domain' IS NOT NULL`, [req.params.id]
    );
    whiteLabel.invalidate();
    return res.json({ ok: true, domain_status: 'pending_activation' });
  } catch (e) { return next(e); }
});

// Day 187 — tenant DB isolation ("silo") flag. V1 is a PROVISIONING MARKER, not a live dual-pool
// router: setting isolation_mode='silo' records the intent + a provisioning note; the actual cutover
// (a dedicated Neon database/branch, DDL, data move) is a documented OPS runbook
// (deploy/hostinger/SILO-MODE-RUNBOOK.md) — because 23 cross-tenant sweepers run on the ONE adminPool
// and would not see a physically-separate silo without a per-silo fan-out rewrite. So the app keeps
// routing this tenant through the pool DB; silo becomes real only after the manual cutover.
const isoSchema = z.object({
  isolation_mode: z.enum(['pool', 'silo']),
  provisioning_note: z.string().trim().max(2000).optional(),
}).strict();

router.get('/:id/isolation', ...staffOnly, async (req, res, next) => {
  try {
    const t = (await adminPool.query(
      `SELECT isolation_mode, settings->'silo' AS silo FROM anvatrix.tenants WHERE id = $1`, [req.params.id]
    )).rows[0];
    if (!t) return res.status(404).json({ error: 'tenant_not_found' });
    return res.json({ isolation_mode: t.isolation_mode, silo: t.silo || null });
  } catch (e) { return next(e); }
});

router.put('/:id/isolation', ...staffWrite, async (req, res, next) => {
  const p = isoSchema.safeParse(req.body);
  if (!p.success) return res.status(400).json({ error: 'invalid_params' });
  try {
    const exists = (await adminPool.query('SELECT 1 FROM anvatrix.tenants WHERE id = $1', [req.params.id])).rowCount;
    if (!exists) return res.status(404).json({ error: 'tenant_not_found' });
    // Record the marker + an audit trail of who requested the silo cutover (routing is unchanged in V1).
    const silo = {
      requested_mode: p.data.isolation_mode,
      requested_by: req.platform.userId,
      requested_at: new Date().toISOString(),
      status: p.data.isolation_mode === 'silo' ? 'requested' : 'pool',
      note: p.data.provisioning_note || null,
    };
    await adminPool.query(
      `UPDATE anvatrix.tenants
          SET isolation_mode = $2,
              settings = jsonb_set(COALESCE(settings, '{}'::jsonb), '{silo}', $3::jsonb)
        WHERE id = $1`,
      [req.params.id, p.data.isolation_mode, JSON.stringify(silo)]
    );
    return res.json({ ok: true, isolation_mode: p.data.isolation_mode, silo, runbook: 'deploy/hostinger/SILO-MODE-RUNBOOK.md' });
  } catch (e) { return next(e); }
});

module.exports = router;
