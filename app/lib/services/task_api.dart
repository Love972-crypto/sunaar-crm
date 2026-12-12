import 'api_client.dart';
import '../models/task.dart';

class TaskLeadOption {
  const TaskLeadOption({required this.id, required this.name});

  final String id;
  final String name;

  factory TaskLeadOption.fromJson(Map<String, dynamic> json) => TaskLeadOption(
    id: '${json['id'] ?? ''}',
    name: '${json['name'] ?? ''}'.trim(),
  );
}

/// One page of `GET /v1/tasks` — rows + paging meta `{data, page, limit, total}`.
class TaskPage {
  const TaskPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
    this.leadOptions = const [],
  });

  final List<Task> items;
  final int page;
  final int limit;
  final int total;
  final List<TaskLeadOption> leadOptions;

  bool get hasMore => page * limit < total;
}

/// Typed wrapper over the task endpoints (src/routes/tasks.js). All I/O flows
/// through [ApiClient], so the bearer-token + 401→refresh interceptor applies.
class TaskApi {
  TaskApi(this._client);

  final ApiClient _client;

  /// `GET /v1/tasks` with exact server-side search/filter/count scope.
  /// [due] is one of: today · overdue · upcoming · week.
  Future<TaskPage> list({
    String? assignedTo,
    String? status,
    String? due,
    String? query,
    String? type,
    DateTime? dueFrom,
    DateTime? dueTo,
    String? customerId,
    int page = 1,
    int limit = 50,
  }) async {
    final res = await _client.dio.get(
      '/v1/tasks',
      queryParameters: {
        'assigned_to': ?assignedTo,
        'status': ?status,
        'due': ?due,
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        'type': ?type,
        if (dueFrom != null) 'due_from': _ymd(dueFrom),
        if (dueTo != null) 'due_to': _ymd(dueTo),
        'customer_id': ?customerId,
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final rawOptions = data['filter_options'];
    final rawLeads = rawOptions is Map
        ? (rawOptions['leads'] as List? ?? const [])
        : const [];
    final items = raw
        .map((e) => Task.fromJson(e as Map<String, dynamic>))
        .toList();
    return TaskPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
      leadOptions: rawLeads
          .whereType<Map>()
          .map((e) => TaskLeadOption.fromJson(Map<String, dynamic>.from(e)))
          .where((e) => e.id.isNotEmpty && e.name.isNotEmpty)
          .toList(growable: false),
    );
  }

  /// `PATCH /v1/tasks/:id` — set the status (e.g. mark complete / reopen).
  Future<Task> setStatus(String id, String status) async {
    final res = await _client.dio.patch(
      '/v1/tasks/$id',
      data: {'status': status},
    );
    final data = res.data as Map<String, dynamic>;
    return Task.fromJson(data['task'] as Map<String, dynamic>);
  }
}

String _ymd(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';
