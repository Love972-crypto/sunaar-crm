const { adminPool } = require('./src/db');
const q = async (label, sql) => {
  try { const r = await adminPool.query(sql); console.log('\n===', label, '('+r.rowCount+') ==='); console.table(r.rows); }
  catch (e) { console.log('\n===', label, '(ERROR) ===', e.message); }
};
(async () => {
  await q('9220506032 ANYWHERE (any tenant)',
    "SELECT tenant_id, name, phone_e164, deleted_at, created_at FROM anvatrix.customers WHERE phone_e164 LIKE '%9220506032%'");
  await q('customers created in last 3h (any tenant)',
    "SELECT tenant_id, name, phone_e164, created_at FROM anvatrix.customers WHERE created_at > now() - interval '3 hours' ORDER BY created_at DESC");
  await q('idempotency_keys last 3h (replay check)',
    "SELECT tenant_id, endpoint, status, response_code, created_at FROM anvatrix.idempotency_keys WHERE created_at > now() - interval '3 hours' ORDER BY created_at DESC LIMIT 15");
  process.exit();
})();
