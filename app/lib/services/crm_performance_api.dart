import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'api_client.dart';

// ============================================================================
// CRM performance (21-Dec-2026, owner request) — the leaderboard, the daily report and one CRM
// user's dashboard. The server counts everything (`/v1/crm-performance`); these are its shapes.
//
// Owner/admin get everybody (`scope: all`); any other role gets only their own row and their own
// dashboard (`scope: mine`).
// ============================================================================

int _int(Object? v) => v is num ? v.toInt() : int.tryParse('$v') ?? 0;
double _num(Object? v) => v is num ? v.toDouble() : double.tryParse('$v') ?? 0;
Map<String, dynamic> _map(Object? v) =>
    v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};

/// One row of the month's leaderboard.
class LeaderRow {
  const LeaderRow({
    required this.agentId,
    required this.name,
    this.rank,
    this.empCode,
    this.branchName = '',
    this.bills = 0,
    this.incentiveAmount = 0,
    this.calls = 0,
    this.outgoing = 0,
    this.connectedCalls = 0,
    this.talkSeconds = 0,
    this.leadsConnected = 0,
    this.followupsDone = 0,
    this.followupsSet = 0,
    this.openLeads = 0,
    this.neverCalled = 0,
    this.notConnected = 0,
  });

  final String agentId;
  final String name;

  /// Null on a personal view — a rank would say how many people are above them.
  final int? rank;
  final String? empCode;
  final String branchName;
  final int bills;
  final double incentiveAmount;
  final int calls;
  final int outgoing;
  final int connectedCalls;
  final int talkSeconds;
  final int leadsConnected;
  final int followupsDone;
  final int followupsSet;

  /// The lead book as it stands now, whatever month is shown.
  final int openLeads;
  final int neverCalled;
  final int notConnected;

  int get unconnected => neverCalled + notConnected;

  factory LeaderRow.fromJson(Map<String, dynamic> j) => LeaderRow(
    agentId: '${j['agent_id']}',
    name: (j['name'] as String?) ?? '',
    rank: j['rank'] == null ? null : _int(j['rank']),
    empCode: j['emp_code'] as String?,
    branchName: (j['branch_name'] as String?) ?? '',
    bills: _int(j['bills']),
    incentiveAmount: _num(j['incentive_amount']),
    calls: _int(j['calls']),
    outgoing: _int(j['outgoing']),
    connectedCalls: _int(j['connected_calls']),
    talkSeconds: _int(j['talk_seconds']),
    leadsConnected: _int(j['leads_connected']),
    followupsDone: _int(j['followups_done']),
    followupsSet: _int(j['followups_set']),
    openLeads: _int(j['open_leads']),
    neverCalled: _int(j['never_called']),
    notConnected: _int(j['not_connected']),
  );
}

class Leaderboard {
  const Leaderboard({
    required this.month,
    this.mine = false,
    this.agents = const [],
  });

  final String month; // YYYY-MM
  final bool mine;
  final List<LeaderRow> agents;

  factory Leaderboard.fromJson(Map<String, dynamic> j) => Leaderboard(
    month: j['month'] as String,
    mine: j['scope'] == 'mine',
    agents: [
      for (final a in (j['agents'] as List? ?? const []))
        LeaderRow.fromJson(_map(a)),
    ],
  );
}

/// One CRM user's day in the daily report.
class DailyRow {
  const DailyRow({
    required this.agentId,
    required this.name,
    this.empCode,
    this.newLeads = 0,
    this.newLeadsCalled = 0,
    this.newLeadsConnected = 0,
    this.calls = 0,
    this.outgoing = 0,
    this.connectedCalls = 0,
    this.talkSeconds = 0,
    this.leadsCalled = 0,
    this.firstCallLeads = 0,
    this.followupCalls = 0,
    this.followupsDue = 0,
    this.followupsDueDone = 0,
    this.followupsOverdue = 0,
    this.openLeads = 0,
    this.neverCalled = 0,
    this.notConnected = 0,
  });

  final String agentId;
  final String name;
  final String? empCode;
  final int newLeads;
  final int newLeadsCalled;
  final int newLeadsConnected;
  final int calls;
  final int outgoing;
  final int connectedCalls;
  final int talkSeconds;
  final int leadsCalled;
  final int firstCallLeads;
  final int followupCalls;
  final int followupsDue;
  final int followupsDueDone;
  final int followupsOverdue;
  final int openLeads;
  final int neverCalled;
  final int notConnected;

  int get unconnected => neverCalled + notConnected;

  factory DailyRow.fromJson(Map<String, dynamic> j) => DailyRow(
    agentId: '${j['agent_id']}',
    name: (j['name'] as String?) ?? '',
    empCode: j['emp_code'] as String?,
    newLeads: _int(j['new_today']),
    newLeadsCalled: _int(j['new_today_called']),
    newLeadsConnected: _int(j['new_today_connected']),
    calls: _int(j['calls']),
    outgoing: _int(j['outgoing']),
    connectedCalls: _int(j['connected_calls']),
    talkSeconds: _int(j['talk_seconds']),
    leadsCalled: _int(j['leads_called']),
    firstCallLeads: _int(j['first_call_leads']),
    followupCalls: _int(j['followup_calls']),
    followupsDue: _int(j['followups_due']),
    followupsDueDone: _int(j['followups_due_done']),
    followupsOverdue: _int(j['followups_overdue']),
    openLeads: _int(j['open_leads']),
    neverCalled: _int(j['never_called']),
    notConnected: _int(j['not_connected']),
  );
}

class DailyReport {
  const DailyReport({
    required this.date,
    required this.today,
    this.mine = false,
    this.agents = const [],
  });

  final String date; // YYYY-MM-DD
  final String today; // the workspace's own "today"
  final bool mine;
  final List<DailyRow> agents;

  factory DailyReport.fromJson(Map<String, dynamic> j) => DailyReport(
    date: j['date'] as String,
    today: (j['today'] as String?) ?? (j['date'] as String),
    mine: j['scope'] == 'mine',
    agents: [
      for (final a in (j['agents'] as List? ?? const []))
        DailyRow.fromJson(_map(a)),
    ],
  );
}

/// One day of a person's phone work (the 7-day strip on the dashboard).
class PerfDay {
  const PerfDay({
    required this.day,
    this.calls = 0,
    this.connectedCalls = 0,
    this.talkSeconds = 0,
    this.leadsCalled = 0,
  });

  final String day; // YYYY-MM-DD
  final int calls;
  final int connectedCalls;
  final int talkSeconds;
  final int leadsCalled;

  factory PerfDay.fromJson(Map<String, dynamic> j) => PerfDay(
    day: j['day'] as String,
    calls: _int(j['calls']),
    connectedCalls: _int(j['connected_calls']),
    talkSeconds: _int(j['talk_seconds']),
    leadsCalled: _int(j['leads_called']),
  );
}

/// One CRM user's whole dashboard. Counts are kept as a plain map by the server's own names
/// (`book.never_called`, `day.followup_calls`, …) — read them with [book], [day], [month].
class CrmDashboard {
  const CrmDashboard({
    required this.date,
    required this.today,
    required this.agentId,
    required this.name,
    this.empCode,
    this.branchName = '',
    this.bookCounts = const {},
    this.dayCounts = const {},
    this.monthCounts = const {},
    this.series = const [],
  });

  final String date;
  final String today;
  final String agentId;
  final String name;
  final String? empCode;
  final String branchName;
  final Map<String, dynamic> bookCounts;
  final Map<String, dynamic> dayCounts;
  final Map<String, dynamic> monthCounts;
  final List<PerfDay> series;

  /// The lead book as it stands now.
  int book(String key) => _int(bookCounts[key]);

  /// The work of [date].
  int day(String key) => _int(dayCounts[key]);

  /// Month to date (the month of [date]).
  int month(String key) => _int(monthCounts[key]);
  double get monthIncentive => _num(monthCounts['incentive_amount']);
  String get monthKey =>
      (monthCounts['month'] as String?) ?? date.substring(0, 7);

  factory CrmDashboard.fromJson(Map<String, dynamic> j) {
    final u = _map(j['user']);
    return CrmDashboard(
      date: j['date'] as String,
      today: (j['today'] as String?) ?? (j['date'] as String),
      agentId: '${u['agent_id']}',
      name: (u['name'] as String?) ?? '',
      empCode: u['emp_code'] as String?,
      branchName: (u['branch_name'] as String?) ?? '',
      bookCounts: _map(j['book']),
      dayCounts: _map(j['day']),
      monthCounts: _map(j['month']),
      series: [
        for (final s in (j['series'] as List? ?? const []))
          PerfDay.fromJson(_map(s)),
      ],
    );
  }
}

class CrmPerformanceApi {
  CrmPerformanceApi(this._client);

  final ApiClient _client;

  /// `GET /v1/crm-performance?month=YYYY-MM` — omit [month] for the current one.
  Future<Leaderboard> leaderboard({String? month}) async {
    final res = await _client.dio.get(
      '/v1/crm-performance',
      queryParameters: {'month': ?month},
    );
    return Leaderboard.fromJson(_map(res.data));
  }

  /// `GET /v1/crm-performance/daily?date=YYYY-MM-DD` — omit [date] for today.
  Future<DailyReport> daily({String? date}) async {
    final res = await _client.dio.get(
      '/v1/crm-performance/daily',
      queryParameters: {'date': ?date},
    );
    return DailyReport.fromJson(_map(res.data));
  }

  /// The daily report as a CSV file (owner/admin).
  Future<Uint8List> dailyCsv({required String date}) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/crm-performance/daily',
      queryParameters: {'date': date, 'format': 'csv'},
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  /// `GET /v1/crm-performance/user/:id?date=` — [userId] `me` is the signed-in person.
  Future<CrmDashboard> dashboard(String userId, {String? date}) async {
    final res = await _client.dio.get(
      '/v1/crm-performance/user/$userId',
      queryParameters: {'date': ?date},
    );
    return CrmDashboard.fromJson(_map(res.data));
  }
}
