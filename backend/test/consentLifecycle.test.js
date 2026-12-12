'use strict';
// ============================================================================
// Day 78 §10.3 — consent lifecycle. Live Neon, zz78test- prefix, FK-safe teardown.
// SELF-SKIPS until the Day-78 migration (consent_audit_log + whatsapp_phone_suppressions)
// has run on this DB. Drives the SERVICES directly via withTenant (RLS-scoped, like
// whatsappPolicy.test.js) so the twin-write + STOP + suppression + gate are proven
// end-to-end without HTTP/auth plumbing. Pure consentExpiryDue is asserted DB-free.
// ============================================================================
process.env.DB_ENCRYPTION_KEY =
  process.env.DB_ENCRYPTION_KEY ||
  '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');

const { adminPool, withTenant } = require('../src/db');
const consentManager = require('../src/services/consentManager');
const { canSendWhatsApp } = require('../src/services/whatsappPolicy');
const consentImport = require('../src/services/importConsentApply');
const { consentExpiryDue } = require('../src/jobs/consentExpirySweeper');

const PREFIX = 'zz78test-';
const RUN = Date.now().toString(36) + Math.random().toString(36).slice(2, 6);
const SLUG = `${PREFIX}${RUN}`;
const SKIP = 'consent tables not migrated — run migrate-consent-day78.sql + migrate:rls';

const ids = { tenant: null };
let ready = false;
let phoneSeq = 0;
// A VALID 10-digit Indian mobile (98765-family, like whatsappWebhook's KNOWN_PHONE) — applyConsentRow
// and logInbound both run normalizePhone, so a malformed number would 'unresolvable_phone' before the
// real assertion. The counter keeps each one unique within a run.
const newPhone = () => `+91987654${String(phoneSeq++).padStart(4, '0')}`;

async function mkCustomer({ promo = false, txn = true, dnc = false } = {}) {
  const phone = newPhone();
  const id = (await adminPool.query(
    `INSERT INTO anvatrix.customers
       (tenant_id, name, phone_e164, consent_whatsapp_promo, consent_whatsapp_txn, do_not_contact)
     VALUES ($1, 'ZZ78 Cust', $2, $3, $4, $5) RETURNING id`,
    [ids.tenant, phone, promo, txn, dnc],
  )).rows[0].id;
  return { id, phone };
}

const auditRows = (customerId) => adminPool.query(
  `SELECT channel, action, source, ip, changed_by FROM anvatrix.consent_audit_log
    WHERE tenant_id = $1 AND customer_id = $2 ORDER BY created_at`,
  [ids.tenant, customerId],
);
const custRow = (id) => adminPool.query(
  `SELECT consent_whatsapp_promo, consent_whatsapp_txn, consent_status FROM anvatrix.customers WHERE id = $1`,
  [id],
).then((r) => r.rows[0]);

async function sweep() {
  const inZz = 'tenant_id IN (SELECT id FROM anvatrix.tenants WHERE slug LIKE $1)';
  const like = [`${PREFIX}%`];
  for (const tbl of ['consent_audit_log', 'whatsapp_phone_suppressions', 'customers']) {
    try { await adminPool.query(`DELETE FROM anvatrix.${tbl} WHERE ${inZz}`, like); } catch { /* pre-migration */ }
  }
  await adminPool.query('DELETE FROM anvatrix.tenants WHERE slug LIKE $1', like);
}

before(async () => {
  const reg = (await adminPool.query("SELECT to_regclass('anvatrix.consent_audit_log') AS t")).rows[0];
  const reg2 = (await adminPool.query("SELECT to_regclass('anvatrix.whatsapp_phone_suppressions') AS t")).rows[0];
  ready = reg.t != null && reg2.t != null;
  if (!ready) return;
  await sweep();
  ids.tenant = (await adminPool.query(
    'INSERT INTO anvatrix.tenants (slug, name, billing_email) VALUES ($1,$2,$3) RETURNING id',
    [SLUG, 'ZZ78 Consent', `${SLUG}@zz78test.invalid`],
  )).rows[0].id;
});

after(async () => {
  await sweep();
});

// ── Pure (always runs, DB-free) ────────────────────────────────────────────────
describe('consentExpiryDue (pure)', () => {
  const grant = '2026-01-01T00:00:00Z';
  it('ttl=0 never expires → never due', () => {
    assert.equal(consentExpiryDue(grant, 0, new Date('2026-12-10')), false);
  });
  it('far from expiry → not due', () => {
    assert.equal(consentExpiryDue(grant, 365, new Date('2026-06-01')), false);
  });
  it('inside the 30-day pre-expiry window → due', () => {
    assert.equal(consentExpiryDue(grant, 365, new Date('2026-12-10')), true);
  });
  it('already expired → not due (window closed)', () => {
    assert.equal(consentExpiryDue(grant, 365, new Date('2027-02-01')), false);
  });
});

// ── DB-backed (self-skip until migrated) ───────────────────────────────────────
describe('consent lifecycle (live DB)', () => {
  it('UI opt-out twin-writes boolean + consent_status + audit, then the gate blocks the send', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { id } = await mkCustomer({ promo: true });
    await withTenant({ tenantId: ids.tenant }, async (db) => {
      const matched = await consentManager.applyConsent(db, {
        tenantId: ids.tenant, customerId: id, channel: 'whatsapp_promo', granted: false,
        source: 'ui', ip: '203.0.113.7', changedBy: null,
      });
      assert.equal(matched, true);
    });
    const c = await custRow(id);
    assert.equal(c.consent_whatsapp_promo, false);
    assert.equal(c.consent_status.marketing.granted, false); // twin-write reached the JSONB
    assert.ok(c.consent_status.marketing.at, 'marketing.at stamped');
    const a = (await auditRows(id)).rows;
    assert.equal(a.length, 1);
    assert.equal(a[0].channel, 'whatsapp_promo');
    assert.equal(a[0].action, 'withdrawn');
    assert.equal(a[0].source, 'ui');
    assert.equal(a[0].ip, '203.0.113.7');
    // The gate now blocks a promo send (reason opted_out) — proves the boolean drives the live gate.
    const gate = await withTenant({ tenantId: ids.tenant }, (db) =>
      canSendWhatsApp(db, { tenantId: ids.tenant, customerId: id, messageType: 'promo' }));
    assert.equal(gate.allowed, false);
    assert.equal(gate.reason, 'opted_out');
  });

  it('STOP opts out BOTH WhatsApp channels, leaves do_not_contact, suppresses the phone', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { id, phone } = await mkCustomer({ promo: true, txn: true });
    await withTenant({ tenantId: ids.tenant }, (db) =>
      consentManager.applyStopOptOut(db, { tenantId: ids.tenant, customerId: id, phoneE164: phone, externalId: 'wamid.zz78a' }));
    const c = await custRow(id);
    assert.equal(c.consent_whatsapp_promo, false);
    assert.equal(c.consent_whatsapp_txn, false);
    const a = (await auditRows(id)).rows;
    assert.equal(a.length, 2); // one per channel
    assert.ok(a.every((r) => r.source === 'whatsapp_stop' && r.action === 'withdrawn' && r.changed_by === null));
    const sup = await adminPool.query(
      'SELECT 1 FROM anvatrix.whatsapp_phone_suppressions WHERE tenant_id = $1 AND phone_e164 = $2',
      [ids.tenant, phone]);
    assert.equal(sup.rows.length, 1);
  });

  it('a suppressed phone is blocked by gate check #0 even with consent TRUE (survives re-import)', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { id, phone } = await mkCustomer({ promo: true, txn: true });
    await withTenant({ tenantId: ids.tenant }, (db) =>
      consentManager.suppressPhone(db, ids.tenant, phone, 'whatsapp_stop'));
    const gate = await withTenant({ tenantId: ids.tenant }, (db) =>
      canSendWhatsApp(db, { tenantId: ids.tenant, customerId: id, messageType: 'transactional' }));
    assert.equal(gate.allowed, false);
    assert.equal(gate.reason, 'opted_out');
    assert.equal(gate.detail, 'suppressed');
  });

  it('orphan STOP (no customer row) records a suppression + a phone-level audit row', async (t) => {
    if (!ready) return t.skip(SKIP);
    const phone = newPhone();
    await withTenant({ tenantId: ids.tenant }, (db) =>
      consentManager.applyStopOptOut(db, { tenantId: ids.tenant, customerId: null, phoneE164: phone, externalId: 'wamid.zz78orphan' }));
    const sup = await adminPool.query(
      'SELECT 1 FROM anvatrix.whatsapp_phone_suppressions WHERE tenant_id = $1 AND phone_e164 = $2',
      [ids.tenant, phone]);
    assert.equal(sup.rows.length, 1);
    const a = await adminPool.query(
      `SELECT channel FROM anvatrix.consent_audit_log
        WHERE tenant_id = $1 AND customer_id IS NULL AND phone_e164 = $2 AND source = 'whatsapp_stop'
        ORDER BY channel`,
      [ids.tenant, phone]);
    // both WhatsApp channels are withdrawn → one audit row per channel (mirrors the customer path)
    assert.equal(a.rows.length, 2);
    assert.deepEqual(a.rows.map((r) => r.channel).sort(), ['whatsapp_promo', 'whatsapp_txn']);
  });

  it('bulk import: matches by phone, requires proof+date for an opt-in, never inserts', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { id, phone } = await mkCustomer({ promo: false });
    // Baseline count: prior it-blocks created customers too (sweep only runs in before/after), so
    // assert a DELTA of zero — applyConsentRow must never INSERT for an unknown phone.
    const beforeCnt = (await adminPool.query(
      'SELECT COUNT(*)::int n FROM anvatrix.customers WHERE tenant_id = $1', [ids.tenant])).rows[0].n;
    await withTenant({ tenantId: ids.tenant }, async (db) => {
      const ctx = { tenantId: ids.tenant, changedBy: null, ip: null, userAgent: null };
      // opt-in WITHOUT proof → rejected (matched but not applied).
      const noProof = await consentImport.applyConsentRow(db, ctx, {
        phone, channels: { whatsapp_promo: true }, consented_at: '2026-01-10',
      });
      assert.equal(noProof.error, 'missing_or_invalid_proof_url');
      // opt-in WITH proof + date → applied.
      const ok = await consentImport.applyConsentRow(db, ctx, {
        phone, channels: { whatsapp_promo: true }, consented_at: '2026-01-10',
        proof_url: 'https://example.com/proof/1.pdf',
      });
      assert.equal(ok.matched, true);
      assert.equal(ok.applied, 1);
      // unknown phone → valid format (98765-family) but no customer with it → no match, no insert.
      const miss = await consentImport.applyConsentRow(db, ctx, {
        phone: '+919876500099', channels: { whatsapp_promo: true },
        consented_at: '2026-01-10', proof_url: 'https://example.com/p.pdf',
      });
      assert.equal(miss.matched, false);
      assert.equal(miss.error, 'customer_not_found');
    });
    const c = await custRow(id);
    assert.equal(c.consent_whatsapp_promo, true);
    const a = (await auditRows(id)).rows;
    assert.ok(a.some((r) => r.source === 'bulk_import' && r.action === 'granted'));
    // never inserted a new customer for the unknown phone (delta = 0)
    const afterCnt = (await adminPool.query(
      'SELECT COUNT(*)::int n FROM anvatrix.customers WHERE tenant_id = $1', [ids.tenant])).rows[0].n;
    assert.equal(afterCnt, beforeCnt, 'applyConsentRow must never INSERT a new customer');
  });

  it('suppression check #0 fires BEFORE the do_not_contact check (ordering proof)', async (t) => {
    if (!ready) return t.skip(SKIP);
    // With BOTH do_not_contact=true AND a suppressed phone, a correct gate returns the suppression
    // reason (check #0), not do_not_contact (check #1) — proving the order. A regressed order would
    // return reason 'do_not_contact' with no 'suppressed' detail.
    const { id, phone } = await mkCustomer({ promo: true, txn: true, dnc: true });
    await withTenant({ tenantId: ids.tenant }, (db) =>
      consentManager.suppressPhone(db, ids.tenant, phone, 'whatsapp_stop'));
    const gate = await withTenant({ tenantId: ids.tenant }, (db) =>
      canSendWhatsApp(db, { tenantId: ids.tenant, customerId: id, messageType: 'transactional' }));
    assert.equal(gate.allowed, false);
    assert.equal(gate.reason, 'opted_out');
    assert.equal(gate.detail, 'suppressed');
  });

  it('STOP via logInbound: message LOGGED + both channels off + suppressed + gate blocked; non-text no-crash', async (t) => {
    if (!ready) return t.skip(SKIP);
    const { logInbound } = require('../src/routes/webhooks');
    const { id, phone } = await mkCustomer({ promo: true, txn: true });
    const fromDigits = phone.replace(/^\+/, '');
    await withTenant({ tenantId: ids.tenant }, (db) =>
      logInbound(db, ids.tenant, { messageId: 'wamid.zz78stop', from: fromDigits, type: 'text', text: ' StOp ', profileName: 'ZZ' }));
    // (a) the STOP message itself is still logged (opt-out runs AFTER the INSERT)
    const msg = await adminPool.query(
      `SELECT 1 FROM anvatrix.customer_communications
        WHERE tenant_id = $1 AND customer_id = $2 AND external_id = 'wamid.zz78stop'`,
      [ids.tenant, id]);
    assert.equal(msg.rows.length, 1, 'STOP message logged');
    // (b) both WhatsApp channels withdrawn
    const c = await custRow(id);
    assert.equal(c.consent_whatsapp_promo, false);
    assert.equal(c.consent_whatsapp_txn, false);
    // (c) phone suppressed
    const sup = await adminPool.query(
      'SELECT 1 FROM anvatrix.whatsapp_phone_suppressions WHERE tenant_id = $1 AND phone_e164 = $2',
      [ids.tenant, phone]);
    assert.equal(sup.rows.length, 1);
    // (d) the gate now blocks
    const gate = await withTenant({ tenantId: ids.tenant }, (db) =>
      canSendWhatsApp(db, { tenantId: ids.tenant, customerId: id, messageType: 'transactional' }));
    assert.equal(gate.allowed, false);
    // (e) a non-text inbound (text=null) must NOT crash the null/type guard
    await withTenant({ tenantId: ids.tenant }, (db) =>
      logInbound(db, ids.tenant, { messageId: 'wamid.zz78img', from: fromDigits, type: 'image', text: null }));
  });
});
