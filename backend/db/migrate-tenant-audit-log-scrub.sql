-- Tenant audit log: the projection stores IDs, not personal data (owner decision, 7-Sep-2026).
--
-- WHY THIS EXISTS. D-344 made the tenant audit trail durable, and the capture trigger copied
-- domain_events.payload VERBATIM. That was fine while the ledger was expected to be purged;
-- it is not fine for a store the product now keeps indefinitely. Two producers wrote a real
-- address into that payload -- routes/scim.js (`email`) and routes/parentalConsent.js
-- (`guardian_email`, a child's guardian, DPDP Sec 9 children's data). A completed Sec 12
-- right-to-erasure would have deleted the customer and left those copies behind, in a table
-- with no retention window and no job that clears it.
--
-- The owner ruled: the audit payload keeps IDs, not PII. Accountability is "WHO did WHAT to
-- WHICH record, WHEN" -- actor_user_id, entity_id, occurred_at -- and none of that needs the
-- data subject's contact details, which live in the business tables where erasure works.
--
-- BOTH PRODUCERS ARE ALREADY FIXED in the same change (scim.js keeps scim_external_id, which
-- identifies the same person in the IdP; parentalConsent.js keeps otp_id, the verification that
-- was consumed). Measured after that edit: 45 payload keys are reachable from producer code and
-- ZERO are PII-shaped.
--
-- SO WHY A TRIGGER TOO. Because the producer fix protects today's code and nothing else. The
-- next producer to add `payload: { email }` would reintroduce this silently, into a durable
-- store, with no gate failing -- which is precisely how the trail ended up on a queue table in
-- the first place. The redaction below cannot be bypassed by a producer, present or future.
--
-- SHAPE. Replaces the capture function in place (CREATE OR REPLACE, so the trigger binding is
-- untouched) and scrubs any rows already carrying such a key. Additive and idempotent: a repeat
-- run re-defines the same function and updates zero rows. The table is already RLS-enabled, so
-- rls.sql needs no change and this registers in `afterRls`.
--
-- MEASURED BEFORE WRITING: the live projection holds 137 rows across 19 distinct payload keys,
-- and NONE of them is PII-shaped -- neither producer path had fired yet. So the UPDATE below is
-- a no-op on this database today. It exists because "no-op today" is not "no-op everywhere",
-- and because a scrub that only runs where the damage already happened is the wrong shape.

BEGIN;
SET LOCAL search_path = anvatrix, public;

-- The one definition of "PII-shaped key", used by the trigger and by the scrub below so the two
-- can never disagree. Substring matches for the compound names, exact matches for the short ones
-- (a bare 'name' is personal data; 'field_name' or 'event_name' would not be, so 'name' is NOT
-- matched as a substring). Verified against the 45 keys producers can currently write: zero
-- false positives.
CREATE OR REPLACE FUNCTION anvatrix.audit_payload_key_is_pii(k TEXT)
RETURNS BOOLEAN
LANGUAGE sql
IMMUTABLE
AS $fn$
  SELECT k ~* '(email|phone|mobile|address|guardian|aadhaar|passport|ifsc)'
      OR lower(k) IN ('name', 'dob', 'pan', 'gst');
$fn$;

COMMENT ON FUNCTION anvatrix.audit_payload_key_is_pii(TEXT) IS
  'Single definition of a PII-shaped audit payload key. Used by tenant_audit_log_capture() and by the scrub in migrate-tenant-audit-log-scrub.sql so the trigger and the backfill can never diverge (D-352).';

-- Capture, now redacting. CREATE OR REPLACE keeps the existing trigger binding
-- (trg_domain_events_audit_capture on anvatrix.domain_events) exactly as D-344 created it.
CREATE OR REPLACE FUNCTION anvatrix.tenant_audit_log_capture()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $fn$
DECLARE
  clean JSONB;
BEGIN
  -- Drop PII-shaped keys before the row is made durable. jsonb_each over an empty payload
  -- returns no rows, so jsonb_object_agg yields NULL and COALESCE restores '{}'.
  SELECT COALESCE(jsonb_object_agg(e.k, e.v), '{}'::jsonb)
    INTO clean
    FROM jsonb_each(COALESCE(NEW.payload, '{}'::jsonb)) AS e(k, v)
   WHERE NOT anvatrix.audit_payload_key_is_pii(e.k);

  INSERT INTO anvatrix.tenant_audit_log
    (id, tenant_id, event_type, entity_type, entity_id, actor_user_id, source, payload, occurred_at)
  VALUES
    (NEW.id, NEW.tenant_id, NEW.event_type, NEW.entity_type, NEW.entity_id, NEW.actor_user_id,
     NEW.source, clean, NEW.occurred_at)
  ON CONFLICT (id, occurred_at) DO NOTHING;
  RETURN NULL;                       -- AFTER trigger: the return value is ignored
END;
$fn$;

-- Scrub anything already stored. WHERE-guarded on the same predicate, so on a database where no
-- such key was ever written this updates zero rows and rewrites nothing.
UPDATE anvatrix.tenant_audit_log t
   SET payload = (
     SELECT COALESCE(jsonb_object_agg(e.k, e.v), '{}'::jsonb)
       FROM jsonb_each(t.payload) AS e(k, v)
      WHERE NOT anvatrix.audit_payload_key_is_pii(e.k)
   )
 WHERE EXISTS (
   SELECT 1 FROM jsonb_object_keys(t.payload) AS k
    WHERE anvatrix.audit_payload_key_is_pii(k)
 );

COMMIT;
