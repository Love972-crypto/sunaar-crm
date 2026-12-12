/// In-memory state for the 5-step self-serve signup wizard (Day 36). A plain mutable
/// object held in `SignupWizardPage`'s State — each step reads/writes its fields, so
/// going Back/Forward preserves everything. No JSON serialization yet (tenant
/// provisioning is Day 39); this only carries the form across steps.
class SignupWizardData {
  // Step 1 — Company
  String companyName = '';
  String gstin = '';
  String? stateCode; // 2-digit GST state code (from india_states.dart)
  String city = '';
  String? employeeBand; // one of kEmployeeBands
  // Day 142 (DPDP §13.3) — the Grievance Officer the tenant publishes in its privacy policy.
  // Mandatory at signup (server rejects provision without both).
  String grievanceOfficerName = '';
  String grievanceOfficerEmail = '';

  // Step 2 — Contact / super-admin
  String adminName = '';
  String adminMobile = '';
  String adminEmail = '';
  String password = '';

  // Step 3 — Industry
  String? industryKey; // 'real_estate' | 'loan_dsa' (edutech + jewellery seeded-only "Coming soon")

  // Step 4 — Plan (Free default; Starter wires to Razorpay on Day 39)
  String planKey = 'free';
}

/// Company-size bands for the Step-1 picker (a band avoids a free-number validator).
const List<String> kEmployeeBands = ['1-5', '6-15', '16-50', '51-200', '201+'];
