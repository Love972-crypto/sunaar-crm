-- ============================================================================
-- ONE-TIME CLEANUP — remove auto-created "call_log_unknown" leads
-- ============================================================================
-- Background: until the "calls are not leads" change, POST /v1/calls/sync auto-created
-- a customer (lifecycle_stage='lead', source='call_log_unknown') for every unknown
-- incoming/outgoing number. That behaviour is now removed. This script HARD-DELETES the
-- leads that were already auto-created, EXCEPT those created by two agents (Vipin &
-- Lovpreet), scoped to the tenant(s) you choose.
--
-- WHAT A HARD DELETE TAKES WITH IT (verified against the FK rules):
--   • call_logs.customer_id        → SET NULL   (calls are PRESERVED, just unlinked) ✅
--   • call_recordings.customer_id  → SET NULL   (recordings PRESERVED, unlinked)     ✅
--   • customer_sources             → CASCADE     (the 'call_log_unknown' rows go)
--   • tasks                        → CASCADE     (⚠ any task on these leads is deleted)
--   • wa_broadcast_recipients      → CASCADE     (broadcast recipient rows deleted)
--   • customer_communications      → no FK       (message rows dangle, harmless)
--   • customer_stage_transitions   → no FK       (history dangles, harmless)
--
-- HOW TO RUN (safe by default):
--   1) Edit the two "EDIT ME" blocks below (keep-agent emails + tenant scope).
--   2) Run the whole file once AS-IS. It ends with ROLLBACK, so NOTHING is changed —
--      you only see the dry-run counts + the per-agent breakdown + the keep-agent check.
--   3) Confirm: the "KEEP agents resolved" query lists BOTH Vipin & Lovpreet, and they
--      do NOT appear in the per-agent "to delete" breakdown.
--   4) When the numbers look right, change the final `ROLLBACK;` to `COMMIT;` and run
--      again to apply the delete for real.
--
--   psql "$DATABASE_URL" -f backend/db/cleanup-call-log-unknown-leads.sql
-- ============================================================================

BEGIN;

-- ── EDIT ME (1/2): agents whose auto-created leads must be KEPT ──────────────
-- Use the EXACT login emails as stored in anvatrix.users.email (case-insensitive).
CREATE TEMP TABLE _keep_agents (email text) ON COMMIT DROP;
INSERT INTO _keep_agents (email) VALUES
  ('CHANGE-ME-vipin@anvatrix.org'),
  ('CHANGE-ME-lovpreet@anvatrix.org');

-- ── EDIT ME (2/2): tenant scope ─────────────────────────────────────────────
-- Put ONE tenant id to clean only that workspace (recommended). Leave the table
-- EMPTY (delete/comment the VALUES row) to clean ALL tenants — dangerous on a
-- shared multi-tenant DB.
CREATE TEMP TABLE _scope_tenants (tenant_id uuid) ON COMMIT DROP;
INSERT INTO _scope_tenants (tenant_id) VALUES
  ('CHANGE-ME-TENANT-UUID'::uuid);
-- ── END EDIT ────────────────────────────────────────────────────────────────

-- The target set: every customer born from an auto-created 'call_log_unknown' lead,
-- minus the keep-agents, scoped to the chosen tenant(s). (recordCallLogSource only ever
-- wrote 'call_log_unknown' on a genuinely NEW row, so this source marker == auto-created.)
CREATE TEMP TABLE _targets ON COMMIT DROP AS
SELECT c.id, c.tenant_id, c.created_by
  FROM anvatrix.customers c
 WHERE c.deleted_at IS NULL
   AND EXISTS (
         SELECT 1 FROM anvatrix.customer_sources cs
          WHERE cs.tenant_id = c.tenant_id
            AND cs.customer_id = c.id
            AND cs.source = 'call_log_unknown')
   AND (
         NOT EXISTS (SELECT 1 FROM _scope_tenants)          -- empty scope ⇒ all tenants
         OR c.tenant_id IN (SELECT tenant_id FROM _scope_tenants))
   AND c.created_by NOT IN (
         SELECT u.id FROM anvatrix.users u
          JOIN _keep_agents k ON lower(u.email) = lower(k.email));

-- ── DRY-RUN REPORT (review these before committing) ──────────────────────────

-- Sanity: BOTH keep-agents must appear here. A missing row ⇒ wrong email above ⇒ STOP.
SELECT u.id, u.name, u.email
  FROM anvatrix.users u
  JOIN _keep_agents k ON lower(u.email) = lower(k.email);

-- Headline blast radius.
SELECT
  (SELECT count(*) FROM _targets)                                                   AS leads_to_delete,
  (SELECT count(*) FROM anvatrix.tasks       t WHERE t.customer_id IN (SELECT id FROM _targets)) AS tasks_cascade_deleted,
  (SELECT count(*) FROM anvatrix.call_logs   l WHERE l.customer_id IN (SELECT id FROM _targets)) AS calls_to_unlink_preserved,
  (SELECT count(*) FROM anvatrix.call_recordings r WHERE r.customer_id IN (SELECT id FROM _targets)) AS recordings_to_unlink_preserved;

-- Who created the leads that WILL be deleted (Vipin & Lovpreet must NOT be here).
SELECT u.name AS agent, u.email, count(*) AS leads
  FROM _targets t
  LEFT JOIN anvatrix.users u ON u.id = t.created_by
 GROUP BY u.name, u.email
 ORDER BY leads DESC;

-- ── THE DELETE ───────────────────────────────────────────────────────────────
-- FK rules above do the rest (calls/recordings unlink; sources/tasks/recipients cascade).
DELETE FROM anvatrix.customers c
 WHERE c.id IN (SELECT id FROM _targets);

-- ── APPLY OR ABORT ─────────────────────────────────────────────────────────--
-- Default is ROLLBACK so the first run is a no-op dry run. After reviewing the counts
-- above, change this to COMMIT; and re-run to apply.
ROLLBACK;
-- COMMIT;
