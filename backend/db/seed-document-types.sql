-- ============================================================================
-- HRMS Phase 1 / Day 1 — back-fill the §5.6 document-type catalog for EXISTING tenants.
-- ============================================================================
-- Owner-hand, idempotent. RUN ORDER IS LOAD-BEARING:
--     1) node db/run-sql.js migrate-employee-documents.sql  (creates document_types)
--     2) node db/run-sql.js seed-document-types.sql         (this file — back-fills it)
--     3) npm run migrate:rls
-- New tenants get the same catalog at signup via services/documentTypeDefaults.js
-- (seedDocumentTypes, called from provisionTenant.js). This file covers tenants that
-- already existed before the migration. The 18 rows below MUST match
-- DEFAULT_DOCUMENT_TYPES (documentTypeDefaults.js) byte-for-byte — same single source.
--
-- Idempotent two ways: the per-row `NOT EXISTS (tenant_id, name)` guard skips any type a
-- tenant already has, and UNIQUE(tenant_id, name) is the backstop. Running twice inserts
-- 0 duplicates. Only non-deleted tenants are seeded (tenants.deleted_at IS NULL).
-- ============================================================================

INSERT INTO anvatrix.document_types
  (tenant_id, category, name, is_mandatory, conditional_rule, sort_order)
SELECT t.id, v.category, v.name, v.is_mandatory, v.conditional_rule, v.sort_order
FROM anvatrix.tenants t
CROSS JOIN (VALUES
  -- Identity / KYC
  ('Identity/KYC',  'Aadhaar Card',                                      TRUE,  NULL,             10),
  ('Identity/KYC',  'PAN Card',                                          TRUE,  NULL,             20),
  ('Identity/KYC',  'Passport-size Photo',                               TRUE,  NULL,             30),
  ('Identity/KYC',  'Address proof (Voter ID / DL)',                     FALSE, NULL,             40),
  ('Identity/KYC',  'Passport',                                          FALSE, NULL,             50),
  -- Employment
  ('Employment',    'Offer Letter',                                      TRUE,  NULL,             60),
  ('Employment',    'Appointment / Joining Letter',                      TRUE,  NULL,             70),
  ('Employment',    'Signed Contract / NDA',                             TRUE,  NULL,             80),
  ('Employment',    'Previous Relieving Letter',                         FALSE, 'experienced',    90),
  ('Employment',    'Experience Letter',                                 FALSE, 'experienced',    100),
  -- Education
  ('Education',     'Highest qualification certificate / marksheets',    TRUE,  NULL,             110),
  -- Bank
  ('Bank',          'Cancelled cheque / passbook',                       TRUE,  NULL,             120),
  -- Statutory / Tax
  ('Statutory/Tax', 'UAN / PF form',                                     FALSE, 'pf_applicable',  130),
  ('Statutory/Tax', 'Form-16 (previous employer)',                       FALSE, 'mid_year_joiner', 140),
  ('Statutory/Tax', 'Investment proofs (TDS)',                           FALSE, NULL,             150),
  -- Other
  ('Other',         'Resume',                                            FALSE, NULL,             160),
  ('Other',         'Police verification',                               FALSE, NULL,             170),
  ('Other',         'Medical certificate',                               FALSE, NULL,             180)
) AS v(category, name, is_mandatory, conditional_rule, sort_order)
WHERE t.deleted_at IS NULL
  AND NOT EXISTS (
    SELECT 1 FROM anvatrix.document_types dt
    WHERE dt.tenant_id = t.id AND dt.name = v.name
  );
