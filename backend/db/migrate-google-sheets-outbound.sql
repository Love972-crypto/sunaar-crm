-- ============================================================================
-- Day 117 — Google Sheets OUTBOUND status mirror (CRM → Sheet). Additive/idempotent ALTER on
-- sheet_sync_bindings. The per-row echo-prevention columns (last_outbound_hash, last_pushed_at) were
-- already created on sheet_sync_rows in D116 (migrate-google-sheets.sql) RESERVED for this day.
--
-- v1 = a ONE-WAY mirror into RESERVED columns (CRM Stage / CRM Updated, + CRM Owner only when opted
-- in), strictly OPT-IN (outbound_enabled DEFAULT FALSE), gated on the writable OAuth scope. No
-- changed-row inbound, no bidirectional conflict (CRM owns the reserved columns). See
-- docs/GOOGLE-SHEETS-SYNC-DECISION.md.
--
-- 🚩 OWNER runs (additive ALTER on an already-RLS-enabled table → NO rls.sql change, NO migrate:rls):
--     node db/run-sql.js migrate-google-sheets-outbound.sql
--   Registered in db/migrate-all.js `afterRls` (additive ALTER, like the other column-add migrations).
-- ============================================================================

BEGIN;

-- Opt-in + config for the outbound push (per binding).
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS outbound_enabled        BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS outbound_include_owner  BOOLEAN NOT NULL DEFAULT FALSE; -- 'CRM Owner' leaks staff names into a possibly-shared sheet → separate opt-in
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS outbound_enabled_at     TIMESTAMPTZ;
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS outbound_enabled_by     UUID;        -- audit: who turned it on
-- Resolved reserved-header → 0-based column index, discovered/appended on first push (by HEADER NAME,
-- never index — robust to the user moving columns).
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS outbound_column_map     JSONB NOT NULL DEFAULT '{}'::jsonb;
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS outbound_headers_written BOOLEAN NOT NULL DEFAULT FALSE;
-- Last-push stats surfaced on the Connect page (so push-back is never a silent black box).
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS last_pushed_at          TIMESTAMPTZ;
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS last_rows_pushed        INTEGER NOT NULL DEFAULT 0;
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS last_rows_unmatched     INTEGER NOT NULL DEFAULT 0; -- sheet rows we couldn't locate (deleted/identity-edited) — surfaced honestly
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS last_push_error         TEXT;        -- 'insufficient_scope' | 'quota_exceeded' | 'sheet_not_writable' | ...

COMMIT;
