'use strict';
// ════════════════════════════════════════════════════════════════════════════════
// Break-glass recovery — clear a tenant's IP allowlist (Day 183).
//
// If a tenant's office IP drifts (DHCP renewal / VPN / ISP reassignment / IPv6 prefix rotation) OUTSIDE
// a saved non-empty allowlist, the tenant is locked out — and BOTH in-product routes that could clear the
// list (PUT /v1/security/config, PATCH /v1/settings) are themselves IP-gated, so there is no in-app
// escape. This script runs on the SERVER (adminPool, no IP gate) to empty the allowlist. The session
// timeout and every other setting are left untouched.
//
//   cd backend && node scripts/clear-ip-allowlist.js <tenant-slug-or-id>
//
// The in-process cache clears within 60s; restart the backend to apply instantly.
// ════════════════════════════════════════════════════════════════════════════════
require('dotenv').config();
const { adminPool } = require('../src/db');

async function main() {
  const arg = (process.argv[2] || '').trim();
  if (!arg) {
    console.error('Usage: node scripts/clear-ip-allowlist.js <tenant-slug-or-id>');
    process.exit(1);
  }
  const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(arg);
  const where = isUuid ? 'id = $1' : 'slug = $1';
  const { rows } = await adminPool.query(
    `UPDATE anvatrix.tenants
        SET settings = jsonb_set(
          coalesce(settings, '{}'::jsonb),
          '{security}',
          coalesce(settings -> 'security', '{}'::jsonb) || '{"ip_allowlist": []}'::jsonb
        )
      WHERE ${where}
      RETURNING id, slug, settings -> 'security' AS security`,
    [arg]
  );
  if (rows.length === 0) {
    console.error(`No tenant matched: ${arg}`);
    process.exit(2);
  }
  console.log(`Cleared ip_allowlist for tenant ${rows[0].slug} (${rows[0].id}).`);
  console.log('security now:', JSON.stringify(rows[0].security));
  console.log('The IP allowlist is now empty (allow-all). Cache clears within 60s, or restart the backend.');
  await adminPool.end();
}

main().catch((e) => {
  console.error(e);
  process.exit(1);
});
