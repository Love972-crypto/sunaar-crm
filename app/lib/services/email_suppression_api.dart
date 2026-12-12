import 'api_client.dart';

/// One suppressed email address belonging to THIS tenant — a contact/user whose mail Resend stopped
/// delivering (a hard bounce → ALL mail blocked; a spam complaint → marketing blocked). Day 106 (T5).
class EmailSuppression {
  EmailSuppression({
    required this.email,
    required this.kind,
    this.reason,
    this.suppressedAt,
    this.lastEventAt,
  });

  final String email;
  final String kind; // 'hard_bounce' | 'complaint'
  final String? reason;
  final DateTime? suppressedAt;
  final DateTime? lastEventAt;

  /// A dead address (every send bounces) — blocks all mail incl. OTP/invoice. A 'complaint' instead
  /// only blocks marketing, so the customer still gets security/billing email.
  bool get isHardBounce => kind == 'hard_bounce';

  factory EmailSuppression.fromJson(Map<String, dynamic> j) => EmailSuppression(
    email: (j['email'] ?? '').toString(),
    kind: (j['kind'] ?? '').toString(),
    reason: j['reason'] as String?,
    suppressedAt: _dt(j['suppressed_at']),
    lastEventAt: _dt(j['last_event_at']),
  );

  static DateTime? _dt(dynamic v) =>
      v == null ? null : DateTime.tryParse(v.toString())?.toLocal();
}

/// Typed wrapper over the tenant-admin email-suppression endpoints (Day 106 · T5). Lists the
/// tenant's OWN bounced/complained contact addresses and un-blocks one. The backend scopes both
/// calls to the caller's own contacts, so this never exposes another tenant's addresses.
class EmailSuppressionApi {
  EmailSuppressionApi(this._client);
  final ApiClient _client;

  /// `GET /v1/email-suppression` — this tenant's suppressed contact/user addresses.
  Future<List<EmailSuppression>> list() async {
    final res = await _client.dio.get('/v1/email-suppression');
    final raw =
        (res.data as Map<String, dynamic>)['suppressions'] as List<dynamic>? ??
        const <dynamic>[];
    return raw
        .whereType<Map<String, dynamic>>()
        .map(EmailSuppression.fromJson)
        .toList();
  }

  /// `DELETE /v1/email-suppression/:email` — un-block (restore) one address so mail resumes.
  Future<void> remove(String email) async {
    await _client.dio.delete(
      '/v1/email-suppression/${Uri.encodeComponent(email)}',
    );
  }
}
