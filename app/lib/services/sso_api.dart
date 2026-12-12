import 'package:dio/dio.dart';

import '../core/env.dart';
import 'api_client.dart';

// Day 181 — SAML SSO. Admin config CRUD over /v1/sso-config (session), + a PUBLIC session-less exchange
// of the one-time code for tokens after the IdP round-trip (/auth/sso/exchange).

class SsoConfig {
  const SsoConfig({
    required this.enabled,
    this.idpEntityId,
    this.idpSsoUrl,
    this.idpX509Cert,
    required this.defaultRole,
    required this.jitCreate,
    required this.allowedDomains,
    this.attrEmail,
    this.attrName,
  });

  final bool enabled;
  final bool jitCreate;
  final String? idpEntityId;
  final String? idpSsoUrl;
  final String? idpX509Cert;
  final String? attrEmail;
  final String? attrName;
  final String defaultRole;
  final List<String> allowedDomains;

  factory SsoConfig.fromJson(Map<String, dynamic> j) => SsoConfig(
    enabled: j['enabled'] == true,
    idpEntityId: j['idp_entity_id']?.toString(),
    idpSsoUrl: j['idp_sso_url']?.toString(),
    idpX509Cert: j['idp_x509_cert']?.toString(),
    defaultRole: j['default_role']?.toString() ?? 'user',
    jitCreate: j['jit_create'] == true,
    allowedDomains: (j['allowed_domains'] as List? ?? const [])
        .map((e) => e.toString())
        .toList(),
    attrEmail: j['attr_email']?.toString(),
    attrName: j['attr_name']?.toString(),
  );
}

class SsoSpUrls {
  const SsoSpUrls({
    required this.loginUrl,
    required this.acsUrl,
    required this.metadataUrl,
    required this.entityId,
  });
  final String loginUrl;
  final String acsUrl;
  final String metadataUrl;
  final String entityId;
  factory SsoSpUrls.fromJson(Map<String, dynamic> j) => SsoSpUrls(
    loginUrl: j['login_url']?.toString() ?? '',
    acsUrl: j['acs_url']?.toString() ?? '',
    metadataUrl: j['metadata_url']?.toString() ?? '',
    entityId: j['entity_id']?.toString() ?? '',
  );
}

class SsoConfigResult {
  const SsoConfigResult({this.config, this.sp, required this.roles});
  final SsoConfig? config;
  final SsoSpUrls? sp;
  final List<String> roles;
}

class SsoApi {
  SsoApi(this._client);
  final ApiClient _client;

  Future<SsoConfigResult> getConfig() async {
    final res = await _client.dio.get('/v1/sso-config');
    final m = (res.data as Map).cast<String, dynamic>();
    return SsoConfigResult(
      config: m['config'] == null
          ? null
          : SsoConfig.fromJson((m['config'] as Map).cast<String, dynamic>()),
      sp: m['sp'] == null
          ? null
          : SsoSpUrls.fromJson((m['sp'] as Map).cast<String, dynamic>()),
      roles: (m['roles'] as List? ?? const [])
          .map((e) => e.toString())
          .toList(),
    );
  }

  Future<SsoConfig> updateConfig(Map<String, dynamic> patch) async {
    final res = await _client.dio.put('/v1/sso-config', data: patch);
    return SsoConfig.fromJson(
      ((res.data as Map)['config'] as Map).cast<String, dynamic>(),
    );
  }

  /// PUBLIC, session-less: swap the one-time code for the token pair after the IdP round-trip.
  static Future<Map<String, dynamic>> exchange(String code) async {
    final dio = Dio(BaseOptions(baseUrl: Env.apiBaseUrl));
    final res = await dio.post('/auth/sso/exchange', data: {'code': code});
    return (res.data as Map).cast<String, dynamic>();
  }

  /// The SP-initiated login URL for a workspace slug — the browser navigates here → the IdP.
  static String loginUrl(String slug) =>
      '${Env.apiBaseUrl}/auth/sso/$slug/login';
}
