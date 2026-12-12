import 'api_client.dart';

// ============================================================================
// Per-tenant security config (Day 183/184) — IP allowlist + session timeout, over /v1/security/config.
// Admin-only. The allowlist gates every authenticated request (backend tenantContext); the session
// timeout drives the refresh-token lifetime (sliding = idle logout).
// ============================================================================

class SecurityConfig {
  const SecurityConfig({
    required this.ipAllowlist,
    required this.sessionTimeoutMinutes,
    required this.currentIp,
  });

  final List<String> ipAllowlist;
  final int?
  sessionTimeoutMinutes; // null = no timeout (default 30-day session)
  final String?
  currentIp; // the admin's current IP (so the UI can warn before a lockout)

  factory SecurityConfig.fromJson(Map<String, dynamic> j) => SecurityConfig(
    ipAllowlist: (j['ip_allowlist'] as List? ?? const [])
        .map((e) => e.toString())
        .toList(),
    sessionTimeoutMinutes: j['session_timeout_minutes'] == null
        ? null
        : (j['session_timeout_minutes'] as num).toInt(),
    currentIp: j['current_ip']?.toString(),
  );
}

class SecurityApi {
  SecurityApi(this._client);
  final ApiClient _client;

  Future<SecurityConfig> getConfig() async {
    final res = await _client.dio.get('/v1/security/config');
    return SecurityConfig.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// The tenant's session timeout in minutes (null = none). Readable by ANY authenticated user — the
  /// idle-logout watcher needs it. Cheap; non-sensitive.
  Future<int?> sessionPolicy() async {
    final res = await _client.dio.get('/v1/security/session-policy');
    final v = (res.data as Map)['session_timeout_minutes'];
    return v == null ? null : (v as num).toInt();
  }

  /// Saves both fields. [sessionTimeoutMinutes] null = no timeout (sent explicitly as null).
  Future<SecurityConfig> updateConfig({
    required List<String> ipAllowlist,
    required int? sessionTimeoutMinutes,
  }) async {
    final res = await _client.dio.put(
      '/v1/security/config',
      data: {
        'ip_allowlist': ipAllowlist,
        'session_timeout_minutes': sessionTimeoutMinutes,
      },
    );
    return SecurityConfig.fromJson((res.data as Map).cast<String, dynamic>());
  }
}
