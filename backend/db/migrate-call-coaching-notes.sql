-- ============================================================================
-- Day 94 — call-recording coaching flag + quick agent notes (§7.7).
--
-- Adds the "mark important" flag to call_logs (the row that ALWAYS exists — a
-- missed / log-only call with no recording must still be flaggable for coaching),
-- and a call_notes table for quick agent notes attached to a call. call_notes is a
-- TABLE (not a single column) so each note carries author + timestamp, and so the
-- Day-99 manager-coaching workflow can append note_type='manager_feedback' rows
-- with NO further data migration.
--
-- ADDITIVE + idempotent (safe to re-run).
--
-- RLS: call_logs is ALREADY in the rls.sql FOREACH loop, so the new columns inherit
-- the existing tenant_iso policy with no rls.sql change. call_notes is a NEW
-- tenant_id table → it is added to the rls.sql loop in this SAME change (a tenant_id
-- table left out of that loop is a SILENT cross-tenant leak). This migration therefore
-- runs in migrate-all.js's `beforeRls` list so call_notes exists before the RLS step.
--
-- OWNER-HAND (never auto-run):
--   cd backend && node db/run-sql.js migrate-call-coaching-notes.sql
--
-- Wrapped in BEGIN/COMMIT so a partial run (e.g. the flagged_by FK failing) rolls
-- back cleanly and the file stays re-runnable — never a half-applied state where
-- callCoachingReady() probes true for one half and the four Day-94 routes 503 forever.
-- ============================================================================
BEGIN;
SET LOCAL search_path = anvatrix, public;

-- ── T4: "mark important" coaching flag on call_logs ─────────────────────────
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS is_important BOOLEAN NOT NULL DEFAULT FALSE;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS flagged_by UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL;
ALTER TABLE anvatrix.call_logs
  ADD COLUMN IF NOT EXISTS flagged_at TIMESTAMPTZ;

-- Powers the Day-99 manager "Coaching review" queue (flagged calls, newest first)
-- without scanning the full table.
CREATE INDEX IF NOT EXISTS ix_call_logs_tenant_important
  ON anvatrix.call_logs (tenant_id, occurred_at DESC)
  WHERE is_important = TRUE;

-- ── T5: quick agent notes attached to a call ────────────────────────────────
CREATE TABLE IF NOT EXISTS anvatrix.call_notes (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  tenant_id       UUID NOT NULL REFERENCES anvatrix.tenants(id),
  call_log_id     UUID NOT NULL REFERENCES anvatrix.call_logs(id) ON DELETE CASCADE,
  author_user_id  UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  note_type       TEXT NOT NULL DEFAULT 'agent_note'
                  CHECK (note_type IN ('agent_note','manager_feedback')),
  body            TEXT NOT NULL CHECK (char_length(body) BETWEEN 1 AND 2000),
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- List a call's notes newest-first; also the count probe for the call list.
CREATE INDEX IF NOT EXISTS ix_call_notes_tenant_call
  ON anvatrix.call_notes (tenant_id, call_log_id, created_at DESC);

COMMIT;
