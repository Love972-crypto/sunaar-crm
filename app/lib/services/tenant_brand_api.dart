import 'api_client.dart';

// ============================================================================
// White-label / branding (Day 186) — per-tenant brand color + custom domain,
// over /v1/white-label. Enterprise-plan-gated: writes return 403
// `plan_upgrade_required` for a non-enterprise tenant. The logo itself is set
// via the existing PATCH /v1/settings { logo_url } (SettingsApi.updateLogo);
// this service owns the brand COLOR + the custom-domain concierge wizard.
// ============================================================================

/// The DNS TXT record the tenant must publish to prove ownership of a custom
/// domain, echoed back from the server so the UI can render a copyable challenge.
class BrandDnsChallenge {
  const BrandDnsChallenge({
    required this.host,
    required this.type,
    required this.value,
  });

  final String host;
  final String type; // e.g. 'TXT'
  final String value;

  factory BrandDnsChallenge.fromJson(Map<String, dynamic> j) => BrandDnsChallenge(
        host: j['host']?.toString() ?? '',
        type: j['type']?.toString() ?? 'TXT',
        value: j['value']?.toString() ?? '',
      );
}

/// The full white-label state for the current tenant.
class WhiteLabelConfig {
  const WhiteLabelConfig({
    this.brandColor,
    this.logoUrl,
    this.customDomain,
    this.domainStatus,
    this.domainVerifyToken,
    required this.plan,
    required this.entitled,
    this.dnsChallenge,
  });

  /// Primary brand color as `#RRGGBB`, or null → default Anvatrix indigo.
  final String? brandColor;

  /// Tenant logo (R2 public URL) or null.
  final String? logoUrl;

  /// The custom domain the tenant wants (e.g. `crm.acme.com`), or null.
  final String? customDomain;

  /// none | pending | pending_activation | active (or null when no domain set).
  final String? domainStatus;

  /// The verification token embedded in the DNS challenge value.
  final String? domainVerifyToken;

  /// The tenant's plan slug (e.g. `enterprise`).
  final String plan;

  /// True when the plan entitles white-label (writes will succeed). False → the
  /// UI shows the upgrade affordance + disabled controls.
  final bool entitled;

  /// The DNS TXT challenge to publish (present when a domain is set but not yet
  /// verified), else null.
  final BrandDnsChallenge? dnsChallenge;

  factory WhiteLabelConfig.fromJson(Map<String, dynamic> j) {
    final c = (j['config'] as Map?)?.cast<String, dynamic>() ?? const {};
    final dns = j['dns_challenge'];
    return WhiteLabelConfig(
      brandColor: c['brand_color']?.toString(),
      logoUrl: c['logo_url']?.toString(),
      customDomain: c['custom_domain']?.toString(),
      domainStatus: c['domain_status']?.toString(),
      domainVerifyToken: c['domain_verify_token']?.toString(),
      plan: j['plan']?.toString() ?? '',
      entitled: j['entitled'] == true,
      dnsChallenge: (dns is Map)
          ? BrandDnsChallenge.fromJson(dns.cast<String, dynamic>())
          : null,
    );
  }
}

class TenantBrandApi {
  TenantBrandApi(this._client);
  final ApiClient _client;

  /// `GET /v1/white-label` — the tenant's brand color, logo, custom domain +
  /// status, plan, entitlement, and (if any) the pending DNS challenge.
  Future<WhiteLabelConfig> getConfig() async {
    final res = await _client.dio.get('/v1/white-label');
    return WhiteLabelConfig.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// `PUT /v1/white-label/brand` — set (or CLEAR with null) the primary brand
  /// color. [brandColor] must be `#RRGGBB` or null.
  Future<WhiteLabelConfig> setBrandColor(String? brandColor) async {
    final res = await _client.dio.put(
      '/v1/white-label/brand',
      data: {'brand_color': brandColor},
    );
    return WhiteLabelConfig.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// `POST /v1/white-label/domain` — register the custom domain to verify. The
  /// response carries the DNS challenge to publish.
  Future<WhiteLabelConfig> setDomain(String customDomain) async {
    final res = await _client.dio.post(
      '/v1/white-label/domain',
      data: {'custom_domain': customDomain},
    );
    return WhiteLabelConfig.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// `POST /v1/white-label/domain/verify` — ask the server to re-check the DNS
  /// challenge; the returned status advances on success.
  Future<WhiteLabelConfig> verifyDomain() async {
    final res = await _client.dio.post('/v1/white-label/domain/verify');
    return WhiteLabelConfig.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// `DELETE /v1/white-label/domain` — remove the custom domain.
  Future<WhiteLabelConfig> removeDomain() async {
    final res = await _client.dio.delete('/v1/white-label/domain');
    return WhiteLabelConfig.fromJson((res.data as Map).cast<String, dynamic>());
  }
}
