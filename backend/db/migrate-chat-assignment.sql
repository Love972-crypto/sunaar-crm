-- ============================================================================
-- Chat assignment (23-Aug-2026, owner: "jo CRM h unko social media tab dikhe jab unko assign ho…
-- jisko chat assign wo bas usko hi dikhe, and all nhi").
--
-- Until now a social thread was visible to anyone whose scope allowed the LINKED CUSTOMER, and any
-- thread without a customer was visible to the whole workspace. A conversation now has an owner of
-- its own: assigned → only that person (and admins) see it; unassigned → it stays in the shared
-- pool so somebody can pick it up.
--
-- Additive columns on an already-RLS table → runs AFTER rls.sql; no policy change is needed because
-- the existing per-tenant policy still covers every row.
-- ============================================================================

ALTER TABLE anvatrix.social_threads
  ADD COLUMN IF NOT EXISTS assigned_user_id UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL,
  ADD COLUMN IF NOT EXISTS assigned_at      TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS assigned_by      UUID REFERENCES anvatrix.users(id) ON DELETE SET NULL;

-- "My chats" is the hot query on this table, so index the owner alongside the tenant.
CREATE INDEX IF NOT EXISTS ix_social_threads_assignee
  ON anvatrix.social_threads (tenant_id, assigned_user_id, last_message_at DESC);

-- The unassigned pool — what every CRM user sees and can claim.
CREATE INDEX IF NOT EXISTS ix_social_threads_unassigned
  ON anvatrix.social_threads (tenant_id, last_message_at DESC)
  WHERE assigned_user_id IS NULL;
