const express = require('express');
const { query } = require('../db');
const { isActive: tracingActive } = require('../tracing');
const planCache = require('../services/planCache');

const router = express.Router();

// Liveness — never touches the DB, always fast. `tracing` is a Day-201 boolean ONLY
// (is OTLP export live in this process); `cache` is the Day-204 planCache counters
// (enabled/entries/hits/misses — no keys, no tenant data).
router.get('/', (req, res) => {
  res.json({
    ok: true,
    service: 'anvatrix-backend',
    time: new Date().toISOString(),
    tracing: tracingActive(),
    cache: planCache.healthStats(),
  });
});

// Readiness — confirms the DB is reachable and the anvatrix schema exists.
router.get('/db', async (req, res) => {
  try {
    const { rows } = await query(
      `SELECT current_database() AS db,
              EXISTS (
                SELECT 1 FROM information_schema.schemata WHERE schema_name = 'anvatrix'
              ) AS schema_ready`
    );
    res.json({ ok: true, database: rows[0].db, schema_ready: rows[0].schema_ready });
  } catch {
    res.status(503).json({ ok: false, error: 'db_unreachable' });
  }
});

module.exports = router;
