import 'package:dio/dio.dart';

import '../core/env.dart';
import 'api_client.dart';

// Day 179 — embed dashboards. Admin CRUD over /v1/embed-tokens (session) + a PUBLIC, session-less fetch
// of the rendered aggregate over /v1/embed/:token (the external iframe has no Anvatrix login).

class EmbedToken {
  const EmbedToken({
    required this.id,
    required this.reportKey,
    required this.token,
    this.label,
    required this.isActive,
    required this.allowedDomains,
    this.expiresAt,
    this.lastViewedAt,
    required this.viewCount,
    this.createdAt,
  });

  final String id;
  final String reportKey;
  final String token;
  final String? label;
  final bool isActive;
  final List<String> allowedDomains;
  final DateTime? expiresAt;
  final DateTime? lastViewedAt;
  final int viewCount;
  final DateTime? createdAt;

  factory EmbedToken.fromJson(Map<String, dynamic> j) => EmbedToken(
    id: j['id'].toString(),
    reportKey: j['report_key'].toString(),
    token: j['token'].toString(),
    label: j['label']?.toString(),
    isActive: j['is_active'] == true,
    allowedDomains: (j['allowed_domains'] as List? ?? const [])
        .map((e) => e.toString())
        .toList(),
    expiresAt: j['expires_at'] == null
        ? null
        : DateTime.tryParse(j['expires_at'].toString()),
    lastViewedAt: j['last_viewed_at'] == null
        ? null
        : DateTime.tryParse(j['last_viewed_at'].toString()),
    viewCount: (j['view_count'] as num?)?.toInt() ?? 0,
    createdAt: j['created_at'] == null
        ? null
        : DateTime.tryParse(j['created_at'].toString()),
  );
}

class EmbedPayload {
  const EmbedPayload({
    required this.reportKey,
    required this.title,
    required this.subtitle,
    required this.headers,
    required this.rows,
    this.footer,
    required this.poweredBy,
  });

  final String reportKey;
  final String title;
  final String subtitle;
  final List<String> headers;
  final List<List<String>> rows;
  final List<String>? footer;
  final String poweredBy;

  factory EmbedPayload.fromJson(Map<String, dynamic> j) => EmbedPayload(
    reportKey: j['report_key'].toString(),
    title: j['title']?.toString() ?? '',
    subtitle: j['subtitle']?.toString() ?? '',
    headers: (j['headers'] as List? ?? const [])
        .map((e) => e.toString())
        .toList(),
    rows: (j['rows'] as List? ?? const [])
        .map((r) => (r as List).map((e) => e.toString()).toList())
        .toList(),
    footer: j['footer'] == null
        ? null
        : (j['footer'] as List).map((e) => e.toString()).toList(),
    poweredBy: j['powered_by']?.toString() ?? 'Anvatrix',
  );
}

class EmbedApi {
  EmbedApi(this._client);
  final ApiClient _client;

  Future<List<EmbedToken>> list() async {
    final res = await _client.dio.get('/v1/embed-tokens');
    return ((res.data as Map)['tokens'] as List)
        .map((e) => EmbedToken.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<EmbedToken> mint({
    required String reportKey,
    String? label,
    List<String>? allowedDomains,
    DateTime? expiresAt,
  }) async {
    final res = await _client.dio.post(
      '/v1/embed-tokens',
      data: {
        'report_key': reportKey,
        if (label != null && label.trim().isNotEmpty) 'label': label.trim(),
        if (allowedDomains != null && allowedDomains.isNotEmpty)
          'allowed_domains': allowedDomains,
        if (expiresAt != null)
          'expires_at': expiresAt.toUtc().toIso8601String(),
      },
    );
    return EmbedToken.fromJson(
      ((res.data as Map)['token'] as Map).cast<String, dynamic>(),
    );
  }

  Future<EmbedToken> setActive(String id, bool active) async {
    final res = await _client.dio.patch(
      '/v1/embed-tokens/$id',
      data: {'is_active': active},
    );
    return EmbedToken.fromJson(
      ((res.data as Map)['token'] as Map).cast<String, dynamic>(),
    );
  }

  Future<void> remove(String id) async {
    await _client.dio.delete('/v1/embed-tokens/$id');
  }

  /// PUBLIC fetch — session-less (the external visitor has no login). Raw Dio so the app's auth
  /// interceptors never touch it. 404 / network error → throws (the page shows "unavailable").
  static Future<EmbedPayload> fetchPublic(String token) async {
    final dio = Dio(BaseOptions(baseUrl: Env.apiBaseUrl));
    final res = await dio.get('/v1/embed/$token');
    return EmbedPayload.fromJson((res.data as Map).cast<String, dynamic>());
  }
}
