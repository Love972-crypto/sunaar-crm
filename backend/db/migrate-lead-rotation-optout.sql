-- ============================================================================
-- "Some CRM users should never be given leads" (23-Aug-2026, client request via the owner).
--
-- A CRM login is not the same thing as a calling seat: a manager, an accountant or a viewer needs
-- the CRM but must never be handed a lead. Until now the only way to keep someone out of the
-- rotation was to take their CRM access away entirely.
--
-- Default TRUE keeps every existing tele-caller exactly where they are. The workspace OWNER is
-- switched off, because they bought the CRM — they do not work the floor (this replaces the
-- hardcoded role check in leadRouter, so an owner who DOES want leads can simply turn it back on).
-- Additive column on an already-RLS table → afterRls.
-- ============================================================================

ALTER TABLE anvatrix.users
  ADD COLUMN IF NOT EXISTS receives_leads BOOLEAN NOT NULL DEFAULT TRUE;

UPDATE anvatrix.users
   SET receives_leads = FALSE
 WHERE role = 'super_admin' AND receives_leads IS TRUE;

-- The rotation reads this on every new lead; keep the lookup cheap.
CREATE INDEX IF NOT EXISTS ix_users_lead_rotation
  ON anvatrix.users (tenant_id, branch_id)
  WHERE is_active AND is_crm_user AND receives_leads;
