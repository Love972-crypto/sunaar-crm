import 'api_client.dart';

// ============================================================================
// Showroom bills (23-Dec-2026, owner request) — `/v1/erp`, owner / admin.
//
// The server copies every bill from the showroom billing (the ERP) and decides, by the rules,
// whose account it goes on: the CRM person who holds the lead AND spoke to that number before
// the bill, for a customer who had never bought before. This client reads that list with the
// reason for every bill, and carries the three hand decisions: put a bill on a lead, take a
// bill off, or hand it back to the automatic rules.
// ============================================================================

int _int(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
Map<String, dynamic> _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

/// Every state a showroom bill can be in, in the order the filter lists them.
const List<({String key, String label, String why})> kErpBillStatuses = [
  (
    key: 'credited',
    label: 'Credited',
    why: 'On the CRM person\'s account.',
  ),
  (
    key: 'no_call',
    label: 'No call before bill',
    why:
        'There is a lead on this number, but its CRM person had no connected call before the bill.',
  ),
  (
    key: 'old_customer',
    label: 'Old customer',
    why: 'This customer had already bought before the CRM person first spoke to them.',
  ),
  (
    key: 'later_month',
    label: 'Later month',
    why: 'Only the month of the customer\'s first purchase counts.',
  ),
  (
    key: 'no_lead',
    label: 'No lead',
    why: 'No lead in the CRM has this mobile number.',
  ),
  (
    key: 'no_customer',
    label: 'No usable number',
    why:
        'The bill has no mobile, or the number sits on many customers (a showroom or staff number).',
  ),
  (
    key: 'not_a_sale',
    label: 'Not a sale',
    why: 'An advance, a fully returned bill, or a bill below the smallest amount.',
  ),
  (
    key: 'removed',
    label: 'Taken off',
    why: 'An admin took this bill off by hand.',
  ),
  (
    key: 'before_start',
    label: 'Before start',
    why: 'Dated before the month the rules start in.',
  ),
  (key: 'pending', label: 'Waiting', why: 'Not decided yet.'),
];

({String key, String label, String why}) erpBillStatus(String key) =>
    kErpBillStatuses.firstWhere(
      (s) => s.key == key,
      orElse: () => (key: key, label: key, why: ''),
    );

/// One bill of the showroom billing, and what became of it.
class ErpBill {
  const ErpBill({
    required this.key,
    required this.status,
    this.showroomCode = '',
    this.invoiceNo = '',
    this.billDate,
    this.erpCustomerId,
    this.customerName = '',
    this.customerMobile,
    this.netAmount = 0,
    this.isSale = true,
    this.isFullyReturned = false,
    this.leadId,
    this.leadName,
    this.agentId,
    this.agentName,
    this.locked = false,
    this.lockedByName,
    this.lockReason,
  });

  final String key;
  final String status;
  final String showroomCode;
  final String invoiceNo;
  final String? billDate; // YYYY-MM-DD
  final String? erpCustomerId;
  final String customerName;
  final String? customerMobile;
  final double netAmount;
  final bool isSale;
  final bool isFullyReturned;
  final String? leadId;
  final String? leadName;
  final String? agentId;
  final String? agentName;

  /// An admin decided this bill by hand; the automatic rules leave it alone.
  final bool locked;
  final String? lockedByName;
  final String? lockReason;

  bool get credited => status == 'credited';

  /// A bill an admin could put on a lead: a real sale with a number on it.
  bool get canCredit =>
      isSale &&
      !isFullyReturned &&
      netAmount > 0 &&
      (customerMobile ?? '').length == 10;

  factory ErpBill.fromJson(Map<String, dynamic> j) => ErpBill(
    key: '${j['erp_bill_key']}',
    status: (j['status'] as String?) ?? 'pending',
    showroomCode: (j['showroom_code'] as String?) ?? '',
    invoiceNo: '${j['invoice_no'] ?? ''}',
    billDate: j['bill_date'] as String?,
    erpCustomerId: j['erp_customer_id'] as String?,
    customerName: (j['customer_name'] as String?) ?? '',
    customerMobile: j['customer_mobile'] as String?,
    netAmount: _num(j['net_amount']),
    isSale: j['is_sale'] != false,
    isFullyReturned: j['is_fully_returned'] == true,
    leadId: j['lead_id'] as String?,
    leadName: j['lead_name'] as String?,
    agentId: j['agent_id'] as String?,
    agentName: j['agent_name'] as String?,
    locked: j['locked'] == true,
    lockedByName: j['locked_by_name'] as String?,
    lockReason: j['lock_reason'] as String?,
  );
}

/// One page of the list, with the count of every state in the chosen dates.
class ErpBillList {
  const ErpBillList({
    required this.from,
    required this.to,
    this.connected = false,
    this.creditFrom,
    this.counts = const {},
    this.amounts = const {},
    this.page = 1,
    this.hasMore = false,
    this.bills = const [],
  });

  final String from;
  final String to;

  /// The server has the billing database's login and can pull from it.
  final bool connected;

  /// `YYYY-MM-DD` — bills from this day are put on by themselves. Null = never.
  final String? creditFrom;
  final Map<String, int> counts;
  final Map<String, double> amounts;
  final int page;
  final bool hasMore;
  final List<ErpBill> bills;

  int get total => counts.values.fold(0, (a, b) => a + b);

  factory ErpBillList.fromJson(Map<String, dynamic> j) {
    final counts = <String, int>{};
    final amounts = <String, double>{};
    for (final c in (j['counts'] as List? ?? const [])) {
      final m = _map(c);
      counts['${m['status']}'] = _int(m['bills']);
      amounts['${m['status']}'] = _num(m['amount']);
    }
    return ErpBillList(
      from: '${j['from']}',
      to: '${j['to']}',
      connected: j['connected'] == true,
      creditFrom: j['credit_from'] as String?,
      counts: counts,
      amounts: amounts,
      page: _int(j['page'] ?? 1),
      hasMore: j['has_more'] == true,
      bills: [
        for (final b in (j['data'] as List? ?? const []))
          ErpBill.fromJson(_map(b)),
      ],
    );
  }
}

/// Whether the link is on, and when it last ran.
class ErpStatus {
  const ErpStatus({
    this.connected = false,
    this.syncing = false,
    this.today,
    this.creditFrom,
    this.billsSyncedAt,
    this.mastersSyncedAt,
    this.callingBuiltFor,
    this.lastError,
    this.lastErrorAt,
  });

  final bool connected;
  final bool syncing;
  final String? today;
  final String? creditFrom;
  final DateTime? billsSyncedAt;
  final DateTime? mastersSyncedAt;
  final String? callingBuiltFor;
  final String? lastError;
  final DateTime? lastErrorAt;

  factory ErpStatus.fromJson(Map<String, dynamic> j) => ErpStatus(
    connected: j['connected'] == true,
    syncing: j['syncing'] == true,
    today: j['today'] as String?,
    creditFrom: j['credit_from'] as String?,
    billsSyncedAt: DateTime.tryParse(
      '${j['bills_synced_at'] ?? ''}',
    )?.toLocal(),
    mastersSyncedAt: DateTime.tryParse(
      '${j['masters_synced_at'] ?? ''}',
    )?.toLocal(),
    callingBuiltFor: j['calling_built_for'] as String?,
    lastError: j['last_error'] as String?,
    lastErrorAt: DateTime.tryParse('${j['last_error_at'] ?? ''}')?.toLocal(),
  );
}

class ErpApi {
  ErpApi(this._client);

  final ApiClient _client;

  /// `GET /v1/erp/status`
  Future<ErpStatus> status() async {
    final res = await _client.dio.get('/v1/erp/status');
    return ErpStatus.fromJson(_map(res.data));
  }

  /// `POST /v1/erp/sync` — pull from the billing now (instead of waiting for the next round).
  Future<void> syncNow() async {
    await _client.dio.post('/v1/erp/sync', data: const <String, dynamic>{});
  }

  /// `GET /v1/erp/bills?status=&from=&to=&q=&page=` — omit the dates for this month.
  Future<ErpBillList> bills({
    String? status,
    String? from,
    String? to,
    String? q,
    int page = 1,
  }) async {
    final res = await _client.dio.get(
      '/v1/erp/bills',
      queryParameters: {
        if (status != null && status != 'all') 'status': status,
        'from': ?from,
        'to': ?to,
        if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
        'page': page,
      },
    );
    return ErpBillList.fromJson(_map(res.data));
  }

  /// `POST /v1/erp/bills/credit` — put the bill on a lead by hand ([agentId] null = the lead's
  /// own CRM person). The automatic rules then leave the bill alone.
  Future<ErpBill> credit({
    required String billKey,
    required String leadId,
    String? agentId,
    required String reason,
  }) async {
    final res = await _client.dio.post(
      '/v1/erp/bills/credit',
      data: {
        'erp_bill_key': billKey,
        'customer_id': leadId,
        'agent_id': ?agentId,
        'reason': reason,
      },
    );
    return ErpBill.fromJson(_map((res.data as Map)['bill']));
  }

  /// `POST /v1/erp/bills/remove` — take the bill off by hand; it is not put back.
  Future<ErpBill> remove({
    required String billKey,
    required String reason,
  }) async {
    final res = await _client.dio.post(
      '/v1/erp/bills/remove',
      data: {'erp_bill_key': billKey, 'reason': reason},
    );
    return ErpBill.fromJson(_map((res.data as Map)['bill']));
  }

  /// `POST /v1/erp/bills/auto` — undo a hand decision: the rules decide again.
  Future<ErpBill> backToAuto({required String billKey}) async {
    final res = await _client.dio.post(
      '/v1/erp/bills/auto',
      data: {'erp_bill_key': billKey},
    );
    return ErpBill.fromJson(_map((res.data as Map)['bill']));
  }
}
