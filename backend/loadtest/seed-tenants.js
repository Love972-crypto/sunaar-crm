'use strict';
// ============================================================================
// Day 45 (T1 load test) — provision N throwaway tenants for the load run.
//
// 🔴 Lives in loadtest/ (NOT test/) on purpose: `node --test` auto-runs every .js
//    under test/, so a 100-tenant provisioner there would fire during `npm test`.
// 🔴 OWNER-HAND: run ONLY against a DISPOSABLE Neon branch (autosuspend off). It
//    provisions real rows; clean up with teardown.js (or just drop the branch).
//
//   TENANTS=100 node loadtest/seed-tenants.js      → writes loadtest/tenants.json
//
// Seeds via provisionTenant() DIRECTLY (the /auth/provision route needs a burned OTP
// <30min + 5/hr/IP → unrunnable at scale). Each tenant gets a super_admin + a JWT minted
// from the real returned row (signAccessToken needs token_version/role/tenant_id).
// ============================================================================
const fs = require('fs');
const path = require('path');
const crypto = require('crypto');
const bcrypt = require('bcryptjs');
const { adminPool } = require('../src/db');
const { provisionTenant } = require('../src/services/provisionTenant');
const { signAccessToken } = require('../src/middleware/auth');
const { encrypt } = require('../src/services/encrypt');

const PREFIX = 'zzload-';
const TENANTS = Number(process.env.TENANTS || 100);
const RUN = Date.now().toString(36);

async function main() {
  // Cheap bcrypt rounds — these are throwaway accounts, not a security surface.
  const passwordHash = await bcrypt.hash('loadtest-pw-123', 4);
  const out = [];
  let failed = 0;
  for (let i = 0; i < TENANTS; i += 1) {
    const mark = `${PREFIX}${RUN}-${i}`;
    try {
      const { user } = await provisionTenant(adminPool, {
        company: `${mark} co`,
        billingEmail: `${mark}@loadtest.invalid`,
        industryKey: 'real_estate',
        planKey: 'free',
        branchCity: 'Bengaluru',
        branchState: '29',
        admin: {
          name: `Owner ${i}`,
          // Globally-unique per run so the users.mobile constraint never collides.
          mobile: `9${RUN}${String(i).padStart(4, '0')}`.slice(0, 15),
          email: `${mark}@loadtest.invalid`,
          passwordHash,
        },
      });
      // Day 79 (webhook load test): give each tenant a 360Dialog webhook secret so webhook-run.js
      // can sign D360-Signature. Store it ENCRYPTED in tenant_comms_config (the server decrypts it
      // to verify) AND in PLAINTEXT in tenants.json (the driver needs it to sign). Upsert so this
      // works whether or not provisionTenant already seeded a NULL-keys config row.
      const webhookSecret = crypto.randomBytes(24).toString('hex');
      await adminPool.query(
        `INSERT INTO anvatrix.tenant_comms_config (tenant_id, wa_360dialog_webhook_secret_enc)
           VALUES ($1, $2)
         ON CONFLICT (tenant_id) DO UPDATE SET wa_360dialog_webhook_secret_enc = EXCLUDED.wa_360dialog_webhook_secret_enc`,
        [user.tenant_id, encrypt(webhookSecret)],
      );
      out.push({ tenantId: user.tenant_id, userId: user.id, token: signAccessToken(user), webhookSecret });
    } catch (e) {
      failed += 1;
      process.stderr.write(`  ! tenant ${i} failed: ${e.message}\n`);
    }
    if ((i + 1) % 10 === 0) process.stderr.write(`  seeded ${i + 1}/${TENANTS}\n`);
  }
  fs.writeFileSync(path.join(__dirname, 'tenants.json'), JSON.stringify(out));
  process.stderr.write(`\n✔ ${out.length} tenants (${failed} failed) → loadtest/tenants.json\n`);
  await adminPool.end();
}

main().catch((e) => {
  console.error(e);
  process.exitCode = 1;
});
