// Conversion Details ("the bill") of a Won lead — 20-Dec-2026, owner request.
//
// What was actually sold once a lead is Won: a Purchase (invoice numbers + amounts + bill date),
// a Kitty enrolment (group / account numbers + amounts + enrolment date) or Both, against the
// showroom's own Customer ID, the mobile that ID was made with, and the showroom (a branch).
// A lead can carry several. Read/written through `/v1/customers/:id/conversions`.

double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;

/// A `YYYY-MM-DD` calendar day (no time, no timezone) as a local-midnight [DateTime].
DateTime? _day(Object? v) {
  if (v is! String || v.length < 10) return null;
  final y = int.tryParse(v.substring(0, 4));
  final m = int.tryParse(v.substring(5, 7));
  final d = int.tryParse(v.substring(8, 10));
  if (y == null || m == null || d == null) return null;
  return DateTime(y, m, d);
}

String _dayString(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// The three conversion types of the form, in the order the old site listed them.
const List<({String key, String label})> kConversionTypes = [
  (key: 'kitty', label: 'Kitty'),
  (key: 'purchase', label: 'Purchase'),
  (key: 'both', label: 'Both'),
];

String conversionTypeLabel(String key) => kConversionTypes
    .firstWhere((t) => t.key == key, orElse: () => (key: key, label: key))
    .label;

/// One entry of the Showroom dropdown — an active branch.
class ConversionShowroom {
  const ConversionShowroom({
    required this.id,
    required this.code,
    required this.name,
  });

  final String id;
  final String code;
  final String name;

  /// "MT-01 — Model Town": the code first, because the code is what staff know a showroom by.
  String get label => code.isEmpty ? name : '$code — $name';

  factory ConversionShowroom.fromJson(Map<String, dynamic> j) =>
      ConversionShowroom(
        id: j['id'] as String,
        code: (j['code'] as String?) ?? '',
        name: (j['name'] as String?) ?? '',
      );
}

class KittyEntry {
  const KittyEntry({
    required this.groupNo,
    required this.accountNo,
    required this.amount,
  });

  final String groupNo;
  final String accountNo;
  final double amount;

  factory KittyEntry.fromJson(Map<String, dynamic> j) => KittyEntry(
    groupNo: '${j['group_no'] ?? ''}',
    accountNo: '${j['account_no'] ?? ''}',
    amount: _num(j['amount']),
  );

  Map<String, dynamic> toJson() => {
    'group_no': groupNo,
    'account_no': accountNo,
    'amount': amount,
  };
}

class ConversionInvoice {
  const ConversionInvoice({required this.number, required this.amount});

  final String number;
  final double amount;

  factory ConversionInvoice.fromJson(Map<String, dynamic> j) =>
      ConversionInvoice(
        number: '${j['number'] ?? ''}',
        amount: _num(j['amount']),
      );

  Map<String, dynamic> toJson() => {'number': number, 'amount': amount};
}

/// One recorded conversion, as the server returns it.
class LeadConversion {
  const LeadConversion({
    required this.id,
    required this.type,
    required this.storeCustomerId,
    required this.customerMobile,
    required this.showroomName,
    this.branchId,
    this.showroomCode,
    this.kittyEntries = const [],
    this.kittyAmount = 0,
    this.kittyEnrolmentDate,
    this.invoices = const [],
    this.purchaseAmount = 0,
    this.billDate,
    this.billUrl,
    this.totalAmount = 0,
    this.agentName,
    this.recordedByName,
    this.createdAt,
    this.source = 'manual',
  });

  final String id;

  /// `erp` — put on by the showroom billing link; `manual` — typed in.
  final String source;
  bool get fromErp => source == 'erp';
  final String type; // kitty | purchase | both
  final String storeCustomerId;
  final String customerMobile;
  final String showroomName;
  final String? branchId;
  final String? showroomCode;
  final List<KittyEntry> kittyEntries;
  final double kittyAmount;
  final DateTime? kittyEnrolmentDate;
  final List<ConversionInvoice> invoices;
  final double purchaseAmount;
  final DateTime? billDate;
  final String? billUrl;
  final double totalAmount;
  final String? agentName;
  final String? recordedByName;
  final DateTime? createdAt;

  bool get hasKitty => type == 'kitty' || type == 'both';
  bool get hasPurchase => type == 'purchase' || type == 'both';

  String get showroomLabel => (showroomCode == null || showroomCode!.isEmpty)
      ? showroomName
      : '$showroomCode — $showroomName';

  factory LeadConversion.fromJson(Map<String, dynamic> j) => LeadConversion(
    id: j['id'] as String,
    type: (j['conversion_type'] as String?) ?? 'purchase',
    storeCustomerId: '${j['store_customer_id'] ?? ''}',
    customerMobile: '${j['customer_mobile'] ?? ''}',
    showroomName: '${j['showroom_name'] ?? ''}',
    branchId: j['branch_id'] as String?,
    showroomCode: j['showroom_code'] as String?,
    kittyEntries: [
      for (final e in (j['kitty_entries'] as List? ?? const []))
        KittyEntry.fromJson(Map<String, dynamic>.from(e as Map)),
    ],
    kittyAmount: _num(j['kitty_amount']),
    kittyEnrolmentDate: _day(j['kitty_enrolment_date']),
    invoices: [
      for (final e in (j['invoices'] as List? ?? const []))
        ConversionInvoice.fromJson(Map<String, dynamic>.from(e as Map)),
    ],
    purchaseAmount: _num(j['purchase_amount']),
    billDate: _day(j['bill_date']),
    billUrl: j['bill_url'] as String?,
    totalAmount: _num(j['total_amount']),
    agentName: j['agent_name'] as String?,
    recordedByName: j['recorded_by_name'] as String?,
    createdAt: DateTime.tryParse('${j['created_at'] ?? ''}')?.toLocal(),
    source: (j['source'] as String?) ?? 'manual',
  );
}

/// `GET /v1/customers/:id/conversions`: the lead's history plus what the form needs.
class LeadConversions {
  const LeadConversions({
    this.items = const [],
    this.showrooms = const [],
    this.available = true,
    this.canRecord = false,
    this.purchasesFromErp = false,
    this.purchaseClosedFrom,
    this.canCancel = false,
  });

  final List<LeadConversion> items;
  final List<ConversionShowroom> showrooms;

  /// False until the server's database has the conversions table (then nothing is offered).
  final bool available;

  /// True only for a Won lead.
  final bool canRecord;

  /// The showroom billing link is on for this workspace (23-Dec-2026).
  final bool purchasesFromErp;

  /// For staff, once the link is on: a purchase with a bill date on or after this day cannot be
  /// typed in — it arrives from the billing by itself. Null for owner/admin and when the link is off.
  final DateTime? purchaseClosedFrom;

  /// Owner / admin: may cancel a typed-in entry (with a reason).
  final bool canCancel;

  factory LeadConversions.fromJson(Map<String, dynamic> j) => LeadConversions(
    items: [
      for (final e in (j['data'] as List? ?? const []))
        LeadConversion.fromJson(Map<String, dynamic>.from(e as Map)),
    ],
    showrooms: [
      for (final e in (j['showrooms'] as List? ?? const []))
        ConversionShowroom.fromJson(Map<String, dynamic>.from(e as Map)),
    ],
    available: j['available'] != false,
    canRecord: j['can_record'] == true,
    purchasesFromErp: j['purchases_from_erp'] == true,
    purchaseClosedFrom: _day(j['purchase_closed_from']),
    canCancel: j['can_cancel'] == true,
  );
}

/// What the form sends. The totals are NOT sent — the server sums the lines itself.
class NewLeadConversion {
  const NewLeadConversion({
    required this.type,
    required this.storeCustomerId,
    required this.customerMobile,
    required this.branchId,
    this.kittyEntries = const [],
    this.kittyEnrolmentDate,
    this.invoices = const [],
    this.billDate,
    this.billUrl,
  });

  final String type;
  final String storeCustomerId;
  final String customerMobile;
  final String branchId;
  final List<KittyEntry> kittyEntries;
  final DateTime? kittyEnrolmentDate;
  final List<ConversionInvoice> invoices;
  final DateTime? billDate;
  final String? billUrl;

  Map<String, dynamic> toJson() {
    final kitty = type == 'kitty' || type == 'both';
    final purchase = type == 'purchase' || type == 'both';
    return {
      'conversion_type': type,
      'store_customer_id': storeCustomerId.trim(),
      'customer_mobile': customerMobile.trim(),
      'branch_id': branchId,
      // A type never carries the other type's fields (the server refuses them).
      if (kitty) 'kitty_entries': [for (final e in kittyEntries) e.toJson()],
      if (kitty && kittyEnrolmentDate != null)
        'kitty_enrolment_date': _dayString(kittyEnrolmentDate!),
      if (purchase) 'invoices': [for (final e in invoices) e.toJson()],
      if (purchase && billDate != null) 'bill_date': _dayString(billDate!),
      if (billUrl != null && billUrl!.trim().isNotEmpty)
        'bill_url': billUrl!.trim(),
    };
  }
}
