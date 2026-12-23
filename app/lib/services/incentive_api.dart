import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'api_client.dart';

// ============================================================================
// CRM incentive (20-Dec-2026, owner request) — `/v1/incentives`.
//
// The server works the incentive out on every read from the Conversion Details staff entered:
//   • a bill = a customer (showroom code + Customer ID), counted once, for all time;
//   • split bills within a day or two are added together, and a big total counts as 2 or 3 bills;
//   • the month's bill count picks ONE slab rate, paid on every bill; a Kitty earns nothing.
// This client only reads that result, saves the owner's rules, and downloads the Conversion
// report CSV (the old site's export).
// ============================================================================

double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
int _int(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;

/// "From this many bills in the month, every bill is paid at this rate."
class IncentiveSlab {
  const IncentiveSlab({required this.from, required this.rate});

  final int from;
  final double rate;

  factory IncentiveSlab.fromJson(Map<String, dynamic> j) =>
      IncentiveSlab(from: _int(j['from']), rate: _num(j['rate']));

  Map<String, dynamic> toJson() => {'from': from, 'rate': rate};
}

/// "A customer whose (combined) purchase reaches this amount counts as this many bills."
class BigBillTier {
  const BigBillTier({required this.amount, required this.bills});

  final double amount;
  final int bills;

  factory BigBillTier.fromJson(Map<String, dynamic> j) =>
      BigBillTier(amount: _num(j['amount']), bills: _int(j['bills']));

  Map<String, dynamic> toJson() => {'amount': amount, 'bills': bills};
}

class IncentiveRules {
  const IncentiveRules({
    required this.slabs,
    required this.bigBillTiers,
    this.splitWindowDays = 2,
    this.monthRuleFrom,
    this.callRuleEnabled = true,
    this.callRuleMaxDays = 0,
    this.minBillAmount = 0,
    this.isDefault = true,
  });

  final List<IncentiveSlab> slabs;
  final List<BigBillTier> bigBillTiers;
  final int splitWindowDays;

  /// `YYYY-MM` — the month the "first month" rule starts in, and from which showroom bills are
  /// put on a CRM person's account by themselves (23-Dec-2026). Null = never.
  final String? monthRuleFrom;

  /// A showroom bill is only credited when its CRM person spoke to that number before the bill.
  final bool callRuleEnabled;

  /// …within this many days before the bill (0 = any time before).
  final int callRuleMaxDays;

  /// A showroom bill below this net amount is not credited (0 = any amount above zero).
  final double minBillAmount;

  /// True until the owner saves a rule set of their own.
  final bool isDefault;

  factory IncentiveRules.fromJson(Map<String, dynamic> j) => IncentiveRules(
    slabs: [
      for (final s in (j['slabs'] as List? ?? const []))
        IncentiveSlab.fromJson(Map<String, dynamic>.from(s as Map)),
    ],
    bigBillTiers: [
      for (final t in (j['big_bill_tiers'] as List? ?? const []))
        BigBillTier.fromJson(Map<String, dynamic>.from(t as Map)),
    ],
    splitWindowDays: _int(j['split_window_days'] ?? 2),
    monthRuleFrom: j['month_rule_from'] as String?,
    callRuleEnabled: (j['call_rule'] as Map?)?['enabled'] != false,
    callRuleMaxDays: _int((j['call_rule'] as Map?)?['max_days'] ?? 0),
    minBillAmount: _num(j['min_bill_amount'] ?? 0),
    isDefault: j['is_default'] != false,
  );

  Map<String, dynamic> toJson() => {
    'slabs': [for (final s in slabs) s.toJson()],
    'big_bill_tiers': [for (final t in bigBillTiers) t.toJson()],
    'split_window_days': splitWindowDays,
    'month_rule_from': monthRuleFrom,
    'call_rule': {'enabled': callRuleEnabled, 'max_days': callRuleMaxDays},
    'min_bill_amount': minBillAmount,
  };

  /// "0–24", "25–49", "100+" — the bill range slab [i] covers.
  String slabRange(int i) {
    final from = slabs[i].from;
    return i + 1 < slabs.length ? '$from–${slabs[i + 1].from - 1}' : '$from+';
  }
}

/// One CRM user's month.
class IncentiveAgent {
  const IncentiveAgent({
    required this.agentId,
    required this.name,
    this.empCode,
    this.entries = 0,
    this.customers = 0,
    this.bigBills = 0,
    this.removed = 0,
    this.bills = 0,
    this.rate = 0,
    this.amount = 0,
    this.saleValue = 0,
  });

  final String? agentId;
  final String name;
  final String? empCode;

  /// Purchase entries with a bill date in the month.
  final int entries;

  /// Customers that counted.
  final int customers;

  /// Of those, how many counted as more than one bill.
  final int bigBills;

  /// Entries left out (repeat customers + split parts).
  final int removed;

  /// The bill count the incentive is paid on.
  final int bills;
  final double rate;
  final double amount;
  final double saleValue;

  factory IncentiveAgent.fromJson(Map<String, dynamic> j) => IncentiveAgent(
    agentId: j['agent_id'] as String?,
    name: (j['agent_name'] as String?) ?? 'Unassigned',
    empCode: j['emp_code'] as String?,
    entries: _int(j['entries']),
    customers: _int(j['customers']),
    bigBills: _int(j['big_bills']),
    removed: _int(j['removed']),
    bills: _int(j['bills']),
    rate: _num(j['rate']),
    amount: _num(j['amount']),
    saleValue: _num(j['sale_value']),
  );
}

/// One purchase entry of the month and why it counted, or did not.
class IncentiveEntry {
  const IncentiveEntry({
    required this.id,
    required this.status,
    this.customerId,
    this.leadName = '',
    this.agentId,
    this.agentName,
    this.uniqueId = '',
    this.uniqueId2 = '',
    this.billDate,
    this.purchaseAmount = 0,
    this.countedBills = 0,
    this.countedValue,
    this.countedBillDate,
    this.countedAgentName,
    this.source = 'manual',
  });

  final String id;

  /// counted | split | duplicate | later_month
  final String status;

  /// `erp` when the bill came from the showroom's billing by itself, `manual` when typed in.
  final String source;
  bool get fromErp => source == 'erp';
  final String? customerId;
  final String leadName;
  final String? agentId;
  final String? agentName;
  final String uniqueId;
  final String uniqueId2;
  final String? billDate; // YYYY-MM-DD
  final double purchaseAmount;
  final int countedBills;
  final double? countedValue;
  final String? countedBillDate;
  final String? countedAgentName;

  bool get counted => status == 'counted';

  factory IncentiveEntry.fromJson(Map<String, dynamic> j) => IncentiveEntry(
    id: j['id'] as String,
    status: (j['status'] as String?) ?? 'counted',
    customerId: j['customer_id'] as String?,
    leadName: (j['lead_name'] as String?) ?? '',
    agentId: j['agent_id'] as String?,
    agentName: j['agent_name'] as String?,
    uniqueId: (j['unique_id'] as String?) ?? '',
    uniqueId2: (j['unique_id_2'] as String?) ?? '',
    billDate: j['bill_date'] as String?,
    purchaseAmount: _num(j['purchase_amount']),
    countedBills: _int(j['counted_bills']),
    countedValue: j['counted_value'] == null ? null : _num(j['counted_value']),
    countedBillDate: j['counted_bill_date'] as String?,
    countedAgentName: j['counted_agent_name'] as String?,
    source: (j['source'] as String?) ?? 'manual',
  );
}

class IncentiveMonth {
  const IncentiveMonth({
    required this.month,
    required this.rules,
    this.available = true,
    this.canEditRules = false,
    this.mine = false,
    this.agents = const [],
    this.entries = const [],
    this.totalEntries = 0,
    this.totalBills = 0,
    this.totalRemoved = 0,
    this.totalAmount = 0,
  });

  final String month; // YYYY-MM
  final IncentiveRules rules;

  /// False until the server's database has the conversions table.
  final bool available;

  /// The owner and admins may change the rules.
  final bool canEditRules;

  /// True when this is one CRM user's own incentive (everyone except the owner and admins):
  /// [agents] is then just that person, and [entries] only theirs.
  final bool mine;
  final List<IncentiveAgent> agents;
  final List<IncentiveEntry> entries;
  final int totalEntries;
  final int totalBills;
  final int totalRemoved;
  final double totalAmount;

  factory IncentiveMonth.fromJson(Map<String, dynamic> j) {
    final t = Map<String, dynamic>.from((j['totals'] as Map?) ?? const {});
    return IncentiveMonth(
      month: j['month'] as String,
      rules: IncentiveRules.fromJson(
        Map<String, dynamic>.from(j['rules'] as Map),
      ),
      available: j['available'] != false,
      canEditRules: j['can_edit_rules'] == true,
      mine: j['scope'] == 'mine',
      agents: [
        for (final a in (j['agents'] as List? ?? const []))
          IncentiveAgent.fromJson(Map<String, dynamic>.from(a as Map)),
      ],
      entries: [
        for (final e in (j['entries'] as List? ?? const []))
          IncentiveEntry.fromJson(Map<String, dynamic>.from(e as Map)),
      ],
      totalEntries: _int(t['entries']),
      totalBills: _int(t['bills']),
      totalRemoved: _int(t['removed']),
      totalAmount: _num(t['amount']),
    );
  }
}

class IncentiveApi {
  IncentiveApi(this._client);

  final ApiClient _client;

  /// `GET /v1/incentives?month=YYYY-MM` — omit [month] for the current one.
  Future<IncentiveMonth> getMonth({String? month}) async {
    final res = await _client.dio.get(
      '/v1/incentives',
      queryParameters: {'month': ?month},
    );
    return IncentiveMonth.fromJson(Map<String, dynamic>.from(res.data as Map));
  }

  /// `PUT /v1/incentives/rules` — the whole rule set (owner / admin).
  Future<IncentiveRules> saveRules(IncentiveRules rules) async {
    final res = await _client.dio.put(
      '/v1/incentives/rules',
      data: rules.toJson(),
    );
    return IncentiveRules.fromJson(
      Map<String, dynamic>.from((res.data as Map)['rules'] as Map),
    );
  }

  /// `GET /v1/incentives/conversions/export` — the Conversion report CSV, every conversion
  /// entered between [from] and [to] (`YYYY-MM-DD`, both optional).
  Future<Uint8List> exportConversionsCsv({String? from, String? to}) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/incentives/conversions/export',
      queryParameters: {'from': ?from, 'to': ?to},
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }
}
