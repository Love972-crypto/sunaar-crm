// ============================================================================
// Anvatrix AI CRM — lead deduplication + re-engagement (Finalblueprint §7.3)
// ============================================================================
// dedupCustomer() runs INSIDE a tenant context (req.db, app.tenant_id set) so RLS
// already scopes every query to the caller's tenant. We still pass tenantId
// explicitly so each query leads with tenant_id and uses the right index
// (ux_cust_tenant_phone, ix_cust_name_trgm, …). Fuzzy name matching uses pg_trgm
// similarity(); the trigram GIN index ix_cust_name_trgm backs it.
//
// Callers normalize first (normalize.js → normalizePhone/normalizeEmail), then
// hand the canonical phoneE164 / emailNormalized in here.

// §7.3 fuzzy-name thresholds.
const NAME_SIM_STRONG = 0.85;   // Tier 2: same email AND name ≥ 0.85 → auto-merge
const NAME_SIM_SOFT = 0.92;     // Tier 3: name ≥ 0.92 AND same city → review

// §7.3 re-engagement window boundaries (milliseconds).
const MS_24H = 24 * 60 * 60 * 1000;
const MS_30D = 30 * MS_24H;
const MS_180D = 180 * MS_24H;

// Find the strongest existing-customer match for an incoming lead and return how
// to handle it. Tiers (§7.3), strongest first — the first hit wins:
//   { tier:1, level:'hard',   action:'auto_merge',   reason:'exact_phone',     customer }
//   { tier:2, level:'strong', action:'auto_merge',   reason:'email_plus_name', customer }
//   { tier:3, level:'soft',   action:'review',       reason:'email_only',      customer }
//   { tier:3, level:'soft',   action:'review',       reason:'name_city_092',   customer }
//   { tier:4, level:'weak',   action:'warn_similar', reason:'name_city',       customer }
// or null when nothing matches (→ create a brand-new customer).
//
// Note: §7.3 Tier 2 also allows "same company" as the strengthening signal, but
// the customers table has no company column (it would live in custom_fields,
// which is tenant-specific) — so we strengthen on fuzzy name only here.
async function dedupCustomer(
  db,
  { tenantId, phoneE164 = null, emailNormalized = null, name = null, city = null }
) {
  // ── Tier 1 (Hard): same tenant + same phone_e164 → auto-merge ──────────────
  if (phoneE164) {
    const { rows } = await db.query(
      `SELECT * FROM anvatrix.customers
        WHERE tenant_id = $1 AND phone_e164 = $2 AND deleted_at IS NULL
        ORDER BY created_at ASC
        LIMIT 1`,
      [tenantId, phoneE164]
    );
    if (rows[0]) {
      return { tier: 1, level: 'hard', action: 'auto_merge', reason: 'exact_phone', customer: rows[0] };
    }
  }

  // ── Tier 2 / 3 (email): same email; strong if fuzzy name ≥ 0.85 ────────────
  if (emailNormalized) {
    const { rows } = await db.query(
      `SELECT *, similarity(coalesce(name, ''), $3) AS name_sim
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND email_normalized = $2 AND deleted_at IS NULL
        ORDER BY similarity(coalesce(name, ''), $3) DESC, created_at ASC
        LIMIT 1`,
      [tenantId, emailNormalized, name || '']
    );
    if (rows[0]) {
      const strong = name != null && Number(rows[0].name_sim) >= NAME_SIM_STRONG;
      return strong
        ? { tier: 2, level: 'strong', action: 'auto_merge', reason: 'email_plus_name', customer: rows[0] }
        : { tier: 3, level: 'soft', action: 'review', reason: 'email_only', customer: rows[0] };
    }
  }

  // ── Tier 3 (Soft, alt): fuzzy name ≥ 0.92 + same city → review ─────────────
  if (name && city) {
    const { rows } = await db.query(
      `SELECT *, similarity(name, $2) AS name_sim
         FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL
          AND city IS NOT NULL AND lower(city) = lower($3)
          AND similarity(name, $2) >= $4
        ORDER BY similarity(name, $2) DESC, created_at ASC
        LIMIT 1`,
      [tenantId, name, city, NAME_SIM_SOFT]
    );
    if (rows[0]) {
      return { tier: 3, level: 'soft', action: 'review', reason: 'name_city_092', customer: rows[0] };
    }
  }

  // ── Tier 4 (Weak): same name + same city, no contact match → warn ──────────
  if (name && city) {
    const { rows } = await db.query(
      `SELECT * FROM anvatrix.customers
        WHERE tenant_id = $1 AND deleted_at IS NULL
          AND lower(name) = lower($2)
          AND city IS NOT NULL AND lower(city) = lower($3)
        ORDER BY created_at ASC
        LIMIT 1`,
      [tenantId, name, city]
    );
    if (rows[0]) {
      return { tier: 4, level: 'weak', action: 'warn_similar', reason: 'name_city', customer: rows[0] };
    }
  }

  return null;
}

// Classify the re-engagement window for a matched customer (§7.3). Pure (no DB),
// so it unit-tests trivially. Drives whether a re-contact is just a new "touch"
// on the existing lead or a full merge/re-open. `now` is injectable for tests.
//   < 24h    → 'new_touch'        : append a customer_sources row, do NOT create a new lead
//   24h–30d  → 'reengage'         : merge, reset last_engaged_at, trigger re-engagement
//   30d–180d → 'reengage_dormant' : merge + lifecycle_stage='re_engaged', optional reassign
//   > 180d   → 'reopen'           : merge, flag 're_opened_after_dormancy' (tenant-configurable)
// A null/unknown last-engaged time falls back to 'reopen' (treat as long-dormant).
function classifyReengagement(lastEngagedAt, now = new Date()) {
  const last = lastEngagedAt == null ? null : new Date(lastEngagedAt);
  if (!last || Number.isNaN(last.getTime())) {
    return { window: 'reopen', ageMs: null, appendSourceOnly: false };
  }
  const ageMs = now.getTime() - last.getTime();
  if (ageMs < MS_24H) return { window: 'new_touch', ageMs, appendSourceOnly: true };
  if (ageMs < MS_30D) return { window: 'reengage', ageMs, appendSourceOnly: false };
  if (ageMs < MS_180D) return { window: 'reengage_dormant', ageMs, appendSourceOnly: false };
  return { window: 'reopen', ageMs, appendSourceOnly: false };
}

// Race-safe create-or-touch keyed on the partial unique index ux_cust_tenant_phone
// — (tenant_id, phone_e164) WHERE phone_e164 IS NOT NULL AND deleted_at IS NULL.
// Two concurrent inserts of the same number: one wins the INSERT, the other falls
// into DO UPDATE instead of throwing a unique violation (§7.3 race handling). The
// ON CONFLICT target MUST repeat the index predicate so Postgres can infer the
// PARTIAL index. The DO UPDATE only "touches" the row — it never clobbers an
// existing non-null value with an incoming null. Returns { customer, inserted },
// where inserted=true means a new row was created (Postgres xmax=0 trick).
//
// Requires a non-null phoneE164 (there is no unique key to conflict on otherwise);
// phone-less leads should dedup on email/name and INSERT directly.
async function upsertCustomerByPhone(db, fields) {
  const {
    tenantId,
    name,
    phoneE164,
    phoneType = null,
    email = null,
    emailNormalized = null,
    assignedAgentId = null,
    branchId = null,
    lifecycleStage = 'lead',
    consentSource = null,
    createdBy = null,
  } = fields;

  if (!phoneE164) throw new Error('upsertCustomerByPhone: phoneE164 is required');

  const { rows } = await db.query(
    `INSERT INTO anvatrix.customers AS c
       (tenant_id, name, phone_e164, phone_type, email, email_normalized,
        assigned_agent_id, branch_id, lifecycle_stage, consent_source, created_by,
        first_contacted_at, last_contacted_at, last_engaged_at)
     VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, now(), now(), now())
     ON CONFLICT (tenant_id, phone_e164) WHERE phone_e164 IS NOT NULL AND deleted_at IS NULL
     DO UPDATE SET
       email             = COALESCE(c.email, EXCLUDED.email),
       email_normalized  = COALESCE(c.email_normalized, EXCLUDED.email_normalized),
       phone_type        = COALESCE(c.phone_type, EXCLUDED.phone_type),
       assigned_agent_id = COALESCE(c.assigned_agent_id, EXCLUDED.assigned_agent_id),
       branch_id         = COALESCE(c.branch_id, EXCLUDED.branch_id),
       last_contacted_at = now(),
       last_engaged_at   = now(),
       updated_at        = now()
     RETURNING c.*, (xmax = 0) AS inserted`,
    [tenantId, name, phoneE164, phoneType, email, emailNormalized,
     assignedAgentId, branchId, lifecycleStage, consentSource, createdBy]
  );

  const row = rows[0];
  const inserted = row.inserted === true;
  delete row.inserted;
  return { customer: row, inserted };
}

module.exports = {
  dedupCustomer,
  classifyReengagement,
  upsertCustomerByPhone,
  NAME_SIM_STRONG,
  NAME_SIM_SOFT,
};
