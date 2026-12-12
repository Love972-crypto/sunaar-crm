'use strict';
// ============================================================================
// Email suppression — tenant-admin view/remove  (Day 106 · T5)
//   GET    /v1/email-suppression          list THIS tenant's bounced/complained contact addresses
//   DELETE /v1/email-suppression/:email   un-block one of THIS tenant's addresses
//
// anvatrix.email_suppression is PLATFORM-LEVEL (a hard bounce is a GLOBAL fact, keyed on the address
// with NO tenant_id). To honour "tenant admin can view/remove" WITHOUT leaking other tenants'
// addresses, both routes scope to addresses that appear in the CALLER'S OWN customers/users —
// resolved through req.db (RLS-scoped), so a tenant can only ever see/act on its own contacts'
// suppression state. super_admin/admin only.
// ============================================================================
const express = require('express');
const { adminPool } = require('../db');
const { authRequired, requireRole } = require('../middleware/auth');
const { tenantContext } = require('../middleware/tenantContext');
const emailSuppression = require('../services/emailSuppression');
const logger = require('../logger');

const router = express.Router();

// List the suppressed addresses that belong to one of this tenant's own contacts/users. req.db is
// RLS-scoped, so the customers/users subselects only ever see THIS tenant's rows — no cross-tenant leak.
router.get('/', authRequired, tenantContext, requireRole('super_admin', 'admin'), async (req, res) => {
  try {
    const { rows } = await req.db.query(
      `SELECT s.email, s.kind, s.reason, s.suppressed_at, s.last_event_at
         FROM anvatrix.email_suppression s
        WHERE s.email IN (
          SELECT lower(email) FROM anvatrix.customers WHERE email IS NOT NULL AND deleted_at IS NULL
          UNION
          SELECT lower(email) FROM anvatrix.users     WHERE email IS NOT NULL
        )
        ORDER BY s.last_event_at DESC`,
    );
    return res.json({
      suppressions: rows.map((r) => ({
        email: r.email,
        kind: r.kind, // 'hard_bounce' (blocks all mail) | 'complaint' (blocks marketing only)
        reason: r.reason,
        suppressed_at: r.suppressed_at,
        last_event_at: r.last_event_at,
      })),
    });
  } catch (e) {
    // Pre-migration (42P01) → empty list, not a 500: the feature is simply not provisioned yet.
    if (e.code === '42P01') return res.json({ suppressions: [] });
    logger.error({ err: e.message }, '[email-suppression] list failed');
    return res.status(500).json({ error: 'list_failed' });
  }
});

// Un-block ONE address — only if it belongs to this tenant's own contacts/users.
router.delete('/:email', authRequired, tenantContext, requireRole('super_admin', 'admin'), async (req, res) => {
  const email = emailSuppression.normEmail(req.params.email);
  if (!email || !email.includes('@')) return res.status(400).json({ error: 'invalid_email' });
  try {
    // Ownership gate via RLS-scoped req.db: does THIS tenant have this address as a contact/user?
    const owns = await req.db.query(
      `SELECT 1 WHERE EXISTS (
         SELECT 1 FROM anvatrix.customers WHERE lower(email) = $1 AND deleted_at IS NULL
         UNION ALL
         SELECT 1 FROM anvatrix.users     WHERE lower(email) = $1
       )`,
      [email],
    );
    if (!owns.rows.length) return res.status(404).json({ error: 'not_found' });
    // The platform table is cleared via adminPool (RLS-free); the ownership gate above is what
    // authorises this tenant to clear it. Cache bust so the next send re-reads the now-empty state.
    await adminPool.query('DELETE FROM anvatrix.email_suppression WHERE email = $1', [email]);
    emailSuppression.bustCache(email);
    return res.json({ ok: true, email });
  } catch (e) {
    if (e.code === '42P01') return res.status(404).json({ error: 'not_found' });
    logger.error({ err: e.message }, '[email-suppression] remove failed');
    return res.status(500).json({ error: 'remove_failed' });
  }
});

module.exports = router;
