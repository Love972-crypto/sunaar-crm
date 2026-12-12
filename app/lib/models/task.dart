/// A follow-up task on a customer, as returned inside `GET /v1/customers/:id`
/// (and created via `POST /v1/customers/:id/tasks`). Mirrors the backend tasks
/// row (the fields the client needs).
class Task {
  final String id;
  final String title;

  /// Task channel: call, meeting, WhatsApp, email, SMS, site visit, demo, or other.
  final String? type;
  final String status; // pending · in_progress · completed · cancelled
  final DateTime? dueAt;
  final DateTime? completedAt;
  final DateTime? createdAt;
  final String? customerId;
  final String? customerName;

  const Task({
    required this.id,
    required this.title,
    this.type,
    this.status = 'pending',
    this.dueAt,
    this.completedAt,
    this.createdAt,
    this.customerId,
    this.customerName,
  });

  bool get isDone => status == 'completed' || status == 'cancelled';

  factory Task.fromJson(Map<String, dynamic> j) {
    return Task(
      id: j['id'] as String,
      title: (j['title'] ?? '').toString(),
      type: j['type'] as String?,
      status: (j['status'] ?? 'pending').toString(),
      dueAt: _date(j['due_at']),
      completedAt: _date(j['completed_at']),
      createdAt: _date(j['created_at']),
      customerId: j['customer_id'] as String?,
      customerName: _optionalText(j['customer_name']),
    );
  }

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  static String? _optionalText(Object? raw) {
    final value = raw?.toString().trim() ?? '';
    return value.isEmpty ? null : value;
  }
}
