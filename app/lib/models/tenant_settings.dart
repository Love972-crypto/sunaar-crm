/// Workspace (tenant) settings as returned by `GET /v1/settings`
/// (src/routes/settings.js). `name` is editable by admins; `industry`/`plan` are
/// read-only (set at signup / billing). `workingDays` uses 0=Sunday … 6=Saturday.
class TenantSettings {
  const TenantSettings({
    required this.name,
    this.industry,
    this.plan,
    this.logoUrl,
    this.timezone = 'Asia/Kolkata',
    this.workingDays = const [1, 2, 3, 4, 5, 6],
    this.recordingDisclosureRequired = false,
    this.recordingDisclosureConfigured = false,
    this.recordingDisclosureAutoAttest = false,
    this.recordingDisclosurePreamble,
    this.recordingDisclosureDefaultText,
    this.officeSimFilteringEnabled = true,
    this.officeSimRegulated = false,
    this.hrHiddenForOwner = false,
    this.grievanceOfficerName,
    this.grievanceOfficerEmail,
    this.dpaCurrentVersion,
    this.dpaSignedVersion,
    this.dpaNeedsResign = false,
  });

  final String name;
  final String? industry;
  final String? plan;
  final String? logoUrl; // brand logo (R2 public URL) or null
  final String timezone;
  final List<int> workingDays;
  final bool recordingDisclosureRequired;
  final bool recordingDisclosureConfigured;
  // Day 101 — admin's one-time switch: when true, every agent's app auto-stamps the standing
  // disclosure proof on every recording (no per-call attestation). Default OFF (explicit opt-in).
  final bool recordingDisclosureAutoAttest;
  final String? recordingDisclosurePreamble;
  final String? recordingDisclosureDefaultText;
  // Office-SIM-only call tracking. `officeSimFilteringEnabled` is the TENANT master
  // switch — the app applies the device-side SIM filter only when true (else syncs
  // every SIM, today's behaviour). `officeSimRegulated` means a regulated industry,
  // so the picker warns that non-office-SIM business calls won't be captured.
  // Defaults: ON / not-regulated (a normal tenant; also safe vs an old backend).
  final bool officeSimFilteringEnabled;
  final bool officeSimRegulated;
  // Owner menu preference: when true the super_admin's navigation hides the HR module
  // (attendance / leave / payroll / HR config / HR reports). Presentation-only; every
  // other role and every HR API is unaffected. Default OFF (also safe vs an old backend).
  final bool hrHiddenForOwner;
  // Day 142 (DPDP §13.3) — the tenant's published Grievance Officer (mandatory at signup,
  // editable in Settings). null for tenants provisioned before Day 142 until an admin fills it.
  final String? grievanceOfficerName;
  final String? grievanceOfficerEmail;
  // Day 149 — DPA signing status (from /v1/settings). `dpaNeedsResign` is true when the tenant's
  // signed version != the current published version, so the app can prompt a re-sign.
  final String? dpaCurrentVersion;
  final String? dpaSignedVersion;
  final bool dpaNeedsResign;

  factory TenantSettings.fromJson(Map<String, dynamic> j) {
    final wd = (j['working_days'] as List?)
        ?.map((e) => (e as num).toInt())
        .where((d) => d >= 0 && d <= 6)
        .toList();
    final logo = (j['logo_url'] as String?)?.trim();
    final disclosure = j['recording_disclosure'];
    final disclosureMap = disclosure is Map ? disclosure : const {};
    return TenantSettings(
      name: (j['name'] ?? '').toString(),
      industry: j['industry'] as String?,
      plan: j['plan'] as String?,
      logoUrl: (logo == null || logo.isEmpty) ? null : logo,
      timezone: (j['timezone'] ?? 'Asia/Kolkata').toString(),
      workingDays: wd ?? const [1, 2, 3, 4, 5, 6],
      recordingDisclosureRequired:
          disclosureMap['required'] == true ||
          j['recording_disclosure_required'] == true,
      recordingDisclosureConfigured:
          disclosureMap['preamble_configured'] == true ||
          j['recording_disclosure_configured'] == true,
      recordingDisclosureAutoAttest:
          disclosureMap['auto_attest'] == true ||
          j['recording_disclosure_auto_attest'] == true,
      recordingDisclosurePreamble: _clean(
        disclosureMap['preamble'] ?? j['recording_disclosure_preamble'],
      ),
      recordingDisclosureDefaultText: _clean(
        disclosureMap['default_text'] ?? j['recording_disclosure_default_text'],
      ),
      // Absent (old backend) → default ON; only an explicit `false` disables it.
      officeSimFilteringEnabled: j['office_sim_filtering_enabled'] != false,
      officeSimRegulated: j['office_sim_regulated'] == true,
      hrHiddenForOwner: j['hr_hidden_for_owner'] == true,
      grievanceOfficerName: _clean(j['grievance_officer_name']),
      grievanceOfficerEmail: _clean(j['grievance_officer_email']),
      dpaCurrentVersion: _clean(j['dpa_current_version']),
      dpaSignedVersion: _clean(j['dpa_signed_version']),
      dpaNeedsResign: j['dpa_needs_resign'] == true,
    );
  }

  static String? _clean(Object? raw) {
    final text = raw?.toString().trim();
    return text == null || text.isEmpty ? null : text;
  }
}
