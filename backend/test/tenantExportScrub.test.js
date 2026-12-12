'use strict';
// Day 146 — Regression guard for the export SECRET-LEAK fix. The tenant data export dumps every
// tenant-scoped table with `SELECT *`, so a credential column must be (a) excluded at the table
// level via EXPORT_DENYLIST, or (b) stripped at the column level by scrubSecrets(). These are PURE
// unit tests (no DB / no R2) that pin both controls so a future edit can't silently re-open the leak.
const { test } = require('node:test');
const assert = require('node:assert/strict');
const { scrubSecrets, isSensitiveColumn, EXPORT_DENYLIST } = require('../src/services/tenantExport');

test('scrubSecrets drops password_hash but keeps the user profile', () => {
  const rows = [{ id: 'u1', name: 'Asha', email: 'a@x.com', role: 'admin', password_hash: '$2b$12$abc' }];
  const out = scrubSecrets(rows);
  assert.equal('password_hash' in out[0], false, 'password_hash must never appear in an export');
  assert.equal(out[0].name, 'Asha');
  assert.equal(out[0].email, 'a@x.com');
  assert.equal(out[0].role, 'admin');
});

test('scrubSecrets strips every credential-shaped column, leaves business data', () => {
  const [out] = scrubSecrets([{
    id: 'x', display_name: 'Keep me', fcm_token: 'tok', totp_secret: 's',
    secret_enc: 'iv:tag:ct', signing_secret: 'k', api_password: 'p', address_encrypted: 'z',
  }]);
  for (const leaked of ['fcm_token', 'totp_secret', 'secret_enc', 'signing_secret', 'api_password', 'address_encrypted']) {
    assert.equal(leaked in out, false, `${leaked} must be scrubbed`);
  }
  assert.equal(out.display_name, 'Keep me');
  assert.equal(out.id, 'x');
});

test('isSensitiveColumn flags credential columns and not ordinary ones', () => {
  for (const c of ['password_hash', 'fcm_token', 'totp_secret', 'secret_enc', 'webhook_secret', 'password_reset', 'token_secret']) {
    assert.equal(isSensitiveColumn(c), true, `${c} should be sensitive`);
  }
  for (const c of ['id', 'name', 'email', 'phone_e164', 'created_at', 'lifecycle_stage', 'amount_monthly']) {
    assert.equal(isSensitiveColumn(c), false, `${c} should NOT be flagged`);
  }
});

test('EXPORT_DENYLIST excludes the credential/token tables (incl. device_tokens push creds)', () => {
  for (const t of [
    'refresh_tokens', 'password_reset_tokens', 'email_verification_tokens',
    'tenant_comms_config', 'tenant_webhooks', 'lead_webhooks', 'channel_connections',
    'device_tokens', // the fix: live FCM push credentials
  ]) {
    assert.equal(EXPORT_DENYLIST.has(t), true, `${t} must stay denylisted`);
  }
});

test('the audit trail is exported once, from the durable side', () => {
  // Since D-344 the durable projection tenant_audit_log holds the same events, so exporting both
  // put identical rows in the archive under two filenames. The queue is the wrong one to keep:
  // migrate-automation-runs.sql:21 says domain_events is "drained/PURGED over time", so an export
  // built on it would quietly lose history the day that purge is implemented.
  assert.ok(EXPORT_DENYLIST.has('domain_events'), 'the work queue must not be exported');
  assert.ok(!EXPORT_DENYLIST.has('tenant_audit_log'), 'the durable projection MUST still be exported');
});
