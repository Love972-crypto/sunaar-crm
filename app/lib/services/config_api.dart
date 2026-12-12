import 'api_client.dart';

/// The tenant-level HR-policy block persisted in `tenants.settings` (JSONB) and
/// served by `GET`/`PATCH /v1/settings/hr-policy` (Phase-4 Day 2, Epic A; R1/R8/R13).
///
/// Every field is BACK-COMPAT by design: a tenant that never opened the HR Policy
/// screen has these keys unset, and the backend resolves them to today's baseline
/// (`correctionsEnabled = true`, OT/comp-off off, auto-approve unset/off, photo-punch
/// on, daily-wage default = `calendar_days`). The nullable money/threshold fields read
/// `null` when unset — `null` means "off" / "use the engine default", NOT zero.
///
/// This is the TENANT writer only. Engine rules that live per-shift (the late-fine
/// ladder) or per-group (off-day multiplier / daily-wage basis / statutory toggles)
/// are deliberately NOT here (R1) — the screen is a NAVIGATOR to those editors.
class HrPolicy {
  const HrPolicy({
    required this.correctionsEnabled,
    required this.correctionMaxPerMonth,
    required this.correctionWindowDays,
    this.correctionAutoApproveMaxMin,
    required this.overtimeEnabled,
    this.overtimeThresholdMin,
    required this.overtimePreApproval,
    this.overtimeMonthlyCapHours,
    required this.compoffEnabled,
    required this.photoPunchEnabled,
    required this.dailyWageBasisDefault,
  });

  // ── Corrections (A1/A2/A6) ────────────────────────────────────────────────
  /// Master switch for employee self-corrections. `false` blocks only NEW
  /// creation (the queue + decision endpoints stay open so admins clear backlog);
  /// the employee punch screen reads this same flag to hide its CTA.
  final bool correctionsEnabled;

  /// Max corrections an employee can file per calendar month (≥1; cap=0 would
  /// brick self-correction — R13).
  final int correctionMaxPerMonth;

  /// How many days back a punch can still be corrected (≥1).
  final int correctionWindowDays;

  /// Auto-approve threshold in minutes. `null` = auto-approve OFF (ships unset;
  /// consumed Day 5). When set, a correction within this minute-diff auto-applies.
  final int? correctionAutoApproveMaxMin;

  // ── Overtime (A3/A4/A6) — persisted now, consumed by the Day-9 money build ──
  final bool overtimeEnabled;

  /// Minutes worked past shift end before OT accrues. `null` = use engine default.
  final int? overtimeThresholdMin;

  final bool overtimePreApproval;

  /// OT hours ceiling per month. `null` = no cap.
  final int? overtimeMonthlyCapHours;

  // ── Comp-off toggle (A7) — mechanism is Day 9; this only persists the switch ─
  final bool compoffEnabled;

  // ── §2.6 Petpooja-confirmed tenant-wide keys ──────────────────────────────
  final bool photoPunchEnabled;

  /// The tenant DEFAULT daily-wage basis. The per-group value the engine reads is
  /// owned by the Payroll Group editor — this is only the default for new groups.
  /// One of `calendar_days` / `working_days` / `fixed_26`.
  final String dailyWageBasisDefault;

  factory HrPolicy.fromJson(Map<String, dynamic> j) {
    int? asIntOrNull(dynamic v) => v is num ? v.toInt() : null;
    return HrPolicy(
      correctionsEnabled: j['corrections_enabled'] as bool? ?? true,
      correctionMaxPerMonth: asIntOrNull(j['correction_max_per_month']) ?? 5,
      correctionWindowDays: asIntOrNull(j['correction_window_days']) ?? 7,
      correctionAutoApproveMaxMin: asIntOrNull(
        j['correction_auto_approve_max_min'],
      ),
      overtimeEnabled: j['overtime_enabled'] as bool? ?? false,
      overtimeThresholdMin: asIntOrNull(j['overtime_threshold_min']),
      overtimePreApproval: j['overtime_pre_approval'] as bool? ?? false,
      overtimeMonthlyCapHours: asIntOrNull(j['overtime_monthly_cap_hours']),
      compoffEnabled: j['compoff_enabled'] as bool? ?? false,
      photoPunchEnabled: j['photo_punch_enabled'] as bool? ?? true,
      dailyWageBasisDefault:
          (j['daily_wage_basis_default'] as String?) ?? 'calendar_days',
    );
  }
}

/// The valid daily-wage bases (mirrors the backend `DAILY_WAGE_BASES` + payrollGroups.js).
const List<String> kDailyWageBases = [
  'calendar_days',
  'working_days',
  'fixed_26',
];

/// Typed wrapper over the HR-policy config endpoints. Phase-4 Day 2.
class ConfigApi {
  ConfigApi(this._client);
  final ApiClient _client;

  /// `GET /v1/settings/hr-policy` — read the resolved tenant HR policy. Open to any
  /// signed-in member (the employee punch/correction screen reads `correctionsEnabled`).
  Future<HrPolicy> getHrPolicy() async {
    final res = await _client.dio.get('/v1/settings/hr-policy');
    return HrPolicy.fromJson(
      (res.data as Map<String, dynamic>)['hr_policy'] as Map<String, dynamic>,
    );
  }

  /// `PATCH /v1/settings/hr-policy` (admin) — send ONLY the changed keys (the backend
  /// merges them into `tenants.settings` and never overwrites the whole blob). Pass a
  /// `clear*` flag to explicitly write `null` to a nullable key (turn it OFF / back to
  /// the engine default); a non-null value sets it. Returns the resolved block so the
  /// caller can show the new effective values.
  ///
  /// The three nullable keys (`autoApproveMaxMin`, `overtimeThresholdMin`,
  /// `overtimeMonthlyCapHours`) take an explicit `clear*` companion because a plain
  /// `null` argument is ambiguous with "not changing this field" — `clear*: true`
  /// writes JSON null (off), while leaving both the value and the flag unset omits
  /// the key entirely.
  Future<HrPolicy> updateHrPolicy({
    bool? correctionsEnabled,
    int? correctionMaxPerMonth,
    int? correctionWindowDays,
    int? correctionAutoApproveMaxMin,
    bool clearAutoApprove = false,
    bool? overtimeEnabled,
    int? overtimeThresholdMin,
    bool clearOvertimeThreshold = false,
    bool? overtimePreApproval,
    int? overtimeMonthlyCapHours,
    bool clearOvertimeCap = false,
    bool? compoffEnabled,
    bool? photoPunchEnabled,
    String? dailyWageBasisDefault,
  }) async {
    final body = <String, dynamic>{};
    if (correctionsEnabled != null) {
      body['corrections_enabled'] = correctionsEnabled;
    }
    if (correctionMaxPerMonth != null) {
      body['correction_max_per_month'] = correctionMaxPerMonth;
    }
    if (correctionWindowDays != null) {
      body['correction_window_days'] = correctionWindowDays;
    }
    if (clearAutoApprove) {
      body['correction_auto_approve_max_min'] = null;
    } else if (correctionAutoApproveMaxMin != null) {
      body['correction_auto_approve_max_min'] = correctionAutoApproveMaxMin;
    }
    if (overtimeEnabled != null) body['overtime_enabled'] = overtimeEnabled;
    if (clearOvertimeThreshold) {
      body['overtime_threshold_min'] = null;
    } else if (overtimeThresholdMin != null) {
      body['overtime_threshold_min'] = overtimeThresholdMin;
    }
    if (overtimePreApproval != null) {
      body['overtime_pre_approval'] = overtimePreApproval;
    }
    if (clearOvertimeCap) {
      body['overtime_monthly_cap_hours'] = null;
    } else if (overtimeMonthlyCapHours != null) {
      body['overtime_monthly_cap_hours'] = overtimeMonthlyCapHours;
    }
    if (compoffEnabled != null) body['compoff_enabled'] = compoffEnabled;
    if (photoPunchEnabled != null) {
      body['photo_punch_enabled'] = photoPunchEnabled;
    }
    if (dailyWageBasisDefault != null) {
      body['daily_wage_basis_default'] = dailyWageBasisDefault;
    }
    final res = await _client.dio.patch('/v1/settings/hr-policy', data: body);
    return HrPolicy.fromJson(
      (res.data as Map<String, dynamic>)['hr_policy'] as Map<String, dynamic>,
    );
  }
}
