import 'package:flutter/foundation.dart';

/// Day 101 — typed shape of `GET /v1/calls/report/summary`: pre-rolled call analytics
/// for the manager/owner Call report page (KPIs + branch / agent / day / number rollups).
/// All counting happens server-side over the chosen IST date window, so the page renders
/// the CEO view instantly instead of paging every call and tallying client-side.

/// One block of call counters — reused for the overall totals and for each branch / agent.
@immutable
class CallStats {
  const CallStats({
    required this.total,
    required this.incoming,
    required this.outgoing,
    required this.missed,
    required this.blocked,
    required this.connected,
    required this.talkSeconds,
    required this.eligible,
    required this.recorded,
  });

  /// Owner rules (2026-07-22): exactly four buckets, NO "Other" —
  /// `total == incoming + outgoing + missed + blocked` by server construction.
  /// A missed-LIKE call (missed / rejected / voicemail) RESOLVED by a same-day
  /// callback or answered re-call vanishes from the report entirely (its
  /// connected callback/incoming row is the counted one); unresolved ones count
  /// under [missed]. [blocked] is its own always-counted bucket.
  final int total;
  final int incoming;
  final int outgoing;

  /// Unresolved missed-like calls (missed / rejected / voicemail with no
  /// same-day connected callback or re-call) — the ones still owed a callback.
  final int missed;

  /// Blocked-number calls — always counted, callback or not (0 from servers
  /// predating the 2026-07-22 payload).
  final int blocked;

  /// Calls that actually connected: incoming/outgoing with duration > 0. OEM
  /// "ring time" on missed/rejected rows never counts here.
  final int connected;

  /// Total talk time across the window, in seconds.
  final int talkSeconds;

  /// Connected in/out calls a recording could exist for (≥3s) — the coverage denominator.
  final int eligible;

  /// Eligible calls that have an active recording — the coverage numerator.
  final int recorded;

  /// 0–1 share of calls that connected. 0 when there were no calls.
  double get connectedRate => total == 0 ? 0 : connected / total;

  /// 0–1 share of eligible calls that were recorded. 0 when nothing was eligible.
  double get recordingRate => eligible == 0 ? 0 : recorded / eligible;

  /// Mean duration of a CONNECTED call, in seconds (0 when none connected).
  int get avgConnectedSeconds =>
      connected == 0 ? 0 : (talkSeconds / connected).round();

  static int _int(Object? v) => (v as num?)?.toInt() ?? 0;

  factory CallStats.fromJson(Map<String, dynamic> j) => CallStats(
    total: _int(j['total']),
    incoming: _int(j['incoming']),
    outgoing: _int(j['outgoing']),
    missed: _int(j['missed']),
    blocked: _int(j['blocked']),
    connected: _int(j['connected']),
    talkSeconds: _int(j['talk_seconds']),
    eligible: _int(j['eligible']),
    recorded: _int(j['recorded']),
  );

  static const CallStats zero = CallStats(
    total: 0,
    incoming: 0,
    outgoing: 0,
    missed: 0,
    blocked: 0,
    connected: 0,
    talkSeconds: 0,
    eligible: 0,
    recorded: 0,
  );
}

/// One agent's call activity (employee-wise breakdown), with their branch for context.
@immutable
class AgentCallSummary {
  const AgentCallSummary({
    required this.agentId,
    required this.agentName,
    required this.stats,
    this.agentEmpCode,
    this.branchId,
    this.branchName,
  });

  final String agentId;
  final String agentName;

  /// Employee identity — the agent's stable employee code
  /// (e.g. `EMP-0421`), when assigned. Null when absent (older servers / no code).
  final String? agentEmpCode;

  final String? branchId;
  final String? branchName;
  final CallStats stats;

  factory AgentCallSummary.fromJson(Map<String, dynamic> j) => AgentCallSummary(
    agentId: j['agent_id']?.toString() ?? '',
    agentName: j['agent_name']?.toString() ?? 'Unknown agent',
    agentEmpCode: (j['agent_emp_code']?.toString().trim().isNotEmpty ?? false)
        ? j['agent_emp_code'].toString()
        : null,
    branchId: j['branch_id']?.toString(),
    branchName: (j['branch_name']?.toString().trim().isNotEmpty ?? false)
        ? j['branch_name'].toString()
        : null,
    stats: CallStats.fromJson(j),
  );
}

/// One branch's call activity (branch / company-wise breakdown).
@immutable
class BranchCallSummary {
  const BranchCallSummary({
    required this.branchName,
    required this.stats,
    this.branchId,
  });

  final String? branchId;
  final String branchName;
  final CallStats stats;

  factory BranchCallSummary.fromJson(Map<String, dynamic> j) =>
      BranchCallSummary(
        branchId: j['branch_id']?.toString(),
        branchName: j['branch_name']?.toString() ?? 'No branch',
        stats: CallStats.fromJson(j),
      );
}

/// One IST day's call counts — the per-day trend series.
@immutable
class DayCallSummary {
  const DayCallSummary({
    required this.day,
    required this.total,
    required this.incoming,
    required this.outgoing,
    required this.missed,
    required this.blocked,
  });

  final DateTime day;
  final int total;
  final int incoming;
  final int outgoing;
  final int missed;
  final int blocked;

  factory DayCallSummary.fromJson(Map<String, dynamic> j) => DayCallSummary(
    day:
        DateTime.tryParse(j['day']?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    total: (j['total'] as num?)?.toInt() ?? 0,
    incoming: (j['incoming'] as num?)?.toInt() ?? 0,
    outgoing: (j['outgoing'] as num?)?.toInt() ?? 0,
    missed: (j['missed'] as num?)?.toInt() ?? 0,
    blocked: (j['blocked'] as num?)?.toInt() ?? 0,
  );
}

/// One contact/number's call activity (the "most active numbers" view).
@immutable
class CustomerCallSummary {
  const CustomerCallSummary({
    required this.customerName,
    required this.total,
    required this.incoming,
    required this.outgoing,
    required this.missed,
    required this.blocked,
    required this.talkSeconds,
    this.customerId,
    this.phone,
    this.lastAt,
  });

  final String? customerId;
  final String customerName;
  final String? phone;
  final int total;
  final int incoming;
  final int outgoing;
  final int missed;
  final int blocked;
  final int talkSeconds;
  final DateTime? lastAt;

  factory CustomerCallSummary.fromJson(Map<String, dynamic> j) =>
      CustomerCallSummary(
        customerId: j['customer_id']?.toString(),
        customerName: j['customer_name']?.toString() ?? 'Unknown',
        phone: (j['phone']?.toString().trim().isNotEmpty ?? false)
            ? j['phone'].toString()
            : null,
        total: (j['total'] as num?)?.toInt() ?? 0,
        incoming: (j['incoming'] as num?)?.toInt() ?? 0,
        outgoing: (j['outgoing'] as num?)?.toInt() ?? 0,
        missed: (j['missed'] as num?)?.toInt() ?? 0,
        blocked: (j['blocked'] as num?)?.toInt() ?? 0,
        talkSeconds: (j['talk_seconds'] as num?)?.toInt() ?? 0,
        lastAt: j['last_at'] != null
            ? DateTime.tryParse(j['last_at'].toString())?.toLocal()
            : null,
      );
}

/// The full report-summary payload.
@immutable
class CallReportSummary {
  const CallReportSummary({
    required this.from,
    required this.to,
    required this.recordingsReady,
    required this.totals,
    required this.byBranch,
    required this.byAgent,
    required this.byDay,
    required this.topCustomers,
  });

  /// Inclusive IST window the counts cover (date-only).
  final DateTime from;
  final DateTime to;

  /// False before the call-recordings migration — the recording-coverage KPI is then N/A.
  final bool recordingsReady;

  final CallStats totals;
  final List<BranchCallSummary> byBranch;
  final List<AgentCallSummary> byAgent;
  final List<DayCallSummary> byDay;
  final List<CustomerCallSummary> topCustomers;

  bool get isEmpty => totals.total == 0;

  factory CallReportSummary.fromJson(Map<String, dynamic> j) {
    final range = j['range'] as Map<String, dynamic>?;
    List<T> list<T>(String key, T Function(Map<String, dynamic>) f) =>
        ((j[key] as List?) ?? const [])
            .map((e) => f(e as Map<String, dynamic>))
            .toList();
    return CallReportSummary(
      from:
          DateTime.tryParse(range?['from']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      to:
          DateTime.tryParse(range?['to']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
      recordingsReady: j['recordings_ready'] == true,
      totals: j['totals'] is Map<String, dynamic>
          ? CallStats.fromJson(j['totals'] as Map<String, dynamic>)
          : CallStats.zero,
      byBranch: list('by_branch', BranchCallSummary.fromJson),
      byAgent: list('by_agent', AgentCallSummary.fromJson),
      byDay: list('by_day', DayCallSummary.fromJson),
      topCustomers: list('top_customers', CustomerCallSummary.fromJson),
    );
  }
}
