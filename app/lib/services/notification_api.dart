import 'api_client.dart';
import '../models/notification_item.dart';

/// One page of `GET /v1/notifications` — {data,page,limit,total}, same shape as
/// CustomerPage / TaskPage.
class NotificationPage {
  const NotificationPage({
    required this.items,
    required this.page,
    required this.limit,
    required this.total,
  });
  final List<NotificationItem> items;
  final int page;
  final int limit;
  final int total;
  bool get hasMore => page * limit < total;
}

/// Typed wrapper over the (per-user) notification endpoints. The backend scopes
/// every row to the caller's user_id (RLS pins the tenant), so NO assignee/scope
/// params are sent — list + count are implicitly "mine". Methods are overridable
/// so tests can subclass-fake them.
class NotificationApi {
  NotificationApi(this._client);
  final ApiClient _client;

  /// `GET /v1/notifications?unread=&page=&limit=`. [unread]=true → only unread.
  Future<NotificationPage> list({
    bool? unread,
    int page = 1,
    int limit = 25,
  }) async {
    final res = await _client.dio.get(
      '/v1/notifications',
      queryParameters: {
        // serialized to 'true'/'false' to match backend z.enum(['true','false']).
        'unread': ?unread?.toString(),
        'page': page,
        'limit': limit,
      },
    );
    final data = res.data as Map<String, dynamic>;
    final raw = (data['data'] as List?) ?? const [];
    final items = raw
        .map((e) => NotificationItem.fromJson(e as Map<String, dynamic>))
        .toList();
    return NotificationPage(
      items: items,
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? items.length,
    );
  }

  /// `GET /v1/notifications/unread-count` → the badge number. Returns 0 on any
  /// shape we don't recognise (never throws a parse error into the badge).
  Future<int> unreadCount() async {
    final res = await _client.dio.get('/v1/notifications/unread-count');
    final data = res.data;
    if (data is Map && data['count'] is num)
      return (data['count'] as num).toInt();
    return 0;
  }

  /// `PATCH /v1/notifications/:id/read` — mark ONE read (idempotent server-side).
  Future<void> markRead(int id) async {
    await _client.dio.patch('/v1/notifications/$id/read');
  }

  /// `POST /v1/notifications/read-all` — mark every unread read in one call.
  Future<void> markAllRead() async {
    await _client.dio.post('/v1/notifications/read-all');
  }

  /// `POST /fcm/test-send` — send a push to the caller's OWN registered devices so a user
  /// can verify push works end-to-end (the in-app bell works regardless, so this is the only
  /// way to confirm the OS push pipeline + this device's registration). [noDevices] true ⇒
  /// the server found no active device token for this user — registration hasn't completed,
  /// the likeliest reason a user gets no push at all.
  Future<({int sent, int failed, bool noDevices})> sendTestPush() async {
    final res = await _client.dio.post('/fcm/test-send');
    final data = (res.data as Map?) ?? const {};
    final sent = (data['sent'] as num?)?.toInt() ?? 0;
    final failed = (data['failed'] as num?)?.toInt() ?? 0;
    // The backend includes a `note` ONLY when it found no active device token for this user —
    // that's the sole reliable "not registered" signal (sent==0 alone can also mean FCM rejected
    // a real, registered device, which is NOT a registration problem).
    final noDevices = data['note'] != null;
    return (sent: sent, failed: failed, noDevices: noDevices);
  }
}
