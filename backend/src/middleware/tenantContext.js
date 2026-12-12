const { pool } = require('../db');
const logger = require('../logger');
const { isRequestIpAllowed } = require('./ipGate');

// Opens a transaction-scoped DB client with RLS context set from req.auth and
// attaches it as req.db. Every query a handler runs on req.db sees only the
// caller's tenant rows (once db/rls.sql is applied). The transaction COMMITs
// when the response finishes cleanly (status < 500) and ROLLBACKs on error,
// 5xx, or a dropped connection.
//
// Transaction-local context — set_config(..., is_local => true), i.e. SET LOCAL —
// is mandatory: under Neon/pgBouncer pooling a session-level SET would leak
// context onto other multiplexed sessions (Finalblueprint §5.3). SET LOCAL can't
// take a bind param ($1), so set_config() is the parameterizable equivalent.
async function tenantContext(req, res, next) {
  if (!req.auth || !req.auth.tenantId) {
    return res.status(401).json({ error: 'unauthenticated' });
  }

  // Day 183 — per-tenant IP allowlist, checked BEFORE a DB txn is opened (a blocked IP costs nothing).
  // Shared with ipGate (used on routes that skip tenantContext) so the rule + the device-sync exemption
  // live in one place.
  if (!(await isRequestIpAllowed(req))) {
    return res.status(403).json({ error: 'ip_not_allowed' });
  }

  let client;
  try {
    client = await pool.connect();
    await client.query('BEGIN');
    // Pin the schema resolution path for this txn. Tables are anvatrix-qualified
    // everywhere, but UNqualified extension functions (e.g. pg_trgm's similarity(),
    // which db/schema.sql installs INTO the anvatrix schema via its leading
    // `SET search_path = anvatrix, public`) need anvatrix on the path or they fail
    // with "function similarity(text, unknown) does not exist". SET LOCAL keeps it
    // txn-scoped — pgBouncer-safe, exactly like the set_config calls below (§5.3).
    await client.query('SET LOCAL search_path = anvatrix, public');
    await client.query("SELECT set_config('app.tenant_id', $1, true)", [req.auth.tenantId]);
    if (req.auth.userId) await client.query("SELECT set_config('app.user_id', $1, true)", [req.auth.userId]);
    if (req.auth.role) await client.query("SELECT set_config('app.role', $1, true)", [req.auth.role]);
  } catch (e) {
    if (client) client.release();
    return next(e);
  }

  req.db = client;
  // Post-commit hooks (e.g. best-effort FCM push) — run ONLY after a successful COMMIT, on
  // adminPool/a fresh client (req.db is released by then). Soft-fail; never touch the response.
  req.afterCommit = [];
  let settled = false;
  let committed = false;

  // Day 206 — READ-YOUR-WRITES. The old design committed on res 'finish', i.e. AFTER the
  // response bytes were flushed: a fast client's immediate GET-after-POST could miss its own
  // just-acknowledged write (and every test asserting the DB right after an API call raced
  // the commit — the suite's whole under-load flake class). res.end is wrapped so the txn
  // settles (COMMIT for <500, ROLLBACK otherwise) BEFORE the body leaves the process. As a
  // bonus the response can no longer LIE: if the COMMIT itself fails before headers are out,
  // the client gets a 500 instead of a success body for a write that never persisted.
  const settle = async (abort = false) => {
    if (settled) return;
    settled = true;
    try {
      if (abort || res.statusCode >= 500) {
        await client.query('ROLLBACK');
      } else {
        await client.query('COMMIT');
        committed = true;
      }
    } catch (e) {
      logger.error({ err: e.message }, '[tenantContext] settle failed');
    } finally {
      client.release();
    }
  };

  const origEnd = res.end;
  res.end = function end(...args) {
    if (settled) return origEnd.apply(this, args);
    settle().then(() => {
      if (!committed && res.statusCode < 500 && !res.headersSent) {
        // The handler produced a success body but the COMMIT failed — do not lie.
        res.statusCode = 500;
        origEnd.call(this, JSON.stringify({ error: 'internal_error' }));
        return;
      }
      origEnd.apply(this, args);
    });
    return this;
  };

  // Side effects fire AFTER the response is fully sent (they are best-effort — FCM pushes
  // etc. — and must not add latency before the body), and ONLY for a COMMITTED txn.
  res.on('finish', async () => {
    if (!committed) return;
    for (const fn of req.afterCommit) {
      try {
        // eslint-disable-next-line no-await-in-loop
        await fn();
      } catch (e) {
        logger.warn({ err: e.message }, '[tenantContext] afterCommit hook failed (soft)');
      }
    }
  });
  // Client aborted before the handler ended the response → the wrapped end never ran.
  res.on('close', () => settle(!res.writableEnded));

  next();
}

module.exports = { tenantContext };
