// Default employee-document types seeded into every new tenant (HRMS Phase 1, Day 1).
//
// This is the SINGLE SOURCE OF TRUTH for the §5.6 KYC/document catalog. The backfill for
// existing tenants (backend/db/seed-document-types.sql) must match these rows byte-for-byte.
//
// Each row is the onboarding checklist for a new joiner. `is_mandatory` rows are always required;
// `conditional_rule` rows are required only when the matching condition holds:
//   • experienced       → only for lateral hires with prior employment (relieving / experience letter)
//   • pf_applicable     → only when the employee is enrolled in EPF (UAN / PF declaration)
//   • mid_year_joiner   → only when joining part-way through a financial year (prev-employer Form-16)
// Everything else is optional supporting documentation. `sort_order` groups the catalog by category
// in the employee-document UI; the CHECK on conditional_rule lives in migrate-employee-documents.sql.
const DEFAULT_DOCUMENT_TYPES = [
  // Identity / KYC
  { category: 'Identity/KYC',  name: 'Aadhaar Card',                                is_mandatory: true,  conditional_rule: null,             sort_order: 10 },
  { category: 'Identity/KYC',  name: 'PAN Card',                                    is_mandatory: true,  conditional_rule: null,             sort_order: 20 },
  { category: 'Identity/KYC',  name: 'Passport-size Photo',                         is_mandatory: true,  conditional_rule: null,             sort_order: 30 },
  { category: 'Identity/KYC',  name: 'Address proof (Voter ID / DL)',               is_mandatory: false, conditional_rule: null,             sort_order: 40 },
  { category: 'Identity/KYC',  name: 'Passport',                                    is_mandatory: false, conditional_rule: null,             sort_order: 50 },
  // Employment
  { category: 'Employment',    name: 'Offer Letter',                                is_mandatory: true,  conditional_rule: null,             sort_order: 60 },
  { category: 'Employment',    name: 'Appointment / Joining Letter',                is_mandatory: true,  conditional_rule: null,             sort_order: 70 },
  { category: 'Employment',    name: 'Signed Contract / NDA',                       is_mandatory: true,  conditional_rule: null,             sort_order: 80 },
  { category: 'Employment',    name: 'Previous Relieving Letter',                   is_mandatory: false, conditional_rule: 'experienced',    sort_order: 90 },
  { category: 'Employment',    name: 'Experience Letter',                           is_mandatory: false, conditional_rule: 'experienced',    sort_order: 100 },
  // Education
  { category: 'Education',     name: 'Highest qualification certificate / marksheets', is_mandatory: true, conditional_rule: null,          sort_order: 110 },
  // Bank
  { category: 'Bank',          name: 'Cancelled cheque / passbook',                 is_mandatory: true,  conditional_rule: null,             sort_order: 120 },
  // Statutory / Tax
  { category: 'Statutory/Tax', name: 'UAN / PF form',                               is_mandatory: false, conditional_rule: 'pf_applicable',  sort_order: 130 },
  { category: 'Statutory/Tax', name: 'Form-16 (previous employer)',                 is_mandatory: false, conditional_rule: 'mid_year_joiner', sort_order: 140 },
  { category: 'Statutory/Tax', name: 'Investment proofs (TDS)',                     is_mandatory: false, conditional_rule: null,             sort_order: 150 },
  // Other
  { category: 'Other',         name: 'Resume',                                      is_mandatory: false, conditional_rule: null,             sort_order: 160 },
  { category: 'Other',         name: 'Police verification',                         is_mandatory: false, conditional_rule: null,             sort_order: 170 },
  { category: 'Other',         name: 'Medical certificate',                         is_mandatory: false, conditional_rule: null,             sort_order: 180 },
];

// Seed the default document types for a tenant on the given client (inside the caller's txn).
// Idempotent via WHERE NOT EXISTS (tenant_id, name) — matches the UNIQUE (tenant_id, name)
// constraint. A `to_regclass` guard makes this a safe no-op until migrate-employee-documents.sql
// has run, so provisioning never breaks pre-migration (mirrors wageComponentDefaults.seedWageComponents).
async function seedDocumentTypes(client, tenantId) {
  const exists = (await client.query("SELECT to_regclass('anvatrix.document_types') AS t")).rows[0].t != null;
  if (!exists) return 0; // table not migrated yet — types seed once the migration runs
  let n = 0;
  for (const d of DEFAULT_DOCUMENT_TYPES) {
    // eslint-disable-next-line no-await-in-loop
    const r = await client.query(
      `INSERT INTO anvatrix.document_types
         (tenant_id, category, name, is_mandatory, conditional_rule, sort_order)
       SELECT $1, $2, $3, $4, $5, $6
       WHERE NOT EXISTS (
         SELECT 1 FROM anvatrix.document_types
          WHERE tenant_id = $1 AND name = $3
       )`,
      [tenantId, d.category, d.name, d.is_mandatory, d.conditional_rule, d.sort_order]
    );
    n += r.rowCount;
  }
  return n;
}

module.exports = { DEFAULT_DOCUMENT_TYPES, seedDocumentTypes };
