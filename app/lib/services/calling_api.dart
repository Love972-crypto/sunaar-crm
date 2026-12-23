import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'api_client.dart';

// ============================================================================
// CRM-Lite calling (23-Dec-2026, owner request) — `/v1/calling`.
//
// Three calling lists the server builds by itself from the showroom billing:
//   • Thank you      — everyone who bought yesterday (one call per customer);
//   • Birthday / anniversary — whose day is today;
//   • Kitty instalment — every customer with an instalment pending this month.
// The owner ticks who does which calling ("duties"); the server shares each list equally among
// those people. A person sees only the calls given to them; owner/admin see everybody's.
// "Called" and "spoke" are read from the phone's own call log — nobody ticks them by hand; the
// caller only records the result of the call.
// ============================================================================

int _int(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
Map<String, dynamic> _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

/// The three duties, in the order of the screen's tabs.
const List<({String key, String label})> kCallingDuties = [
  (key: 'thank_you', label: 'Thank you'),
  (key: 'celebration', label: 'Birthday / anniversary'),
  (key: 'kitty', label: 'Kitty instalment'),
];

String callingDutyLabel(String key) => kCallingDuties
    .firstWhere((d) => d.key == key, orElse: () => (key: key, label: key))
    .label;

const Map<String, String> kCallingKindLabels = {
  'thank_you': 'Thank you',
  'birthday': 'Birthday',
  'anniversary': 'Anniversary',
  'kitty': 'Kitty instalment',
};

/// The results a caller can record, per kind of call.
List<({String key, String label})> callingOutcomes(String kind) => [
  if (kind == 'thank_you') (key: 'spoke', label: 'Spoke'),
  if (kind == 'birthday' || kind == 'anniversary')
    (key: 'wished', label: 'Wished'),
  if (kind == 'kitty') ...[
    (key: 'will_pay', label: 'Will pay'),
    (key: 'paid', label: 'Already paid'),
  ],
  (key: 'no_answer', label: 'No answer'),
  (key: 'call_back', label: 'Call back'),
  (key: 'wrong_number', label: 'Wrong number'),
  if (kind == 'kitty') (key: 'not_interested', label: 'Not interested'),
];

const Map<String, String> kCallingOutcomeLabels = {
  'spoke': 'Spoke',
  'wished': 'Wished',
  'will_pay': 'Will pay',
  'paid': 'Already paid',
  'no_answer': 'No answer',
  'call_back': 'Call back',
  'wrong_number': 'Wrong number',
  'not_interested': 'Not interested',
};

/// One call to make.
class CallingTask {
  const CallingTask({
    required this.id,
    required this.kind,
    this.dueDate,
    this.customerName = '',
    this.mobile = '',
    this.showroomCode,
    this.detail = const {},
    this.assignedToUserId,
    this.assignedToName,
    this.status = 'pending',
    this.outcome,
    this.note,
    this.calls = 0,
    this.connectedCalls = 0,
    this.talkSeconds = 0,
    this.lastCallAt,
  });

  final String id;

  /// thank_you | birthday | anniversary | kitty
  final String kind;
  final String? dueDate; // YYYY-MM-DD
  final String customerName;
  final String mobile; // 10 digits
  final String? showroomCode;
  final Map<String, dynamic> detail;
  final String? assignedToUserId;
  final String? assignedToName;

  /// pending | done
  final String status;
  final String? outcome;
  final String? note;

  /// From the caller's own phone call log, since the call was listed.
  final int calls;
  final int connectedCalls;
  final int talkSeconds;
  final DateTime? lastCallAt;

  bool get called => calls > 0 || status == 'done';
  bool get spoke => connectedCalls > 0;

  /// Thank you: the purchase amount. Kitty: the amount pending.
  double get amount => _num(detail['amount']);

  /// Kitty: the most instalments pending on any one account.
  int get pendingInstalments => _int(detail['pending']);

  /// Birthday / anniversary: everyone on this number whose day it is.
  List<String> get names => [
    for (final n in (detail['names'] as List? ?? const [])) '$n',
  ];

  /// Thank you: the bills of that day.
  List<({String number, double amount, String showroom})> get bills => [
    for (final b in (detail['bills'] as List? ?? const []))
      (
        number: '${_map(b)['number'] ?? ''}',
        amount: _num(_map(b)['amount']),
        showroom: '${_map(b)['showroom'] ?? ''}',
      ),
  ];

  /// Kitty: each account with something pending.
  List<({String scheme, String account, int pending, double instalment})>
  get accounts => [
    for (final a in (detail['accounts'] as List? ?? const []))
      (
        scheme: '${_map(a)['scheme'] ?? ''}',
        account: '${_map(a)['account'] ?? ''}',
        pending: _int(_map(a)['pending']),
        instalment: _num(_map(a)['installment']),
      ),
  ];

  factory CallingTask.fromJson(Map<String, dynamic> j) => CallingTask(
    id: j['id'] as String,
    kind: (j['kind'] as String?) ?? 'thank_you',
    dueDate: j['due_date'] as String?,
    customerName: (j['customer_name'] as String?) ?? '',
    mobile: '${j['mobile'] ?? ''}',
    showroomCode: j['showroom_code'] as String?,
    detail: _map(j['detail']),
    assignedToUserId: j['assigned_to_user_id'] as String?,
    assignedToName: j['assigned_to_name'] as String?,
    status: (j['status'] as String?) ?? 'pending',
    outcome: j['outcome'] as String?,
    note: j['note'] as String?,
    calls: _int(j['calls']),
    connectedCalls: _int(j['connected_calls']),
    talkSeconds: _int(j['talk_seconds']),
    lastCallAt: DateTime.tryParse('${j['last_call_at'] ?? ''}')?.toLocal(),
  );
}

/// One tab's list.
class CallingTasks {
  const CallingTasks({
    required this.duty,
    required this.date,
    this.mine = true,
    this.total = 0,
    this.pending = 0,
    this.called = 0,
    this.spoke = 0,
    this.page = 1,
    this.hasMore = false,
    this.tasks = const [],
  });

  final String duty;
  final String date;

  /// True for everyone except owner/admin: only the calls given to them.
  final bool mine;
  final int total;
  final int pending;
  final int called;
  final int spoke;
  final int page;
  final bool hasMore;
  final List<CallingTask> tasks;

  factory CallingTasks.fromJson(Map<String, dynamic> j) {
    final c = _map(j['counts']);
    return CallingTasks(
      duty: '${j['duty']}',
      date: '${j['date']}',
      mine: j['scope'] != 'all',
      total: _int(c['total']),
      pending: _int(c['pending']),
      called: _int(c['called']),
      spoke: _int(c['spoke']),
      page: _int(j['page'] ?? 1),
      hasMore: j['has_more'] == true,
      tasks: [
        for (final t in (j['data'] as List? ?? const []))
          CallingTask.fromJson(_map(t)),
      ],
    );
  }
}

/// What is left today, per duty (the tab badges).
class CallingSummary {
  const CallingSummary({
    this.today,
    this.mine = true,
    this.myDuties = const [],
    this.duties = const {},
  });

  final String? today;
  final bool mine;

  /// The duties the signed-in person holds.
  final List<String> myDuties;
  final Map<String, ({int total, int pending, int called, int unassigned})>
  duties;

  int pendingOf(String duty) => duties[duty]?.pending ?? 0;

  factory CallingSummary.fromJson(Map<String, dynamic> j) => CallingSummary(
    today: j['today'] as String?,
    mine: j['scope'] != 'all',
    myDuties: [for (final d in (j['my_duties'] as List? ?? const [])) '$d'],
    duties: {
      for (final d in (j['duties'] as List? ?? const []))
        '${_map(d)['duty']}': (
          total: _int(_map(d)['total']),
          pending: _int(_map(d)['pending']),
          called: _int(_map(d)['called']),
          unassigned: _int(_map(d)['unassigned']),
        ),
    },
  );
}

/// One person on the calling roster and what they are ticked for.
class CallingDutyUser {
  const CallingDutyUser({
    required this.id,
    required this.name,
    this.empCode,
    this.designation,
    this.duties = const [],
    this.pending = 0,
  });

  final String id;
  final String name;
  final String? empCode;
  final String? designation;
  final List<String> duties;

  /// Calls waiting with this person right now.
  final int pending;

  factory CallingDutyUser.fromJson(Map<String, dynamic> j) => CallingDutyUser(
    id: j['id'] as String,
    name: (j['name'] as String?) ?? '',
    empCode: j['emp_code'] as String?,
    designation: j['designation'] as String?,
    duties: [for (final d in (j['duties'] as List? ?? const [])) '$d'],
    pending: _int(j['pending']),
  );
}

/// One person's line of the report.
class CallingReportPerson {
  const CallingReportPerson({
    required this.userId,
    required this.name,
    this.listed = 0,
    this.called = 0,
    this.spoke = 0,
    this.pending = 0,
    this.talkSeconds = 0,
  });

  final String userId;
  final String name;
  final int listed;
  final int called;
  final int spoke;
  final int pending;
  final int talkSeconds;

  factory CallingReportPerson.fromJson(Map<String, dynamic> j) =>
      CallingReportPerson(
        userId: '${j['user_id']}',
        name: (j['name'] as String?) ?? '',
        listed: _int(j['listed']),
        called: _int(j['called']),
        spoke: _int(j['spoke']),
        pending: _int(j['pending']),
        talkSeconds: _int(j['talk_seconds']),
      );
}

/// One kind of calling in the report.
class CallingReportKind {
  const CallingReportKind({
    required this.kind,
    this.listed = 0,
    this.called = 0,
    this.spoke = 0,
    this.pending = 0,
    this.unassigned = 0,
    this.talkSeconds = 0,
    this.amount = 0,
    this.people = const [],
  });

  final String kind;

  /// Customers on the list (bought / have their day / have an instalment pending).
  final int listed;
  final int called;
  final int spoke;
  final int pending;
  final int unassigned;
  final int talkSeconds;
  final double amount;
  final List<CallingReportPerson> people;

  factory CallingReportKind.fromJson(Map<String, dynamic> j) =>
      CallingReportKind(
        kind: '${j['kind']}',
        listed: _int(j['listed']),
        called: _int(j['called']),
        spoke: _int(j['spoke']),
        pending: _int(j['pending']),
        unassigned: _int(j['unassigned']),
        talkSeconds: _int(j['talk_seconds']),
        amount: _num(j['amount']),
        people: [
          for (final p in (j['people'] as List? ?? const []))
            CallingReportPerson.fromJson(_map(p)),
        ],
      );
}

class CallingReport {
  const CallingReport({
    required this.from,
    required this.to,
    this.kittyMonth,
    this.kinds = const [],
  });

  final String from;
  final String to;
  final String? kittyMonth;
  final List<CallingReportKind> kinds;

  factory CallingReport.fromJson(Map<String, dynamic> j) => CallingReport(
    from: '${j['from']}',
    to: '${j['to']}',
    kittyMonth: j['kitty_month'] as String?,
    kinds: [
      for (final k in (j['kinds'] as List? ?? const []))
        CallingReportKind.fromJson(_map(k)),
    ],
  );
}

class CallingApi {
  CallingApi(this._client);

  final ApiClient _client;

  /// `GET /v1/calling/summary`
  Future<CallingSummary> summary() async {
    final res = await _client.dio.get('/v1/calling/summary');
    return CallingSummary.fromJson(_map(res.data));
  }

  /// `GET /v1/calling/tasks?duty=&status=&user_id=&q=&page=`
  Future<CallingTasks> tasks({
    required String duty,
    String? status,
    String? userId,
    String? q,
    int page = 1,
  }) async {
    final res = await _client.dio.get(
      '/v1/calling/tasks',
      queryParameters: {
        'duty': duty,
        if (status != null && status != 'all') 'status': status,
        'user_id': ?userId,
        if (q != null && q.trim().isNotEmpty) 'q': q.trim(),
        'page': page,
      },
    );
    return CallingTasks.fromJson(_map(res.data));
  }

  /// `PATCH /v1/calling/tasks/:id` — record the result ([outcome] null clears it).
  Future<CallingTask> setOutcome(
    String id, {
    required String? outcome,
    String? note,
  }) async {
    final res = await _client.dio.patch(
      '/v1/calling/tasks/$id',
      data: {
        'outcome': outcome,
        'note': ?note,
      },
    );
    return CallingTask.fromJson(_map((res.data as Map)['task']));
  }

  /// `POST /v1/calling/tasks/assign` — owner/admin gives calls to somebody else.
  Future<int> assign({
    required List<String> taskIds,
    required String? userId,
  }) async {
    final res = await _client.dio.post(
      '/v1/calling/tasks/assign',
      data: {'task_ids': taskIds, 'user_id': userId},
    );
    return _int((res.data as Map)['moved']);
  }

  /// `GET /v1/calling/duties` — the roster (owner/admin).
  Future<List<CallingDutyUser>> duties() async {
    final res = await _client.dio.get('/v1/calling/duties');
    return [
      for (final u in ((res.data as Map)['data'] as List? ?? const []))
        CallingDutyUser.fromJson(_map(u)),
    ];
  }

  /// `PUT /v1/calling/duties/:userId` — the whole set of duties for one person.
  Future<void> setDuties(String userId, List<String> duties) async {
    await _client.dio.put(
      '/v1/calling/duties/$userId',
      data: {'duties': duties},
    );
  }

  /// `GET /v1/calling/report?from=&to=` — omit the dates for today.
  Future<CallingReport> report({String? from, String? to}) async {
    final res = await _client.dio.get(
      '/v1/calling/report',
      queryParameters: {'from': ?from, 'to': ?to},
    );
    return CallingReport.fromJson(_map(res.data));
  }

  /// The same report as a CSV file, one line per call.
  Future<Uint8List> reportCsv({String? from, String? to}) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/calling/report.csv',
      queryParameters: {'from': ?from, 'to': ?to},
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }
}
