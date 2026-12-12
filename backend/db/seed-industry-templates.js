// Seed the industry_templates catalog (OWNER-HAND, idempotent). Run after the table
// exists (Day 36 migrate). Re-running updates each config in place.
//   node db/seed-industry-templates.js
// Every config is zod-validated BEFORE any DB write — a malformed template never seeds.
const { makeOwnerPool } = require('../src/db');
const logger = require('../src/logger');
const { configSchema, TEMPLATE_CATALOG } = require('../src/services/templates');

async function main() {
  for (const t of TEMPLATE_CATALOG) {
    try {
      configSchema.parse(t.config);
    } catch (e) {
      logger.error({ key: t.key, err: e.message }, '[seed-templates] invalid config — aborting');
      process.exitCode = 1;
      return;
    }
  }

  const pool = makeOwnerPool();
  const client = await pool.connect();
  try {
    for (const t of TEMPLATE_CATALOG) {
      await client.query(
        `INSERT INTO anvatrix.industry_templates (key, name, version, config, is_active)
              VALUES ($1, $2, $3, $4, TRUE)
         ON CONFLICT (key) DO UPDATE SET
              name = EXCLUDED.name, version = EXCLUDED.version, config = EXCLUDED.config,
              is_active = TRUE, updated_at = now()`,
        [t.key, t.name, t.version, JSON.stringify(t.config)]
      );
      logger.info({ key: t.key }, '[seed-templates] seeded');
    }
    logger.info({ count: TEMPLATE_CATALOG.length }, '[seed-templates] done');
  } catch (e) {
    logger.error({ err: e.message }, '[seed-templates] failed');
    process.exitCode = 1;
  } finally {
    client.release();
    await pool.end();
  }
}

main();
