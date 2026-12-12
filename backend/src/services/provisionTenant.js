'use strict';
// ============================================================================
// Self-serve tenant provisioning (apptask Day 39 · §7.1.5). ONE atomic transaction
// on the caller's pool creates: tenant + default branch + super_admin + subscription,
// then applies the chosen industry template (pipeline + stages + sample leads).
//
// Runs on adminPool (anvatrix_platform_app) — its platform_all_* RLS policies are
// USING(true) WITH CHECK(true), so RLS-scoped INSERTs (branches/users/customers) pass
// WITHOUT set_config('app.tenant_id') (proven by the Day-37 applyTemplate test). The
// CALLER hashes the password (bcrypt is CPU-heavy → kept OUT of the open transaction).
// ============================================================================
const crypto = require('crypto');
const { applyTemplate } = require('./templates');
const { seedLeaveTypes, SYSTEM_LEAVE_KEYS } = require('./leaveDefaults');
const { seedWageComponents } = require('./wageComponentDefaults');
const { seedDocumentTypes } = require('./documentTypeDefaults');
const { seedCommsConfig } = require('./whatsapp');
const { adminPool } = require('../db');
const mail = require('../mail');
const logger = require('../logger');

/** Company name → a slug that satisfies tenants.slug CHECK ('^[a-z0-9][a-z0-9-]{2,62}$'). */
function generateSlug(name) {
  let s = String(name || '')
    .normalize('NFKD')
    .replace(/[̀-ͯ]/g, '') // strip combining diacritics
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, '-')
    .replace(/^-+|-+$/g, '')
    .slice(0, 50)
    .replace(/-+$/g, '');
  if (s.length < 3) s = `org-${crypto.randomBytes(3).toString('hex')}`;
  return s;
}

function _isSlugCollision(e) {
  return e && e.code === '23505' && /slug/i.test(`${e.constraint || ''} ${e.detail || ''}`);
}

/**
 * @param pool an admin (non-RLS-filtered) pg Pool.
 * @param {object} o company, billingEmail, industryKey ('real_estate'|'loan_dsa'),
 *   planKey ('free'|'starter'), branchCity?, branchState?, settings?, admin{name,mobile,email,passwordHash}.
 * @returns {{tenantId, user}} the created tenant id + full super_admin row.
 */
async function provisionTenant(pool, o) {
  const { company, billingEmail, industryKey, planKey, branchCity, branchState, settings, admin, consent } = o;
  const isTrial = planKey === 'starter'; // Starter on signup = card-free 7-day trial
  const tenantStatus = isTrial ? 'trial' : 'active';
  const trialExpr = isTrial ? "now() + interval '7 days'" : 'NULL';
  // DPDP §10.11 owner signup-consent (Day 44). Bound ONCE here (not per slug-retry); the
  // timestamp itself is the DB txn clock (now() inlined below) so it is a single source.
  const consentIp = consent && consent.ip ? consent.ip : null;
  const termsVersion = consent && consent.termsVersion ? consent.termsVersion : null;
  const marketingOptin = !!(consent && consent.marketingOptin);

  const planRow = await pool.query('SELECT id FROM anvatrix.subscription_plans WHERE code = $1', [planKey]);
  if (!planRow.rows.length) throw new Error('plan_not_found');
  const planId = planRow.rows[0].id;

  let lastErr;
  for (let attempt = 0; attempt < 5; attempt += 1) {
    const base = generateSlug(company);
    const slug = attempt === 0 ? base : `${base.slice(0, 50)}-${crypto.randomBytes(3).toString('hex')}`;
    const client = await pool.connect();
    try {
      await client.query('BEGIN');
      const t = await client.query(
        `INSERT INTO anvatrix.tenants
           (slug, name, plan, status, industry, billing_email, trial_ends_at, settings,
            signup_consent_at, signup_consent_ip, signup_terms_version, marketing_optin)
         VALUES ($1, $2, $3, $4, $5, $6, ${trialExpr}, $7, now(), $8, $9, $10) RETURNING id`,
        [slug, company, planKey, tenantStatus, industryKey, billingEmail,
          JSON.stringify(settings || {}), consentIp, termsVersion, marketingOptin]
      );
      const tenantId = t.rows[0].id;

      // is_default=TRUE: this is the tenant's anchor branch (the super_admin below points
      // at it). The app badges it "Default" and the API blocks its deactivation (Day 92).
      const b = await client.query(
        `INSERT INTO anvatrix.branches (tenant_id, name, code, city, state, is_default)
              VALUES ($1, 'Head Office', 'HQ', $2, $3, TRUE) RETURNING id`,
        [tenantId, branchCity || null, branchState || null]
      );
      const branchId = b.rows[0].id;

      const u = await client.query(
        `INSERT INTO anvatrix.users
           (tenant_id, branch_id, role, name, mobile, email, password_hash, is_email_verified, is_crm_user,
            receives_leads)
         VALUES ($1, $2, 'super_admin', $3, $4, $5, $6, TRUE, TRUE,
            -- the owner buys the CRM; the calling floor works the leads (Users → Receives new leads)
            FALSE) RETURNING *`,
        [tenantId, branchId, admin.name, admin.mobile, admin.email, admin.passwordHash]
      );
      const user = u.rows[0];

      await client.query(
        `INSERT INTO anvatrix.tenant_subscriptions (tenant_id, plan_id, status, trial_ends_at)
              VALUES ($1, $2, $3, ${trialExpr})`,
        [tenantId, planId, isTrial ? 'trial' : 'active']
      );

      await applyTemplate(client, {
        tenantId,
        templateKey: industryKey,
        // Clean start: a real tenant begins with an EMPTY workspace. The template's
        // pipeline + stages still seed (the CRM needs them) — only the demo leads are skipped.
        includeSampleData: false,
        createdBy: user.id,
      });

      // §7.23 — custom-field DEFINITIONS are materialised LAZILY (the first admin open of
      // the Custom Fields screen + the one-time backfill), NOT in this txn. Seeding them here
      // would couple every tenant-delete teardown to clearing custom_field_definitions first.

      // Day 61 — keep the company's active catalogue clean. COMP_OFF is the one reserved
      // payroll identity, provisioned inactive until the company explicitly restores and assigns
      // it. UL/EL/CL/SL/etc. remain entirely company-authored.
      await seedLeaveTypes(client, tenantId, {
        isActive: false,
        keys: SYSTEM_LEAVE_KEYS,
      });

      // Day 151 — seed the default wage components (no-op until migrate-wage-components.sql has run).
      await seedWageComponents(client, tenantId);

      // HRMS Phase 1 (Day 1) — seed the default employee document-type catalog (no-op until
      // migrate-employee-documents.sql has run). Mirrors seedWageComponents; the same service backs
      // Day-3's lazy GET …/document-types seed (one source of truth for the §5.6 catalog).
      await seedDocumentTypes(client, tenantId);

      // Day 71 — seed a NULL-keys WhatsApp comms config row (no-op until migrate-comms-tables.sql ran).
      await seedCommsConfig(client, tenantId);

      await client.query('COMMIT');

      // Day 66 — onboarding drip: T+0 welcome email + START the drip stage machine.
      // Both run on adminPool (tenant_subscriptions/tenants are platform-level/RLS-free) AFTER
      // the provision txn has committed, and are BEST-EFFORT — a mail or stamp failure must
      // never fail provisioning (the tenant already exists). The stage stamp is done in a
      // SEPARATE UPDATE from the send and is independent of the send outcome, so a transient
      // SMTP failure can't strand the tenant off the drip — the sweeper picks up welcome→check_in.
      // The marketing gate inside sendWelcomeEmail (marketing_optin + unsubscribe) decides the
      // actual delivery; here we only kick it off.
      await adminPool
        .query(
          `UPDATE anvatrix.tenant_subscriptions
              SET onboarding_drip_stage = 'welcome', updated_at = now()
            WHERE tenant_id = $1 AND onboarding_drip_stage IS NULL`,
          [tenantId]
        )
        .catch((e) => logger.error({ err: e.message, tenantId }, '[onboarding-drip] welcome stamp failed'));
      mail
        .sendWelcomeEmail(adminPool, { to: admin.email, name: admin.name, tenantId })
        .catch((e) => logger.error({ err: e.message, tenantId }, '[onboarding-drip] welcome email failed'));

      return { tenantId, user };
    } catch (e) {
      await client.query('ROLLBACK').catch(() => {});
      lastErr = e;
      if (_isSlugCollision(e)) continue; // regenerate slug + retry the whole txn
      throw e;
    } finally {
      client.release();
    }
  }
  throw lastErr || new Error('slug_generation_failed');
}

module.exports = { provisionTenant, generateSlug };
