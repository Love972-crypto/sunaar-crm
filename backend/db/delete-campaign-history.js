'use strict';
// ============================================================================
// Delete WhatsApp campaign (broadcast) history for ONE tenant. OWNER-HAND.
//
//   # dry run — prints what WOULD be deleted, deletes nothing:
//   node db/delete-campaign-history.js <tenant-slug-or-uuid>
//
//   # actually delete (scoped to that tenant only):
//   node db/delete-campaign-history.js <tenant-slug-or-uuid> --confirm
//
//   # also wipe the broadcast messages from the conversation threads (the duplicate
//   # outbound template rows in customer_communications) — add --with-messages:
//   node db/delete-campaign-history.js <tenant-slug-or-uuid> --confirm --with-messages
//
// Deleting wa_broadcast_jobs CASCADEs wa_broadcast_recipients (FK ON DELETE CASCADE).
// customer_communications has NO cascade, so its broadcast rows are removed explicitly
// ONLY when --with-messages is passed. Everything runs in ONE transaction, tenant-scoped.
// ============================================================================
const { makeOwnerPool } = require('../src/db');

async function main() {
  const arg = process.argv[2];
  const confirm = process.argv.includes('--confirm');
  const withMessages = process.argv.includes('--with-messages');
  if (!arg) {
    console.error('Usage: node db/delete-campaign-history.js <tenant-slug-or-uuid> [--confirm] [--with-messages]');
    process.exitCode = 1;
    return;
  }
  const isUuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(arg);
  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    const t = await client.query(
      `SELECT id, slug, name FROM anvatrix.tenants WHERE ${isUuid ? 'id = $1' : 'slug = $1'}`,
      [arg],
    );
    if (!t.rows.length) {
      console.error(`No tenant found for "${arg}".`);
      process.exitCode = 1;
      return;
    }
    const tenant = t.rows[0];
    console.log(`Tenant: ${tenant.name} (slug=${tenant.slug}, id=${tenant.id})`);

    const counts = await client.query(
      `SELECT
         (SELECT count(*) FROM anvatrix.wa_broadcast_jobs WHERE tenant_id = $1)        AS jobs,
         (SELECT count(*) FROM anvatrix.wa_broadcast_recipients WHERE tenant_id = $1)  AS recipients,
         (SELECT count(*) FROM anvatrix.customer_communications cc
            WHERE cc.tenant_id = $1 AND cc.channel = 'whatsapp' AND cc.direction = 'outbound'
              AND EXISTS (SELECT 1 FROM anvatrix.wa_broadcast_recipients r
                           WHERE r.tenant_id = $1 AND r.comm_id = cc.id)) AS broadcast_messages`,
      [tenant.id],
    );
    const c = counts.rows[0];
    console.log(`Would delete → jobs: ${c.jobs}, recipients: ${c.recipients}` +
      (withMessages ? `, broadcast messages: ${c.broadcast_messages}` : ` (broadcast messages kept; pass --with-messages to also remove the ${c.broadcast_messages} conversation rows)`));

    if (!confirm) {
      console.log('\nDry run — nothing deleted. Re-run with --confirm to delete.');
      return;
    }

    await client.query('BEGIN');
    if (withMessages) {
      await client.query(
        `DELETE FROM anvatrix.customer_communications cc
          USING anvatrix.wa_broadcast_recipients r
          WHERE cc.tenant_id = $1 AND r.tenant_id = $1 AND r.comm_id = cc.id`,
        [tenant.id],
      );
    }
    // Deleting jobs cascades recipients; delete recipients explicitly first is also fine.
    const delJobs = await client.query(
      'DELETE FROM anvatrix.wa_broadcast_jobs WHERE tenant_id = $1', [tenant.id],
    );
    await client.query('COMMIT');
    console.log(`\nDeleted ${delJobs.rowCount} job(s) (recipients cascaded)${withMessages ? ' + broadcast messages' : ''}. Done.`);
  } catch (e) {
    await client.query('ROLLBACK').catch(() => {});
    console.error('DELETE failed (rolled back):', e.message);
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
