// ============================================================================
// Anvatrix AI CRM — Stripe-pattern API idempotency (Finalblueprint §7.12.1)
// ============================================================================
// A write request may carry an `Idempotency-Key` header. We record the key (scoped
// to the tenant) BEFORE running the handler; a retry with the SAME key replays the
// stored response instead of executing the write twice.
//
// MOUNT ORDER: authRequired → tenantContext → idempotency → handler.
//   - needs req.auth.tenantId (the key is per-tenant, PK (tenant_id, key)), and
//   - needs req.db: the claim/replay/persist all run INSIDE the request's tenant
//     transaction. That gives clean lifecycle for free:
//       • handler succeeds (2xx)  → row marked 'completed' + body cached, txn COMMITs
//       • client error    (4xx)   → pending row DELETEd (key freed), txn COMMITs
//       • server error    (5xx)   → tenantContext ROLLBACKs → pending row vanishes
//     so a 4xx/5xx never leaves a poisoned 'pending' row blocking honest retries.
//
// Race safety: the claim is INSERT … ON CONFLICT (tenant_id, key) DO NOTHING. The
// FIRST request inserts 'pending'; a concurrent second blocks on the PK lock until
// the first's txn settles, then sees 'completed' (replay) or a freed key (retry).
//
// Header is OPTIONAL here — absent key ⇒ pass through untouched. Per-endpoint
// "key required" enforcement (the §7.12.1 V1 list) is a separate concern; this
// middleware only deduplicates when a key is actually supplied.

const { sha256 } = require('../services/tokens');
const logger = require('../logger');

// UUID v4 OR an opaque 8–255 char token (letters/digits/-._:). Reject anything
// wilder so a junk header can't bloat the table or smuggle weird bytes.
const KEY_RE = /^[A-Za-z0-9._:-]{8,255}$/;

function idempotency(req, res, next) {
  const key = req.get('Idempotency-Key');
  if (!key) return next();                                   // no key → no dedupe
  if (!KEY_RE.test(key)) return res.status(400).json({ error: 'invalid_idempotency_key' });
  // Defensive: this middleware is meaningless without tenant context + a txn client.
  if (!req.auth || !req.auth.tenantId || !req.db) return next();

  const tenantId = req.auth.tenantId;
  const endpoint = (req.baseUrl || '') + (req.path || '');   // e.g. /v1/customers
  const reqHash = sha256(`${req.method} ${endpoint} ${JSON.stringify(req.body ?? null)}`);

  (async () => {
    // ── Claim the key (race-safe) ────────────────────────────────────────────
    const claim = await req.db.query(
      `INSERT INTO anvatrix.idempotency_keys (tenant_id, key, endpoint, request_hash, status)
       VALUES ($1, $2, $3, $4, 'pending')
       ON CONFLICT (tenant_id, key) DO NOTHING
       RETURNING key`,
      [tenantId, key, endpoint, reqHash]
    );

    // ── Duplicate: someone already holds this key ───────────────────────────-
    if (claim.rowCount === 0) {
      const { rows } = await req.db.query(
        `SELECT request_hash, status, response_code, response_body
           FROM anvatrix.idempotency_keys WHERE tenant_id = $1 AND key = $2`,
        [tenantId, key]
      );
      const existing = rows[0];
      if (!existing) return next();                          // expired in the gap → treat as fresh
      if (existing.request_hash !== reqHash) {
        // Same key, different request = client bug. Never replay the wrong body.
        return res.status(422).json({ error: 'idempotency_key_reused_with_different_body' });
      }
      if (existing.status === 'completed') {
        res.set('Idempotent-Replayed', 'true');
        return res.status(existing.response_code || 200).json(existing.response_body);
      }
      // 'pending' (a sibling request is mid-flight) or 'failed' → tell client to retry.
      return res.status(409).json({ error: 'request_in_progress' });
    }

    // ── We own the key: capture the handler's result to cache/free it ────────-
    // Wrapping res.json lets us persist BEFORE the bytes flush. We return the
    // DB promise so origJson() only runs after the write resolves — keeping it
    // inside the open transaction (which tenantContext COMMITs on 'finish').
    const origJson = res.json.bind(res);
    let finalized = false;
    res.json = (body) => {
      if (finalized) return origJson(body);
      finalized = true;
      const code = res.statusCode;

      if (code >= 200 && code < 300) {
        return req.db
          .query(
            `UPDATE anvatrix.idempotency_keys
                SET status = 'completed', response_code = $1, response_body = $2::jsonb
              WHERE tenant_id = $3 AND key = $4`,
            [code, JSON.stringify(body ?? null), tenantId, key]
          )
          .then(() => origJson(body))
          .catch((e) => {
            logger.warn({ err: e.message }, '[idempotency] result persist failed');
            return origJson(body);
          });
      }

      if (code >= 400 && code < 500) {
        // Client error: free the key so a corrected retry isn't stuck on 'pending'.
        // (This txn COMMITs — a 4xx is < 500 — so the DELETE actually sticks.)
        return req.db
          .query(
            `DELETE FROM anvatrix.idempotency_keys
              WHERE tenant_id = $1 AND key = $2 AND status = 'pending'`,
            [tenantId, key]
          )
          .then(() => origJson(body))
          .catch((e) => {
            logger.warn({ err: e.message }, '[idempotency] pending cleanup failed');
            return origJson(body);
          });
      }

      // 5xx → tenantContext ROLLBACKs the whole txn, which removes the pending row.
      return origJson(body);
    };

    next();
  })().catch(next);
}

module.exports = { idempotency };
