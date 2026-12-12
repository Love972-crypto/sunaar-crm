-- ============================================================================
-- Jewellery preset trim (owner decision 22-Jul-2026).
--
-- The jewellery industry template shipped 8 preset custom fields; the owner cut
-- five: anniversary (duplicate of the main customer form's own field),
-- spouse_birthday + ring_size (unused clutter — a jeweller who wants them adds
-- them back as admin custom fields), lifetime_value (must be COMPUTED from real
-- purchases, never hand-typed), family_member/"Buying For" (Occasion already
-- answers it). Kept: occasion, gold_preference, scheme_member.
--
-- Two data surfaces (the in-code preset list in services/templates.js is the
-- third, changed in the same batch):
--   1) Per-tenant custom_field_definitions rows already SEEDED into existing
--      jewellery tenants → DEACTIVATED (is_active = FALSE), never deleted:
--      reversible from the admin custom-fields UI, and customer VALUES in
--      customers.custom_fields JSONB are untouched (hidden, not destroyed).
--      Only untouched presets are targeted (is_preset = TRUE) — an admin-created
--      field that happens to reuse one of these keys is left alone.
--   2) The RLS-free anvatrix.industry_templates catalog row ('jewellery') that
--      applyTemplate() reads at signup → its config.custom_fields JSONB is
--      filtered so NEW tenants never receive the five fields (no owner seed
--      re-run needed).
--
-- Idempotent: the UPDATEs match nothing on a second run. Non-destructive.
-- ============================================================================
SET search_path = anvatrix, public;

DO $$
BEGIN
  IF to_regclass('anvatrix.custom_field_definitions') IS NOT NULL THEN
    UPDATE anvatrix.custom_field_definitions d
       SET is_active = FALSE,
           updated_at = now()
     WHERE d.is_preset = TRUE
       AND d.is_active = TRUE
       AND d.key IN ('anniversary', 'spouse_birthday', 'lifetime_value', 'ring_size', 'family_member')
       AND EXISTS (
             SELECT 1 FROM anvatrix.tenants t
              WHERE t.id = d.tenant_id
                AND t.industry = 'jewellery'
           );
  END IF;

  IF to_regclass('anvatrix.industry_templates') IS NOT NULL THEN
    UPDATE anvatrix.industry_templates it
       SET config = jsonb_set(
             it.config,
             '{custom_fields}',
             COALESCE(
               (SELECT jsonb_agg(f ORDER BY ord)
                  FROM jsonb_array_elements(it.config -> 'custom_fields')
                       WITH ORDINALITY AS e(f, ord)
                 WHERE f ->> 'key' NOT IN
                       ('anniversary', 'spouse_birthday', 'lifetime_value', 'ring_size', 'family_member')),
               '[]'::jsonb
             )
           )
     WHERE it.key = 'jewellery'
       AND jsonb_typeof(it.config -> 'custom_fields') = 'array'
       AND EXISTS (
             SELECT 1 FROM jsonb_array_elements(it.config -> 'custom_fields') f
              WHERE f ->> 'key' IN
                    ('anniversary', 'spouse_birthday', 'lifetime_value', 'ring_size', 'family_member')
           );
  END IF;
END $$;
