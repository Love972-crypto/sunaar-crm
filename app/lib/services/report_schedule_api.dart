import 'api_client.dart';

// ============================================================================
// Scheduled report email (Day 177) — admin CRUD over /v1/report-schedules. A schedule emails a CRM
// report (funnel / agent_productivity / sla_breach / source_performance) to chosen in-tenant
// recipients on a daily / weekly / monthly cadence; the backend reportScheduleSweeper sends it.
// ============================================================================

const reportScheduleKeys = [
  'funnel',
  'agent_productivity',
  'sla_breach',
  'source_performance',
];
const reportScheduleCadences = ['daily', 'weekly', 'monthly'];

/// Human label for a report_key (matches the report pages).
String reportKeyLabel(String key) {
  switch (key) {
    case 'funnel':
      return 'Funnel';
    case 'agent_productivity':
      return 'Agent productivity';
    case 'sla_breach':
      return 'SLA breach';
    case 'source_performance':
      return 'Source performance';
    default:
      return key;
  }
}

String cadenceLabel(String c) =>
    c.isEmpty ? c : '${c[0].toUpperCase()}${c.substring(1)}';

class ReportSchedule {
  const ReportSchedule({
    required this.id,
    required this.reportKey,
    required this.cadence,
    required this.recipientUserIds,
    required this.format,
    required this.isActive,
    required this.nextRunAt,
    required this.lastRunAt,
    required this.lastStatus,
  });

  final String id;
  final String reportKey;
  final String cadence;
  final List<String> recipientUserIds;
  final String format;
  final bool isActive;
  final DateTime? nextRunAt;
  final DateTime? lastRunAt;
  final String? lastStatus;

  factory ReportSchedule.fromJson(Map<String, dynamic> j) => ReportSchedule(
    id: (j['id'] ?? '').toString(),
    reportKey: (j['report_key'] ?? '').toString(),
    cadence: (j['cadence'] ?? '').toString(),
    recipientUserIds: (j['recipient_user_ids'] as List? ?? const [])
        .map((e) => e.toString())
        .toList(),
    format: (j['format'] ?? 'csv').toString(),
    isActive: j['is_active'] == true,
    nextRunAt: DateTime.tryParse(
      (j['next_run_at'] ?? '').toString(),
    )?.toLocal(),
    lastRunAt: DateTime.tryParse(
      (j['last_run_at'] ?? '').toString(),
    )?.toLocal(),
    lastStatus: j['last_status']?.toString(),
  );
}

class ReportScheduleApi {
  ReportScheduleApi(this._client);
  final ApiClient _client;

  Future<List<ReportSchedule>> list() async {
    final res = await _client.dio.get('/v1/report-schedules');
    return ((res.data as Map)['schedules'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => ReportSchedule.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  Future<ReportSchedule> create({
    required String reportKey,
    required String cadence,
    required List<String> recipientUserIds,
  }) async {
    final res = await _client.dio.post(
      '/v1/report-schedules',
      data: {
        'report_key': reportKey,
        'cadence': cadence,
        'recipient_user_ids': recipientUserIds,
      },
    );
    return ReportSchedule.fromJson(
      ((res.data as Map)['schedule'] as Map).cast<String, dynamic>(),
    );
  }

  Future<ReportSchedule> update(
    String id, {
    String? cadence,
    List<String>? recipientUserIds,
    bool? isActive,
  }) async {
    final res = await _client.dio.patch(
      '/v1/report-schedules/$id',
      data: {
        'cadence': ?cadence,
        'recipient_user_ids': ?recipientUserIds,
        'is_active': ?isActive,
      },
    );
    return ReportSchedule.fromJson(
      ((res.data as Map)['schedule'] as Map).cast<String, dynamic>(),
    );
  }

  Future<void> delete(String id) async {
    await _client.dio.delete('/v1/report-schedules/$id');
  }
}
