-- ============================================================================
-- §7.6 Day 74 — add 'blocked' to the comm_status enum so a pre-send-gate rejection is an
-- auditable customer_communications row (direction='outbound', status='blocked', metadata.reason).
-- Owner-run:  node db/run-sql.js migrate-comms-blocked-status.sql   (NO migrate:rls — no new table)
-- Idempotent (ADD VALUE IF NOT EXISTS). ADD VALUE only ADDS the label (it is never USED in this
-- same statement), so it is safe even if run-sql wraps it in a transaction on PG 15.
-- ============================================================================
ALTER TYPE anvatrix.comm_status ADD VALUE IF NOT EXISTS 'blocked';
