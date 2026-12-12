// Payroll group models for `GET/POST /v1/payroll-groups`
// (src/routes/payrollGroups.js, HRMS Phase 3 · Day 2 · §5.3/§5.9). A payroll_group is a per-tenant
// COMPENSATION TEMPLATE: a reusable bundle of gross-wage heads + statutory toggles + payroll rules
// that branches/employees are assigned to (NOT a per-employee CTC breakup). The whole template
// lives in the `config` JSONB column;
// the Day-4 expander (services/payrollRun.js) is what turns gross × these heads into a pay line.
//
// Parsing is deliberately TOLERANT (mirrors branch.dart): every field is
// optional/skeletal on the backend (a group can be created empty and filled in later), node-pg can
// serialise NUMERIC/COUNT as STRINGS, and config is free-form JSONB — a bare `as` cast on any of
// these throws and would crash the whole list parse (the "Could not load" class of bug). So defaults
// are applied for missing keys and `calc_value`/counts are parsed via the num-or-string helpers.

double? _dOrNull(Object? o) => o is num
    ? o.toDouble()
    : (o is String && o.isNotEmpty ? double.tryParse(o) : null);
int _int(Object? o) =>
    o is num ? o.toInt() : (o is String ? int.tryParse(o) ?? 0 : 0);
DateTime? _dt(Object? o) =>
    o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;

/// One head row inside `config.gross_wages_heads` / `config.other_deduction_heads`. Mirrors the
/// backend headSchema (payrollGroups.js) + the salary builder's componentItemSchema field set
/// (calc_type + calc_value + statutory wage-base flags), but keyed off a free-form `key`/`name`
/// (a group template is not bound to the wage_components master).
class PayrollHead {
  const PayrollHead({
    required this.key,
    required this.name,
    this.calcType = 'fixed',
    this.calcValue,
    this.isPfWage = false,
    this.isEsiWage = false,
    this.isBonusWage = false,
    this.isGratuityWage = false,
    this.isLtaEligible = false,
    this.isTaxable = true,
  });

  final String key;
  final String name;
  final String
  calcType; // fixed / percent_of_ctc / percent_of_basic / percent_of_gross / balancing
  final double?
  calcValue; // required for percent_*; null for fixed/balancing (percentCoherent)
  final bool isPfWage;
  final bool isEsiWage;
  final bool isBonusWage;
  final bool isGratuityWage;
  final bool isLtaEligible;
  final bool isTaxable;

  bool get isPercent => calcType.startsWith('percent_');

  factory PayrollHead.fromJson(Map<String, dynamic> j) => PayrollHead(
    key: (j['key'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    calcType: (j['calc_type'] ?? 'fixed').toString(),
    calcValue: _dOrNull(j['calc_value']),
    isPfWage: j['is_pf_wage'] == true,
    isEsiWage: j['is_esi_wage'] == true,
    isBonusWage: j['is_bonus_wage'] == true,
    isGratuityWage: j['is_gratuity_wage'] == true,
    isLtaEligible: j['is_lta_eligible'] == true,
    isTaxable:
        j['is_taxable'] != false, // default true; only explicit false flips it
  );

  /// Serialise back to the backend head shape. `calc_value` is omitted entirely when null so a
  /// fixed/balancing head satisfies percentCoherent (a present null would be fine too, but omitting
  /// matches the salary builder's POST shape). Statutory flags are always sent as plain booleans.
  Map<String, dynamic> toJson() => {
    'key': key,
    'name': name,
    'calc_type': calcType,
    if (calcValue != null) 'calc_value': calcValue,
    'is_pf_wage': isPfWage,
    'is_esi_wage': isEsiWage,
    'is_bonus_wage': isBonusWage,
    'is_gratuity_wage': isGratuityWage,
    'is_lta_eligible': isLtaEligible,
    'is_taxable': isTaxable,
  };
}

/// The statutory on/off toggles inside `config.statutory` (payrollGroups.js statutorySchema). Each is
/// a plain boolean; a per-statute line is only levied when BOTH this toggle AND the employee's own
/// flag (pf_applicable/esi_applicable) are on (Day-4 D4.4). All default OFF (explicit opt-in), and a
/// missing block parses to all-off rather than throwing.
class PayrollStatutory {
  const PayrollStatutory({
    this.pfEnabled = false,
    this.esiEnabled = false,
    this.ptEnabled = false,
    this.lwfEnabled = false,
    this.tdsEnabled = false,
    this.pfApplyWageCeiling = false,
  });

  final bool pfEnabled;
  final bool esiEnabled;
  final bool ptEnabled;
  final bool lwfEnabled;
  final bool
  tdsEnabled; // honoured as a placeholder only — TDS is descoped from the v1 run (D4.4)
  final bool pfApplyWageCeiling; // EPF ₹15k wage ceiling on/off

  factory PayrollStatutory.fromJson(Map<String, dynamic> j) => PayrollStatutory(
    pfEnabled: j['pf_enabled'] == true,
    esiEnabled: j['esi_enabled'] == true,
    ptEnabled: j['pt_enabled'] == true,
    lwfEnabled: j['lwf_enabled'] == true,
    tdsEnabled: j['tds_enabled'] == true,
    pfApplyWageCeiling: j['pf_apply_wage_ceiling'] == true,
  );

  Map<String, dynamic> toJson() => {
    'pf_enabled': pfEnabled,
    'esi_enabled': esiEnabled,
    'pt_enabled': ptEnabled,
    'lwf_enabled': lwfEnabled,
    'tds_enabled': tdsEnabled,
    'pf_apply_wage_ceiling': pfApplyWageCeiling,
  };
}

/// The computation rules inside `config.rules` (payrollGroups.js rulesSchema). `dailyWageBasis` drives
/// the Day-4 proration divisor; the rest are payroll-engine knobs. `dailyWageBasis` is kept as a raw
/// string (defaulting to 'calendar_days', the locked tenant default) rather than an enum so an unknown
/// future basis from a newer backend never throws on parse.
class PayrollRules {
  const PayrollRules({
    this.dailyWageBasis = 'calendar_days',
    this.fixedDivisor,
    this.unusedFlexOffAction = 'none',
    this.unusedFlexOffMultiplier,
    this.offDayMultiplier,
    this.otModel,
    this.rounding,
    this.cycle,
  });

  final String
  dailyWageBasis; // calendar_days | working_days | fixed_26 | fixed_custom | flexible_entitlement
  final int? fixedDivisor;
  final String unusedFlexOffAction; // none | cash | compoff
  final double? unusedFlexOffMultiplier;
  final double? offDayMultiplier; // week-off worked paid at N× daily wage
  final String? otModel;
  final String? rounding;
  final String? cycle;

  static const dailyWageBases = [
    'calendar_days',
    'working_days',
    'fixed_26',
    'fixed_custom',
    'flexible_entitlement',
  ];

  factory PayrollRules.fromJson(Map<String, dynamic> j) => PayrollRules(
    dailyWageBasis: (j['daily_wage_basis'] ?? 'calendar_days').toString(),
    fixedDivisor: (j['fixed_divisor'] as num?)?.toInt(),
    unusedFlexOffAction: (j['unused_flex_off_action'] ?? 'none').toString(),
    unusedFlexOffMultiplier: _dOrNull(j['unused_flex_off_multiplier']),
    offDayMultiplier: _dOrNull(j['off_day_multiplier']),
    otModel: (j['ot_model'] as Object?)?.toString(),
    rounding: (j['rounding'] as Object?)?.toString(),
    cycle: (j['cycle'] as Object?)?.toString(),
  );

  /// Serialise back to the backend rules shape. Optional knobs are omitted when null so the strict()
  /// backend schema isn't handed `null`s for fields it treats as optional; `daily_wage_basis` always
  /// rides along (it has a meaningful default).
  Map<String, dynamic> toJson() => {
    'daily_wage_basis': dailyWageBasis,
    if (fixedDivisor != null) 'fixed_divisor': fixedDivisor,
    'unused_flex_off_action': unusedFlexOffAction,
    if (unusedFlexOffMultiplier != null)
      'unused_flex_off_multiplier': unusedFlexOffMultiplier,
    if (offDayMultiplier != null) 'off_day_multiplier': offDayMultiplier,
    if (otModel != null && otModel!.isNotEmpty) 'ot_model': otModel,
    if (rounding != null && rounding!.isNotEmpty) 'rounding': rounding,
    if (cycle != null && cycle!.isNotEmpty) 'cycle': cycle,
  };
}

/// The full `config` JSONB document of a payroll group (payrollGroups.js configSchema). Holds the two
/// head tables + the statutory toggles + the rules. A wholly-missing/empty config parses to empty
/// head lists + all-off statutory + default rules (matching how the backend treats a skeletal group).
class PayrollGroupConfig {
  const PayrollGroupConfig({
    this.grossWagesHeads = const [],
    this.otherDeductionHeads = const [],
    this.statutory = const PayrollStatutory(),
    this.rules = const PayrollRules(),
  });

  final List<PayrollHead> grossWagesHeads;
  final List<PayrollHead> otherDeductionHeads;
  final PayrollStatutory statutory;
  final PayrollRules rules;

  static List<PayrollHead> _heads(Object? o) => (o is List)
      ? o
            .whereType<Map>()
            .map((e) => PayrollHead.fromJson(Map<String, dynamic>.from(e)))
            .toList()
      : const [];

  static Map<String, dynamic> _map(Object? o) =>
      o is Map ? Map<String, dynamic>.from(o) : const {};

  factory PayrollGroupConfig.fromJson(Map<String, dynamic> j) =>
      PayrollGroupConfig(
        grossWagesHeads: _heads(j['gross_wages_heads']),
        otherDeductionHeads: _heads(j['other_deduction_heads']),
        statutory: PayrollStatutory.fromJson(_map(j['statutory'])),
        rules: PayrollRules.fromJson(_map(j['rules'])),
      );

  /// Serialise the whole template back for POST/PATCH. Mirrors the backend configSchema keys exactly
  /// (a typo'd key would be a clean 400 against the strict() schema). The whole config REPLACES the
  /// stored one on PATCH — there is no per-key merge — matching how the builder posts it.
  Map<String, dynamic> toJson() => {
    'gross_wages_heads': grossWagesHeads.map((h) => h.toJson()).toList(),
    'other_deduction_heads': otherDeductionHeads
        .map((h) => h.toJson())
        .toList(),
    'statutory': statutory.toJson(),
    'rules': rules.toJson(),
  };
}

/// A payroll group row as returned by `GET /v1/payroll-groups` (each carries the derived
/// `employee_count` ::int — see payrollGroups.js EMPLOYEE_COUNT_SUBQ: users directly assigned PLUS
/// branch-inherited users whose own override is NULL).
class PayrollGroup {
  const PayrollGroup({
    required this.id,
    required this.name,
    this.config = const PayrollGroupConfig(),
    this.isActive = true,
    this.employeeCount = 0,
    this.createdBy,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String name;
  final PayrollGroupConfig config;
  final bool isActive;
  final int employeeCount;
  final String? createdBy;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  factory PayrollGroup.fromJson(Map<String, dynamic> j) => PayrollGroup(
    id: j['id'] as String,
    name: (j['name'] ?? '').toString(),
    config: PayrollGroupConfig.fromJson(
      j['config'] is Map
          ? Map<String, dynamic>.from(j['config'] as Map)
          : const {},
    ),
    isActive:
        j['is_active'] != false, // default true; only explicit false flips it
    employeeCount: _int(j['employee_count']),
    createdBy: j['created_by'] as String?,
    createdAt: _dt(j['created_at']),
    updatedAt: _dt(j['updated_at']),
  );
}
