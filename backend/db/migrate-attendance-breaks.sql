-- ============================================================================
-- HRMS — Break tracking + accidental-punch-out recovery (punch in/out spine).
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-attendance-breaks.sql   (this file — creates attendance_breaks
--                                                             + adds the break columns on attendance_records)
--     2) npm run migrate:rls                                 (db/rls.sql FOREACH must already list
--                                                             'attendance_breaks')
-- If migrate:rls runs FIRST it would ALTER … ENABLE RLS on a table that does not exist yet → abort,
-- and until both run the new table has NO RLS policy = a SILENT cross-tenant leak window. Registered
-- in migrate-all.js `beforeRls` (after migrate-fnf-settlements.sql).
--
-- MODEL — the day stays ONE attendance_records row. The UNIQUE(tenant_id,user_id,attendance_date)
-- header is LOAD-BEARING across payroll (OT re-derivation + SUM), the muster matrix, and the
-- dashboard — multiple rows per day would double-count everywhere. So breaks are CHILD rows of that
-- single header, and the header carries the denormalized live state so the hot read paths
-- (/today, /branch-today, the live punch-screen timer) never have to join the child table:
--   • attendance_records.break_minutes_actual    — SUM of COMPLETED break durations. AUTHORITATIVE:
--       worked_minutes = (punch_out − punch_in) − break_minutes_actual (Vipin: actual break only —
--       no break taken ⇒ full credit; this REPLACES the old flat shift.break_minutes deduction).
--       Money is unaffected (payroll is DAY-based); this only sharpens the worked/OT reports.
--   • attendance_records.current_break_started_at — NOT NULL ⟺ the employee is on a break RIGHT NOW
--       (drives the 'on_break' state + the live break timer without a join).
--
-- INVARIANT (held by the per-(tenant,user) advisory lock already taken in the punch flow, and by the
-- partial UNIQUE index below as belt-and-suspenders):
--   current_break_started_at IS NOT NULL  ⟺  exactly ONE attendance_breaks row with ended_at IS NULL.
-- The HEADER is the single source of truth for STATE; attendance_breaks is the append-only AUDIT log
-- (each break's start/end window, GPS, and whether it was an explicit Break tap or a punch-OUT during
-- the shift that we reinterpreted as a break — the accidental-punch-out recovery).
-- ============================================================================

-- 1) Break columns on the day header. Additive + defaulted so EXISTING rows / a tenant that never
--    uses breaks behave exactly as today (break_minutes_actual = 0, never on a break).
ALTER TABLE anvatrix.attendance_records
  ADD COLUMN IF NOT EXISTS break_minutes_actual     INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS current_break_started_at TIMESTAMPTZ;

-- 2) The per-break audit child table.
CREATE TABLE IF NOT EXISTS anvatrix.attendance_breaks (
  id                   BIGSERIAL PRIMARY KEY,
  tenant_id            UUID   NOT NULL REFERENCES anvatrix.tenants(id),
  attendance_record_id BIGINT NOT NULL REFERENCES anvatrix.attendance_records(id) ON DELETE CASCADE,
  user_id              UUID   NOT NULL REFERENCES anvatrix.users(id),
  -- The break window. ended_at NULL = currently on THIS break (the one open row per the invariant).
  started_at           TIMESTAMPTZ NOT NULL,
  ended_at             TIMESTAMPTZ,
  duration_minutes     INTEGER,   -- floor((ended_at − started_at)/60), stamped on close; NULL while open
  -- 'explicit'       = the employee tapped the Break button.
  -- 'auto_punch_out' = a punch-OUT BEFORE shift-end, reinterpreted as a break (accidental-punch-out
  --                    recovery: the day is NOT ended; re-punch-in resumes work + folds this gap into break).
  source               TEXT NOT NULL DEFAULT 'explicit'
                         CHECK (source IN ('explicit','auto_punch_out')),
  -- GPS audit of the break boundaries (parity with the punch coords; informational, never gates a punch).
  start_lat            NUMERIC(10,7),
  start_lng            NUMERIC(10,7),
  end_lat              NUMERIC(10,7),
  end_lng              NUMERIC(10,7),
  created_at           TIMESTAMPTZ NOT NULL DEFAULT now(),
  updated_at           TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- All breaks for a day (audit / history), tenant-pinned for the RLS-filtered point read.
CREATE INDEX IF NOT EXISTS ix_att_breaks_record
  ON anvatrix.attendance_breaks (tenant_id, attendance_record_id);
-- DB-level guarantee of the invariant: at most ONE open (un-ended) break per attendance day, so a
-- double-tap / race can never leave two breaks open even if the advisory lock were ever bypassed.
CREATE UNIQUE INDEX IF NOT EXISTS ux_att_breaks_one_open
  ON anvatrix.attendance_breaks (attendance_record_id) WHERE ended_at IS NULL;
