// One-time: idempotently create the two RLS login roles on Neon using the
// passwords already in backend/.env. Connects as the owner (DATABASE_URL).
require('dotenv').config();
const { makeOwnerPool } = require('../src/db');
const e = process.env;
const roles = [
  ['anvatrix_app', e.ANVATRIX_APP_DB_PASSWORD],
  ['anvatrix_platform_app', e.ANVATRIX_PLATFORM_DB_PASSWORD],
];
(async () => {
  const pool = makeOwnerPool();
  try {
    for (const [role, pw] of roles) {
      if (!pw) throw new Error(`missing password for ${role} in .env`);
      const esc = pw.replace(/'/g, "''");
      const exists = await pool.query('SELECT 1 FROM pg_roles WHERE rolname=$1', [role]);
      if (exists.rowCount === 0) {
        await pool.query(`CREATE ROLE ${role} LOGIN PASSWORD '${esc}' NOINHERIT`);
        console.log('created role:', role);
      } else {
        await pool.query(`ALTER ROLE ${role} LOGIN PASSWORD '${esc}' NOINHERIT`);
        console.log('role existed, password synced:', role);
      }
    }
    console.log('✅ RLS roles ready');
  } catch (err) {
    console.error('FAILED:', err.message);
    process.exitCode = 1;
  } finally {
    await pool.end();
  }
})();
