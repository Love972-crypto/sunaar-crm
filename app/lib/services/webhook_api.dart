import '../widgets/paged_list_view.dart';
import 'api_client.dart';

String _ymd(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

/// One outbound webhook subscription (Day 131), as returned by `/v1/webhook-subscriptions`.
/// The signing secret is NEVER returned here — only [hasSecret] (whether one is set).
class WebhookSubscription {
  const WebhookSubscription({
    required this.id,
    required this.name,
    required this.webhookUrl,
    required this.eventTypes,
    required this.isActive,
    required this.hasSecret,
    this.lastDeliveryAt,
    this.createdAt,
  });

  final String id;
  final String name;
  final String webhookUrl;
  final List<String> eventTypes;
  final bool isActive;
  final bool hasSecret;
  final DateTime? lastDeliveryAt;
  final DateTime? createdAt;

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  factory WebhookSubscription.fromJson(Map<String, dynamic> j) =>
      WebhookSubscription(
        id: (j['id'] ?? '').toString(),
        name: (j['name'] ?? 'Outbound webhook').toString(),
        webhookUrl: (j['webhook_url'] ?? '').toString(),
        eventTypes: (j['event_types'] as List? ?? const [])
            .map((e) => e.toString())
            .toList(),
        isActive: j['is_active'] != false,
        hasSecret: j['has_secret'] == true,
        lastDeliveryAt: _date(j['last_delivery_at']),
        createdAt: _date(j['created_at']),
      );
}

/// Create / rotate response — carries the plaintext signing secret shown EXACTLY ONCE.
class WebhookSubscriptionSecret {
  const WebhookSubscriptionSecret({
    required this.subscription,
    required this.signingSecret,
  });
  final WebhookSubscription subscription;
  final String signingSecret;
  factory WebhookSubscriptionSecret.fromJson(Map<String, dynamic> j) =>
      WebhookSubscriptionSecret(
        subscription: WebhookSubscription.fromJson(
          (j['subscription'] as Map).cast<String, dynamic>(),
        ),
        signingSecret: (j['signing_secret'] ?? '').toString(),
      );
}

/// One delivery attempt (Day 132/136), from `/v1/webhook-deliveries`. [requestBody] / [responseBody]
/// are populated only by the detail endpoint (`GET /v1/webhook-deliveries/:id`).
class WebhookDelivery {
  const WebhookDelivery({
    required this.id,
    required this.eventType,
    required this.status,
    required this.retryCount,
    this.eventId,
    this.responseStatus,
    this.lastError,
    this.nextAttemptAt,
    this.lastAttemptAt,
    this.deliveredAt,
    this.createdAt,
    this.requestBody,
    this.responseBody,
  });

  final String id;
  final String eventType;
  final String status; // pending | delivering | delivered | retry | dead
  final int retryCount;
  final String? eventId;
  final int? responseStatus;
  final String? lastError;
  final DateTime? nextAttemptAt;
  final DateTime? lastAttemptAt;
  final DateTime? deliveredAt;
  final DateTime? createdAt;
  final String? requestBody;
  final String? responseBody;

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  factory WebhookDelivery.fromJson(Map<String, dynamic> j) => WebhookDelivery(
    id: (j['id'] ?? '').toString(),
    eventType: (j['event_type'] ?? '').toString(),
    status: (j['status'] ?? '').toString(),
    retryCount: (j['retry_count'] as num?)?.toInt() ?? 0,
    eventId: j['event_id']?.toString(),
    responseStatus: (j['response_status'] as num?)?.toInt(),
    lastError: j['last_error']?.toString(),
    nextAttemptAt: _date(j['next_attempt_at']),
    lastAttemptAt: _date(j['last_attempt_at']),
    deliveredAt: _date(j['delivered_at']),
    createdAt: _date(j['created_at']),
    requestBody: j['request_body']?.toString(),
    responseBody: j['response_body']?.toString(),
  );
}

/// Admin API for outbound tenant webhooks (super_admin/admin only). Secrets are encrypted
/// server-side; the list never returns them.
class WebhookApi {
  WebhookApi(this._client);
  final ApiClient _client;

  // ── Subscriptions ──────────────────────────────────────────────────────────
  Future<
    ({
      List<WebhookSubscription> subscriptions,
      List<String> eventTypes,
      bool encryptionConfigured,
    })
  >
  listSubscriptions() async {
    final res = await _client.dio.get('/v1/webhook-subscriptions');
    final data = (res.data as Map).cast<String, dynamic>();
    final subs = (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((w) => WebhookSubscription.fromJson(w.cast<String, dynamic>()))
        .toList();
    return (
      subscriptions: subs,
      eventTypes: (data['event_types'] as List? ?? const [])
          .map((e) => e.toString())
          .toList(),
      encryptionConfigured: data['encryption_configured'] != false,
    );
  }

  Future<WebhookSubscriptionSecret> createSubscription({
    required String url,
    required List<String> eventTypes,
    String? name,
  }) async {
    final res = await _client.dio.post(
      '/v1/webhook-subscriptions',
      data: {
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        'webhook_url': url.trim(),
        'event_types': eventTypes,
      },
    );
    return WebhookSubscriptionSecret.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  Future<WebhookSubscription> patchSubscription(
    String id, {
    String? name,
    String? url,
    List<String>? eventTypes,
    bool? isActive,
  }) async {
    final data = <String, dynamic>{};
    if (name != null) data['name'] = name.trim();
    if (url != null) data['webhook_url'] = url.trim();
    if (eventTypes != null) data['event_types'] = eventTypes;
    if (isActive != null) data['is_active'] = isActive;
    final res = await _client.dio.patch(
      '/v1/webhook-subscriptions/$id',
      data: data,
    );
    return WebhookSubscription.fromJson(
      ((res.data as Map)['subscription'] as Map).cast<String, dynamic>(),
    );
  }

  Future<WebhookSubscriptionSecret> rotateSecret(String id) async {
    final res = await _client.dio.post('/v1/webhook-subscriptions/$id/rotate');
    return WebhookSubscriptionSecret.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  Future<void> removeSubscription(String id) async {
    await _client.dio.delete('/v1/webhook-subscriptions/$id');
  }

  Future<void> sendTest(String id) async {
    await _client.dio.post('/v1/webhook-subscriptions/$id/test');
  }

  // ── Deliveries ─────────────────────────────────────────────────────────────
  Future<({List<WebhookDelivery> deliveries, String? nextBefore})>
  listDeliveries({
    String? webhookId,
    String? status,
    String? eventType,
    String? httpStatus,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? errorState,
    String? before,
    int limit = 50,
  }) async {
    final res = await _client.dio.get(
      '/v1/webhook-deliveries',
      queryParameters: {
        if (webhookId != null && webhookId.isNotEmpty) 'webhook_id': webhookId,
        if (status != null && status.isNotEmpty) 'status': status,
        if (eventType != null && eventType.isNotEmpty) 'event_type': eventType,
        if (httpStatus != null && httpStatus.isNotEmpty)
          'http_status': httpStatus,
        if (createdFrom != null) 'created_from': _ymd(createdFrom),
        if (createdTo != null) 'created_to': _ymd(createdTo),
        if (errorState != null && errorState.isNotEmpty)
          'error_state': errorState,
        'before': ?before,
        'limit': limit,
      },
    );
    final data = (res.data as Map).cast<String, dynamic>();
    final list = (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((d) => WebhookDelivery.fromJson(d.cast<String, dynamic>()))
        .toList();
    return (deliveries: list, nextBefore: data['next_before']?.toString());
  }

  /// Exact server-paged delivery ledger used by the large-screen table.
  /// A missing/non-numeric total is a contract error, never a cue to invent a
  /// total from the current page length.
  Future<PagedResult<WebhookDelivery>> listDeliveriesPage({
    String? webhookId,
    String? status,
    String? eventType,
    String? httpStatus,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? errorState,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/webhook-deliveries',
      queryParameters: {
        if (webhookId != null && webhookId.isNotEmpty) 'webhook_id': webhookId,
        if (status != null && status.isNotEmpty) 'status': status,
        if (eventType != null && eventType.isNotEmpty) 'event_type': eventType,
        if (httpStatus != null && httpStatus.isNotEmpty)
          'http_status': httpStatus,
        if (createdFrom != null) 'created_from': _ymd(createdFrom),
        if (createdTo != null) 'created_to': _ymd(createdTo),
        if (errorState != null && errorState.isNotEmpty)
          'error_state': errorState,
        'page': page,
        'limit': limit,
      },
    );
    final data = (res.data as Map).cast<String, dynamic>();
    final rawTotal = data['total'];
    if (rawTotal is! num || rawTotal < 0) {
      throw StateError('unexpected_webhook_delivery_total');
    }
    final deliveries = (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((entry) => WebhookDelivery.fromJson(entry.cast<String, dynamic>()))
        .toList();
    return PagedResult<WebhookDelivery>(deliveries, rawTotal.toInt());
  }

  /// Authoritative delivery-event catalog. It includes operational test pings
  /// in addition to the domain-event catalog, so filter options are never
  /// inferred from the visible page/window.
  Future<List<String>> listDeliveryEventTypes() async {
    final res = await _client.dio.get('/v1/webhook-deliveries/filter-options');
    final data = (res.data as Map).cast<String, dynamic>();
    return (data['event_types'] as List? ?? const [])
        .map((entry) => entry.toString())
        .where((entry) => entry.isNotEmpty)
        .toList(growable: false);
  }

  Future<WebhookDelivery> getDelivery(String id) async {
    final res = await _client.dio.get('/v1/webhook-deliveries/$id');
    return WebhookDelivery.fromJson(
      ((res.data as Map)['delivery'] as Map).cast<String, dynamic>(),
    );
  }

  Future<void> replay(String id) async {
    await _client.dio.post('/v1/webhook-deliveries/$id/replay');
  }
}
