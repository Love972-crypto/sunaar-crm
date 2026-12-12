/// A single in-app notification row (`anvatrix.notifications`, db/schema.sql:212).
/// Written by the server sweepers: task reminders (`task.due_now`/`task.due_1h`,
/// deep_link `anvatrix://tasks/<id>`) and SLA breach (`customer.sla_breach`,
/// `anvatrix://customers/<id>`). The client only READS these. `id` is a BIGSERIAL
/// → an int, NOT a UUID string (the key divergence from Customer/Task).
class NotificationItem {
  final int id;
  final String eventType;
  final String title;
  final String? body;
  final String? deepLink;
  final Map<String, dynamic>? payload;
  final String priority; // 'MED' | 'HIGH' (open string; never an enum)
  final DateTime? readAt;
  final DateTime? createdAt;

  const NotificationItem({
    required this.id,
    required this.eventType,
    required this.title,
    this.body,
    this.deepLink,
    this.payload,
    this.priority = 'MED',
    this.readAt,
    this.createdAt,
  });

  bool get isRead => readAt != null;
  bool get isUnread => readAt == null;
  bool get isHigh => priority.toUpperCase() == 'HIGH';

  factory NotificationItem.fromJson(Map<String, dynamic> j) => NotificationItem(
        id: (j['id'] as num).toInt(), // BIGSERIAL → int (NOT `as String`)
        eventType: (j['event_type'] ?? '').toString(),
        title: (j['title'] ?? '').toString(),
        body: j['body'] as String?,
        deepLink: j['deep_link'] as String?,
        payload: j['payload'] is Map
            ? Map<String, dynamic>.from(j['payload'] as Map)
            : null,
        priority: (j['priority'] ?? 'MED').toString(),
        readAt: _date(j['read_at']),
        createdAt: _date(j['created_at']),
      );

  /// Copy with read_at stamped now — optimistic mark-read without a refetch.
  NotificationItem markedRead() => NotificationItem(
        id: id,
        eventType: eventType,
        title: title,
        body: body,
        deepLink: deepLink,
        payload: payload,
        priority: priority,
        readAt: readAt ?? DateTime.now(),
        createdAt: createdAt,
      );

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;
}
