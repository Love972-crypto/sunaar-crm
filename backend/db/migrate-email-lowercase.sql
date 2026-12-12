-- Email addresses are stored lowercase everywhere (owner order 22-Aug-2026).
-- Idempotent + additive. Two parts:
--   1. One-time normalisation: every existing email-bearing column is lowercased (and trimmed).
--      Rows whose lowercase value would collide with an existing row under a UNIQUE constraint
--      (users per tenant, platform_users) are left untouched and reported in a NOTICE so nothing
--      silently breaks — resolve those by hand.
--   2. BEFORE INSERT OR UPDATE triggers on each column so any future write — API, import, sheet
--      sync, webhook, SCIM, SQL — lands lowercase regardless of how the caller typed it.
-- Login and every lookup stay case-insensitive: users/tenants/platform_users/customers use CITEXT
-- already, and the API lowercases credentials before comparing.
DO $$
DECLARE
  target RECORD;
  fn TEXT;
  trg TEXT;
  collisions BIGINT;
BEGIN
  FOR target IN
    SELECT * FROM (VALUES
      ('users',                 'email',           'tenant_id'),
      ('platform_users',        'email',           NULL),
      ('tenants',               'billing_email',   NULL),
      ('customers',             'email',           NULL),
      ('customers',             'guardian_email',  NULL),
      ('otp_verifications',     'email',           NULL),
      ('email_suppression',     'email',           NULL),
      ('gst_settings',          'email',           NULL),
      ('dpdp_requests',         'subject_email',   NULL),
      ('channel_connections',   'account_email',   NULL),
      ('google_oauth_sessions', 'account_email',   NULL)
    ) AS t(tbl, col, unique_scope)
  LOOP
    CONTINUE WHEN NOT EXISTS (
      SELECT 1 FROM information_schema.columns
       WHERE table_schema = 'anvatrix' AND table_name = target.tbl AND column_name = target.col
    );

    -- 1. Normalise existing rows (skipping would-be duplicates under a unique scope).
    IF target.tbl = 'users' THEN
      EXECUTE format(
        'SELECT COUNT(*) FROM anvatrix.users u
          WHERE u.email IS NOT NULL AND u.email::text <> lower(btrim(u.email::text))
            AND EXISTS (SELECT 1 FROM anvatrix.users o
                         WHERE o.tenant_id = u.tenant_id AND o.id <> u.id
                           AND lower(btrim(o.email::text)) = lower(btrim(u.email::text)))'
      ) INTO collisions;
      IF collisions > 0 THEN
        RAISE NOTICE '[email-lowercase] users: % row(s) skipped — lowercase duplicate within the tenant', collisions;
      END IF;
      UPDATE anvatrix.users u
         SET email = lower(btrim(u.email::text))
       WHERE u.email IS NOT NULL AND u.email::text <> lower(btrim(u.email::text))
         AND NOT EXISTS (SELECT 1 FROM anvatrix.users o
                          WHERE o.tenant_id = u.tenant_id AND o.id <> u.id
                            AND lower(btrim(o.email::text)) = lower(btrim(u.email::text)));
    ELSIF target.tbl = 'platform_users' THEN
      EXECUTE format(
        'SELECT COUNT(*) FROM anvatrix.platform_users u
          WHERE u.email IS NOT NULL AND u.email::text <> lower(btrim(u.email::text))
            AND EXISTS (SELECT 1 FROM anvatrix.platform_users o
                         WHERE o.id <> u.id AND lower(btrim(o.email::text)) = lower(btrim(u.email::text)))'
      ) INTO collisions;
      IF collisions > 0 THEN
        RAISE NOTICE '[email-lowercase] platform_users: % row(s) skipped — lowercase duplicate', collisions;
      END IF;
      UPDATE anvatrix.platform_users u
         SET email = lower(btrim(u.email::text))
       WHERE u.email IS NOT NULL AND u.email::text <> lower(btrim(u.email::text))
         AND NOT EXISTS (SELECT 1 FROM anvatrix.platform_users o
                          WHERE o.id <> u.id AND lower(btrim(o.email::text)) = lower(btrim(u.email::text)));
    ELSE
      EXECUTE format(
        'UPDATE anvatrix.%I SET %I = lower(btrim(%I::text)) WHERE %I IS NOT NULL AND %I::text <> lower(btrim(%I::text))',
        target.tbl, target.col, target.col, target.col, target.col, target.col
      );
    END IF;

    -- 2. Keep it that way: one tiny trigger per column.
    fn := format('lc_%s_%s', target.tbl, target.col);
    trg := format('trg_lc_%s_%s', target.tbl, target.col);
    EXECUTE format(
      'CREATE OR REPLACE FUNCTION anvatrix.%I() RETURNS trigger LANGUAGE plpgsql AS $fn$
         BEGIN
           IF NEW.%I IS NOT NULL THEN NEW.%I := lower(btrim(NEW.%I::text)); END IF;
           RETURN NEW;
         END $fn$',
      fn, target.col, target.col, target.col
    );
    EXECUTE format('DROP TRIGGER IF EXISTS %I ON anvatrix.%I', trg, target.tbl);
    EXECUTE format(
      'CREATE TRIGGER %I BEFORE INSERT OR UPDATE OF %I ON anvatrix.%I FOR EACH ROW EXECUTE FUNCTION anvatrix.%I()',
      trg, target.col, target.tbl, fn
    );
  END LOOP;
END $$;
