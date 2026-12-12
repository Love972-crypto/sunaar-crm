-- ============================================================================
-- Day 116 — Google Sheets lead sync (external lead source #4, Sprint 24/W24).
-- INBOUND, create-only: a tenant-bound Google Sheet's new rows become CRM leads via the
-- existing services/leadIngest.js pipeline, polled by jobs/googleSheetsSyncSweeper.js.
-- See docs/GOOGLE-SHEETS-SYNC-DECISION.md for the locked design (polling not webhook,
-- OAuth refresh, content-hash dedup, bulk-import consent posture, go-live gate).
--
-- Additive / idempotent. 🚩 OWNER runs:
--     node db/run-sql.js migrate-google-sheets.sql
--     npm run migrate:rls       ← REQUIRED: sheet_sync_bindings / sheet_sync_rows /
--                                 google_oauth_sessions are NEW tenant-scoped tables, appended to
--                                 the db/rls.sql FOREACH array (they hold ENCRYPTED Google refresh
--                                 tokens + customer mappings — omitting any = a SILENT cross-tenant leak).
--   Registered in db/migrate-all.js `beforeRls` so a fresh-DB `npm run migrate:all` creates them
--   before the RLS step automatically.
-- ============================================================================

BEGIN;

-- ── 1. Extend channel_connections to hold Google OAuth (one row per tenant) ──────────────────
-- Google tokens reuse the AES-256-GCM page_token_enc for the (short-lived) access token, plus a
-- refresh_token_enc + token_expires_at (NET-NEW: FB page tokens were long-lived, so no refresh
-- columns existed). external_account_id = 'google:'+tenantId (tenant-scoped — sidesteps the FB
-- global UNIQUE(platform, external_account_id) hijack semantics; Google Sheets is POLLED, so the
-- sweeper already knows the tenant and never needs to resolve an account id → tenant). status enum
-- is unchanged: a dead/revoked Google token reuses 'token_expired' so the Connect-page banner stays
-- uniform with Facebook.
ALTER TABLE anvatrix.channel_connections DROP CONSTRAINT IF EXISTS channel_connections_platform_check;
ALTER TABLE anvatrix.channel_connections ADD CONSTRAINT channel_connections_platform_check
  CHECK (platform IN ('whatsapp', 'facebook', 'instagram', 'google'));

ALTER TABLE anvatrix.channel_connections ADD COLUMN IF NOT EXISTS refresh_token_enc  TEXT;
ALTER TABLE anvatrix.channel_connections ADD COLUMN IF NOT EXISTS token_expires_at   TIMESTAMPTZ;
ALTER TABLE anvatrix.channel_connections ADD COLUMN IF NOT EXISTS account_email      TEXT;  -- display label

-- ── 2. sheet_sync_bindings — the tenant ↔ sheet binding + column mapping ──────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.sheet_sync_bindings (
  id                  UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id           UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  spreadsheet_id      TEXT NOT NULL,                       -- Google spreadsheet id (parsed from the URL)
  spreadsheet_url     TEXT,                                -- the pasted URL, for display
  sheet_title         TEXT NOT NULL,                       -- the tab/worksheet title
  sheet_gid           BIGINT,                              -- tab gid (stable across tab renames; nullable)
  header_row          INTEGER NOT NULL DEFAULT 1,          -- 1-based row holding the headers
  column_map          JSONB   NOT NULL DEFAULT '{}'::jsonb,-- { "<sheet header>": "<crm field>" }
  -- Bulk-import consent posture (Vipin, D116): the admin attests a lawful basis to contact these
  -- people. This grants NO WhatsApp consent (txn/promo stay FALSE); it is the audit of the claim.
  lawful_basis_ack_by UUID,
  lawful_basis_ack_at TIMESTAMPTZ,
  status              TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active', 'paused', 'error')),
  last_synced_at      TIMESTAMPTZ,
  next_poll_at        TIMESTAMPTZ NOT NULL DEFAULT now(),  -- claim gate (mirrors ai_inbound_jobs.next_attempt_at)
  last_error          TEXT,
  -- last-sync stats surfaced on the Connect page so a sync is never a silent black box.
  last_rows_read      INTEGER NOT NULL DEFAULT 0,
  last_leads_added    INTEGER NOT NULL DEFAULT 0,
  last_rows_skipped   INTEGER NOT NULL DEFAULT 0,
  created_by          UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  created_at          TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at          TIMESTAMPTZ NOT NULL DEFAULT now()
);
-- One binding per (tenant, spreadsheet, tab).
CREATE UNIQUE INDEX IF NOT EXISTS ux_sheet_bindings_tenant_sheet
  ON anvatrix.sheet_sync_bindings (tenant_id, spreadsheet_id, sheet_title);
-- Claim index: the sweeper picks active bindings due to poll, ordered by next_poll_at.
CREATE INDEX IF NOT EXISTS ix_sheet_bindings_claim
  ON anvatrix.sheet_sync_bindings (status, next_poll_at);
CREATE INDEX IF NOT EXISTS ix_sheet_bindings_tenant
  ON anvatrix.sheet_sync_bindings (tenant_id);

-- ── 3. sheet_sync_rows — per-row identity map (idempotency + echo-prevention schema) ──────────
-- row_key = sha256(spreadsheetId | sheetTitle | normalizedPhone | normalizedEmail) — STABLE under
-- row insert/sort/delete (unlike row index). UNIQUE(binding_id, row_key) is the primary inbound
-- idempotency guarantee. A row is recorded even when SKIPPED (customer_id NULL) so a no-contact row
-- is not re-processed every tick. last_outbound_hash / last_pushed_at are created now but unused
-- until the D117 outbound push-back.
CREATE TABLE IF NOT EXISTS anvatrix.sheet_sync_rows (
  id                 UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id          UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  binding_id         UUID NOT NULL REFERENCES anvatrix.sheet_sync_bindings(id) ON DELETE CASCADE,
  row_key            TEXT NOT NULL,            -- stable sha256 identity (see above)
  customer_id        UUID,                     -- the created/matched lead (NULL when skipped)
  last_inbound_hash  TEXT,                     -- sha256 of the full mapped row WE last ingested
  last_outbound_hash TEXT,                     -- D117 outbound echo-prevention (reserved)
  last_pushed_at     TIMESTAMPTZ,              -- D117 (reserved)
  outcome            TEXT,                     -- created | merged | skipped_no_contact | suppressed | at_cap
  captured_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at         TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS ux_sheet_rows_binding_key
  ON anvatrix.sheet_sync_rows (binding_id, row_key);
CREATE INDEX IF NOT EXISTS ix_sheet_rows_tenant_binding
  ON anvatrix.sheet_sync_rows (tenant_id, binding_id);

-- ── 4. google_oauth_sessions — durable OAuth handoff (mirrors facebook_oauth_sessions) ────────
-- The /oauth/start (authed) writes a session; the PUBLIC /oauth/callback validates the state id,
-- exchanges the code, writes the encrypted tokens to channel_connections, and marks the session
-- ready; the SPA then reads it back by result id. Survives PM2 reloads / multi-worker callback.
CREATE TABLE IF NOT EXISTS anvatrix.google_oauth_sessions (
  id              TEXT PRIMARY KEY CHECK (length(id) BETWEEN 16 AND 128),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id) ON DELETE CASCADE,
  user_id         UUID NOT NULL,
  account_email   TEXT,                         -- the connected Google account (captured on callback)
  status          TEXT NOT NULL DEFAULT 'started' CHECK (status IN ('started', 'ready', 'error')),
  last_error      TEXT,
  expires_at      TIMESTAMPTZ NOT NULL,
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS ix_google_oauth_sessions_expiry
  ON anvatrix.google_oauth_sessions (expires_at);
CREATE INDEX IF NOT EXISTS ix_google_oauth_sessions_tenant_user
  ON anvatrix.google_oauth_sessions (tenant_id, user_id, status);

-- ── 5. Allow consent writes from the Google Sheets source ─────────────────────────────────────
-- consentManager.applyConsent(source='google_sheets') would 23514-violate consent_audit_log_source_check
-- and roll back the whole lead-create txn unless the CHECK includes it. Same DROP+re-ADD idiom as
-- migrate-lead-forms.sql added 'web_form'.
ALTER TABLE anvatrix.consent_audit_log DROP CONSTRAINT IF EXISTS consent_audit_log_source_check;
-- Keep the CURRENT accumulated source set. This repeatable file must not temporarily reject
-- webhook writes before migrate-lead-webhooks.sql runs later in the migrate:all sequence.
ALTER TABLE anvatrix.consent_audit_log ADD CONSTRAINT consent_audit_log_source_check
  CHECK (source IN ('ui', 'whatsapp_stop', 'bulk_import', 'system', 'web_form', 'google_sheets', 'webhook')) NOT VALID;

-- ── 6. Harden customer_sources idempotency (defense-in-depth) ─────────────────────────────────
-- customer_sources today has NO unique index on (tenant_id, source, source_subtype) — the existing
-- dup-probe is a SELECT, not a DB guarantee. Add a partial UNIQUE index so a concurrent double-create
-- of the same source row cannot slip through. CRASH-SAFE: if legacy duplicate rows already exist
-- (a historical race), fall back to a NON-unique index and warn, so this migration never hard-fails
-- a live DB.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1
      FROM anvatrix.customer_sources
     WHERE source_subtype IS NOT NULL
     GROUP BY tenant_id, source, source_subtype
    HAVING COUNT(*) > 1
  ) THEN
    CREATE UNIQUE INDEX IF NOT EXISTS ux_csrc_tenant_source_subtype
      ON anvatrix.customer_sources (tenant_id, source, source_subtype)
      WHERE source_subtype IS NOT NULL;
  ELSE
    RAISE WARNING 'customer_sources has duplicate (tenant_id, source, source_subtype) rows — creating a NON-unique index; de-dupe then replace with the unique index.';
    CREATE INDEX IF NOT EXISTS ix_csrc_tenant_source_subtype
      ON anvatrix.customer_sources (tenant_id, source, source_subtype)
      WHERE source_subtype IS NOT NULL;
  END IF;
END $$;

COMMIT;
