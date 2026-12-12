/// Home-screen dashboard payload from `GET /v1/dashboard` (§7.9 · Day 24).
class DashboardData {
  final Map<String, int> stageCounts; // lifecycle_stage → count
  final int newToday;
  final int newWeek;
  final int newMonth;
  final int tasksDueToday;
  final List<DashTask> tasks;
  final List<DashLead> recentLeads;
  final List<DashSource> sourceRoi;

  const DashboardData({
    required this.stageCounts,
    required this.newToday,
    required this.newWeek,
    required this.newMonth,
    required this.tasksDueToday,
    required this.tasks,
    required this.recentLeads,
    required this.sourceRoi,
  });

  factory DashboardData.fromJson(Map<String, dynamic> j) {
    final stages = <String, int>{};
    final sc = j['stage_counts'];
    if (sc is Map) {
      sc.forEach((k, v) => stages[k.toString()] = _int(v));
    }
    final nl = (j['new_leads'] as Map?) ?? const {};
    return DashboardData(
      stageCounts: stages,
      newToday: _int(nl['today']),
      newWeek: _int(nl['week']),
      newMonth: _int(nl['month']),
      tasksDueToday: _int(j['tasks_due_today']),
      tasks: ((j['tasks'] as List?) ?? const [])
          .map((e) => DashTask.fromJson(e as Map<String, dynamic>))
          .toList(),
      recentLeads: ((j['recent_leads'] as List?) ?? const [])
          .map((e) => DashLead.fromJson(e as Map<String, dynamic>))
          .toList(),
      sourceRoi: ((j['source_roi'] as List?) ?? const [])
          .map((e) => DashSource.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  static int _int(Object? v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? 0;
    return 0;
  }
}

class DashTask {
  final String id;
  final String title;
  final DateTime? dueAt;
  final String? customerName;
  const DashTask({
    required this.id,
    required this.title,
    this.dueAt,
    this.customerName,
  });
  factory DashTask.fromJson(Map<String, dynamic> j) => DashTask(
    id: (j['id'] ?? '').toString(),
    title: (j['title'] ?? '').toString(),
    dueAt: _date(j['due_at']),
    customerName: j['customer_name']?.toString(),
  );
}

class DashLead {
  final String id;
  final String name;
  final String stage;
  final DateTime? createdAt;
  const DashLead({
    required this.id,
    required this.name,
    required this.stage,
    this.createdAt,
  });
  factory DashLead.fromJson(Map<String, dynamic> j) => DashLead(
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    stage: (j['lifecycle_stage'] ?? 'lead').toString(),
    createdAt: _date(j['created_at']),
  );
}

class DashSource {
  final String source;
  final int count;
  const DashSource({required this.source, required this.count});
  factory DashSource.fromJson(Map<String, dynamic> j) => DashSource(
    source: (j['source'] ?? '').toString(),
    count: DashboardData._int(j['count']),
  );
}

DateTime? _date(Object? raw) {
  if (raw == null) return null;
  return DateTime.tryParse(raw.toString());
}
