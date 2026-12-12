import 'api_client.dart';

/// One inbound lead webhook (Day 118), as returned by `/v1/lead-webhooks`. The signing secret is
/// NEVER returned here — only [hasSecret] (whether one is set).
class LeadWebhook {
  const LeadWebhook({
    required this.id,
    required this.publicKey,
    required this.url,
    required this.name,
    required this.hasSecret,
    required this.requireSignature,
    required this.fieldMap,
    required this.isActive,
    required this.deliveryCount,
    this.lastReceivedAt,
    this.lawfulBasisAckAt,
    this.createdAt,
  });

  final String id;
  final String publicKey;
  final String url;
  final String name;
  final bool hasSecret;
  final bool requireSignature;
  final Map<String, String> fieldMap;
  final bool isActive;
  final int deliveryCount;
  final DateTime? lastReceivedAt;
  final DateTime? lawfulBasisAckAt;
  final DateTime? createdAt;

  factory LeadWebhook.fromJson(Map<String, dynamic> j) => LeadWebhook(
    id: (j['id'] ?? '').toString(),
    publicKey: (j['public_key'] ?? '').toString(),
    url: (j['url'] ?? '').toString(),
    name: (j['name'] ?? 'Incoming webhook').toString(),
    hasSecret: j['has_secret'] == true,
    requireSignature: j['require_signature'] == true,
    fieldMap: j['field_map'] is Map
        ? (j['field_map'] as Map).map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          )
        : const {},
    isActive: j['is_active'] != false,
    deliveryCount: (j['delivery_count'] as num?)?.toInt() ?? 0,
    lastReceivedAt: _date(j['last_received_at']),
    lawfulBasisAckAt: _date(j['lawful_basis_ack_at']),
    createdAt: _date(j['created_at']),
  );

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;
}

/// Create / rotate response — carries the plaintext signing secret shown EXACTLY ONCE.
class LeadWebhookSecret {
  const LeadWebhookSecret({required this.webhook, required this.signingSecret});
  final LeadWebhook webhook;
  final String signingSecret;
  factory LeadWebhookSecret.fromJson(Map<String, dynamic> j) =>
      LeadWebhookSecret(
        webhook: LeadWebhook.fromJson(
          (j['webhook'] as Map).cast<String, dynamic>(),
        ),
        signingSecret: (j['signing_secret'] ?? '').toString(),
      );
}

class LeadWebhookTestResult {
  const LeadWebhookTestResult({required this.status, this.customerId});
  final String status; // created · deduped · merged · suppressed
  final String? customerId;
  factory LeadWebhookTestResult.fromJson(Map<String, dynamic> j) =>
      LeadWebhookTestResult(
        status: (j['status'] ?? '').toString(),
        customerId: j['customer_id']?.toString(),
      );
}

/// Admin API for incoming lead webhooks (super_admin/admin only). Secrets are encrypted server-side;
/// the list never returns them.
class LeadWebhooksApi {
  LeadWebhooksApi(this._client);
  final ApiClient _client;

  Future<
    ({List<LeadWebhook> webhooks, bool notMigrated, bool encryptionConfigured})
  >
  list() async {
    final res = await _client.dio.get('/v1/lead-webhooks');
    final data = (res.data as Map).cast<String, dynamic>();
    final list = (data['webhooks'] as List? ?? const [])
        .whereType<Map>()
        .map((w) => LeadWebhook.fromJson(w.cast<String, dynamic>()))
        .toList();
    return (
      webhooks: list,
      notMigrated: data['not_migrated'] == true,
      encryptionConfigured: data['encryption_configured'] != false,
    );
  }

  Future<LeadWebhookSecret> create({String? name}) async {
    final res = await _client.dio.post(
      '/v1/lead-webhooks',
      data: {
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
        'lawful_basis_ack': true,
      },
    );
    return LeadWebhookSecret.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  Future<LeadWebhookSecret> rotate(String id) async {
    final res = await _client.dio.post('/v1/lead-webhooks/$id/rotate');
    return LeadWebhookSecret.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  Future<LeadWebhook> patch(
    String id, {
    String? name,
    bool? requireSignature,
    bool? isActive,
    Map<String, String>? fieldMap,
  }) async {
    final data = <String, dynamic>{};
    if (name != null) data['name'] = name.trim();
    if (requireSignature != null) data['require_signature'] = requireSignature;
    if (isActive != null) data['is_active'] = isActive;
    if (fieldMap != null) data['field_map'] = fieldMap;
    final res = await _client.dio.patch('/v1/lead-webhooks/$id', data: data);
    return LeadWebhook.fromJson(
      ((res.data as Map)['webhook'] as Map).cast<String, dynamic>(),
    );
  }

  Future<void> remove(String id) async {
    await _client.dio.delete('/v1/lead-webhooks/$id');
  }

  Future<LeadWebhookTestResult> sendTest(String id) async {
    final res = await _client.dio.post('/v1/lead-webhooks/$id/test');
    return LeadWebhookTestResult.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }
}
