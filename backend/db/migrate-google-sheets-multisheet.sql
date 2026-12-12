-- ============================================================================
-- Google Sheets lead sync — MULTI-SHEET (Day 116 v2). A tenant can now connect MANY spreadsheets /
-- tabs (each an independent sheet_sync_bindings row — the schema already allowed this; the route +
-- UI were the single-binding limit). This migration adds ONE display column so each connect-page
-- card can show "<File title> — <Tab>".
--
-- Additive + idempotent. GRACEFUL: routes guard reads on this column (titleColReady), so multi-sheet
-- works WITHOUT running this — the cards just show the tab title until it lands.
--
-- 🚩 OWNER runs (no migrate:rls needed — additive column on an existing tenant-scoped table):
--     node db/run-sql.js migrate-google-sheets-multisheet.sql
-- ============================================================================

BEGIN;

-- The spreadsheet's FILE title (e.g. "Leads"), distinct from sheet_title (the TAB, e.g. "Sheet1").
-- Populated by POST /binding from the probe-read metadata; nullable so existing rows are valid and
-- backfill lazily on the next re-bind.
ALTER TABLE anvatrix.sheet_sync_bindings ADD COLUMN IF NOT EXISTS spreadsheet_title TEXT;

COMMIT;
