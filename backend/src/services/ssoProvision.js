'use strict';
// Day 181 — SAML SSO just-in-time (JIT) provisioning DECISION (pure, DB-free, unit-testable).
//
// The ACS route extracts { email, name } from a VALIDATED SAML assertion, looks up the user by email in
// the tenant, and calls evaluateSso() to decide: login an existing user, create a new one, or reject.
//
// SECURITY: the role for a JIT-created user is ALWAYS the admin-set default and can NEVER be
// super_admin/admin (those require a manual grant) — this closes the JIT privilege-escalation surface.
// The assertion's own role attribute is DELIBERATELY ignored in V1.

// Roles a JIT flow may assign. super_admin/admin are excluded by design.
const SAFE_JIT_ROLES = new Set(['manager', 'user']);

function normalizeEmail(e) {
  return String(e == null ? '' : e).trim().toLowerCase();
}

function domainOf(email) {
  const i = email.lastIndexOf('@');
  return i < 0 ? '' : email.slice(i + 1);
}

// config: { defaultRole, jitCreate, allowedDomains: string[] }
// profile: { email, name } (from the validated assertion)
// existingUser: the users row, or null
// → { ok, action?: 'login'|'create', email?, name?, role?, error? }
function evaluateSso(config, profile, existingUser) {
  const email = normalizeEmail(profile && profile.email);
  if (!email || !email.includes('@')) return { ok: false, error: 'no_email' };

  const domains = (config.allowedDomains || []).map((d) => String(d).trim().toLowerCase()).filter(Boolean);
  if (domains.length && !domains.includes(domainOf(email))) return { ok: false, error: 'domain_not_allowed' };

  if (existingUser) {
    // A deactivated user is NOT auto-reactivated by SSO.
    if (existingUser.is_active === false) return { ok: false, error: 'user_inactive' };
    return { ok: true, action: 'login', email };
  }

  if (!config.jitCreate) return { ok: false, error: 'not_provisioned' };
  const role = SAFE_JIT_ROLES.has(config.defaultRole) ? config.defaultRole : 'user';
  const name = (profile && profile.name ? String(profile.name).trim() : '') || email.split('@')[0];
  return { ok: true, action: 'create', email, name, role };
}

module.exports = { evaluateSso, normalizeEmail, domainOf, SAFE_JIT_ROLES };
