-- ============================================================================
-- Office-SIM-only call tracking — audit-mirror columns on `users`.
--
-- An agent picks ONE "office" SIM in-app; thereafter only that SIM's calls +
-- recordings sync to the CRM. The DEVICE-SIDE filter is AUTHORITATIVE — these
-- columns are a privacy-safe MIRROR for admin / audit / Sync-Health only:
--   • office_sim_label  — human display label, e.g. "Airtel · SIM 1 · ••3344".
--                         NEVER a raw hardware id (ICCID / IMSI / MSISDN) — privacy.
--   • office_sim_status — the agent's current office-SIM state for the admin view:
--                         selected_present / selected_absent / unset /
--                         no_permission / disabled.
--
-- There is deliberately NO per-SIM column on `call_logs`: personal-SIM calls are
-- dropped on the device and never reach the server, so the backend has nothing to
-- attribute. The filter lives on the device, not here.
--
-- ADDITIVE + idempotent (ADD COLUMN IF NOT EXISTS) → safe to re-run; existing
-- columns are a no-op. anvatrix.users is RLS-enabled but adding nullable columns
-- needs no rls.sql change → registered in migrate-all.js afterRls. OWNER-HAND:
--   cd backend && node db/run-sql.js migrate-office-sim.sql
-- ============================================================================
ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS office_sim_label  TEXT,
  ADD COLUMN IF NOT EXISTS office_sim_status TEXT;

-- Constrain office_sim_status to the known states (defence in depth — the API also
-- enforces this via a zod enum on PATCH /auth/me). Idempotent: only added if absent,
-- so re-running (or running after a prior column-only apply) is safe.
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM pg_constraint WHERE conname = 'users_office_sim_status_check'
  ) THEN
    ALTER TABLE anvatrix.users
      ADD CONSTRAINT users_office_sim_status_check
      CHECK (office_sim_status IN
        ('selected_present', 'selected_absent', 'unset', 'no_permission', 'disabled'));
  END IF;
END $$;
