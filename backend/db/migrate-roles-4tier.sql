-- ============================================================================
-- Roles cleanup → the FINAL four-role model (Vipin, 2026-07-02)
-- ============================================================================
-- The product has exactly FOUR roles: super_admin, admin, manager, user.
--   • 'branch_manager' is RENAMED to 'manager' (same semantics: the branch-scoped
--     manager tier — scope.js 'branch', approver tier, org-overview landing).
--   • The never-used reserved labels ('manager' in its OLD reserved meaning and
--     'team_leader') cease to exist — no row ever carried them in prod.
--
-- DEPLOY ORDER: ship the renamed code FIRST (it reads/writes 'manager', a label
-- this enum already contains), THEN run this file. It (1) moves existing rows,
-- (2) rebuilds the enum without the dead labels (Postgres cannot DROP an enum
-- value in place). Idempotent — safe to re-run; the DO block no-ops once the
-- enum is already the final 4-label set.
--
-- NOTE: active sessions minted before the code deploy carry role='branch_manager'
-- in the JWT; their role gates 403 until the next token refresh/login re-signs
-- from the users row. Managers may need one re-login after this lands.

BEGIN;

-- 1) Move existing rows onto the surviving label ('manager' already exists in the enum).
UPDATE anvatrix.users
   SET role = 'manager'
 WHERE role::text IN ('branch_manager', 'team_leader');

-- 2) Rebuild the enum WITHOUT the dead labels.
DO $$
BEGIN
  IF EXISTS (
    SELECT 1
      FROM pg_enum e
      JOIN pg_type t ON t.oid = e.enumtypid
     WHERE t.typname = 'user_role'
       AND t.typnamespace = 'anvatrix'::regnamespace
       AND e.enumlabel IN ('branch_manager', 'team_leader')
  ) THEN
    ALTER TABLE anvatrix.users ALTER COLUMN role DROP DEFAULT;
    ALTER TABLE anvatrix.users ALTER COLUMN role TYPE text USING role::text;
    DROP TYPE anvatrix.user_role;
    CREATE TYPE anvatrix.user_role AS ENUM ('super_admin', 'admin', 'manager', 'user');
    ALTER TABLE anvatrix.users
      ALTER COLUMN role TYPE anvatrix.user_role USING role::anvatrix.user_role,
      ALTER COLUMN role SET DEFAULT 'user';
  END IF;
END $$;

COMMIT;
