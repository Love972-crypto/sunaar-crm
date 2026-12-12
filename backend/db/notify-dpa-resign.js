'use strict';
// ============================================================================
// Day 149 — DPA v2 re-sign broadcast (one-off OWNER script). Emails every existing tenant's
// super_admin a request to review + accept the updated Data Processing Agreement. A tenant is
// "due" when tenants.settings.dpa_signed_version != the current DPA_VERSION (compliance.js).
//
//   node db/notify-dpa-resign.js            # send the emails (best-effort, per-tenant logged)
//   node db/notify-dpa-resign.js --dry-run  # just COUNT who is due; send nothing
//
// Best-effort + idempotent-ish: re-running only re-emails tenants who STILL haven't accepted
// (once a tenant accepts via POST /v1/dpdp/dpa/accept their signed version matches and they drop
// out of the due set). Uses adminPool (cross-tenant) + the existing SMTP/Resend transport.
// ============================================================================
const { adminPool } = require('../src/db');
const { config } = require('../src/config');
const mail = require('../src/mail');
const { DPA_VERSION } = require('../src/services/compliance');

const DRY_RUN = process.argv.includes('--dry-run');

async function main() {
  const dpaUrl = `${(config.appBaseUrl || '').replace(/\/+$/, '')}/dpa`;
  // Active tenants whose stored DPA version != the current one, with their super_admin recipient.
  const { rows } = await adminPool.query(
    `SELECT t.id AS tenant_id, t.name AS tenant_name,
            COALESCE(t.settings->>'dpa_signed_version', '(none)') AS signed,
            u.email AS to_email, u.name AS to_name
       FROM anvatrix.tenants t
       JOIN LATERAL (
         SELECT email, name FROM anvatrix.users
          WHERE tenant_id = t.id AND role = 'super_admin' AND is_active = TRUE
          ORDER BY created_at LIMIT 1
       ) u ON true
      WHERE t.status NOT IN ('deleted', 'archived')
        AND COALESCE(t.settings->>'dpa_signed_version', '') <> $1
      ORDER BY t.created_at`,
    [DPA_VERSION]
  );

  console.log(`\n  DPA re-sign — current version ${DPA_VERSION}`);
  console.log(`  ${rows.length} tenant(s) due${DRY_RUN ? ' (dry run — sending nothing)' : ''}\n  ${'─'.repeat(56)}`);

  if (DRY_RUN) {
    for (const r of rows) console.log(`   [ ] ${r.tenant_name} — ${r.to_email} (signed: ${r.signed})`);
    console.log(`\n  ${rows.length} due. Re-run without --dry-run to send.\n`);
    return;
  }

  if (!mail.isEnabled()) {
    console.error('  ✗ mail transport is NOT configured (EMAIL_PROVIDER / RESEND_API_KEY or SMTP). Aborting.');
    process.exitCode = 1;
    return;
  }

  let sent = 0;
  let failed = 0;
  for (const r of rows) {
    try {
      // eslint-disable-next-line no-await-in-loop
      await mail.sendDpaResignEmail(r.to_email, r.to_name, dpaUrl, DPA_VERSION);
      sent += 1;
      console.log(`   [x] ${r.tenant_name} — ${r.to_email}`);
    } catch (e) {
      failed += 1;
      console.log(`   [!] ${r.tenant_name} — ${r.to_email} — ${e.message}`);
    }
  }
  console.log(`\n  ${'─'.repeat(56)}\n  Sent ${sent}, failed ${failed}, of ${rows.length} due.\n`);
}

main()
  .catch((e) => { console.error('[notify-dpa-resign] fatal:', e.message); process.exitCode = 1; })
  .finally(() => adminPool.end());
