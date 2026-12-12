import 'package:dio/dio.dart';

import 'api_client.dart';

class WaEmbeddedSignupCompletion {
  const WaEmbeddedSignupCompletion({
    required this.subscribed,
    required this.webhookOverridden,
    required this.registered,
    this.pinRequired = false,
    this.registrationError,
  });

  final bool subscribed;
  final bool webhookOverridden;
  final bool registered;

  /// Owner ask 22-Aug-2026 — Meta rejected a fresh two-step PIN on an already-registered
  /// number. The connection is kept; the admin enters the number's existing PIN afterwards.
  final bool pinRequired;
  final String? registrationError;

  bool get allSuccessful => subscribed && webhookOverridden && registered;

  factory WaEmbeddedSignupCompletion.fromJson(Map<String, dynamic> json) =>
      WaEmbeddedSignupCompletion(
        subscribed: json['subscribed'] == true,
        webhookOverridden: json['webhook_overridden'] == true,
        registered: json['registered'] == true,
        pinRequired: json['pin_required'] == true,
        registrationError: json['registration_error'] as String?,
      );
}

/// Outcome of the CRM's attempt to point an own-Cloud-API number's webhooks at this
/// tenant using the client's token (`PUT /v1/settings/whatsapp` → `webhook_setup`).
class WaWebhookSetup {
  const WaWebhookSetup({
    required this.attempted,
    required this.subscribed,
    required this.overridden,
    this.error,
  });

  final bool attempted;
  final bool subscribed;
  final bool overridden;
  final String? error;

  factory WaWebhookSetup.fromJson(Map<String, dynamic> json) => WaWebhookSetup(
    attempted: json['attempted'] == true,
    subscribed: json['subscribed'] == true,
    overridden: json['overridden'] == true,
    error: json['error'] as String?,
  );
}

/// Live facts Meta reports for a business phone number.
class WaCloudPhoneFacts {
  const WaCloudPhoneFacts({
    required this.phoneNumberId,
    this.displayPhoneNumber,
    this.verifiedName,
    this.qualityRating,
    this.status,
    this.codeVerificationStatus,
    this.nameStatus,
    this.platformType,
  });

  final String phoneNumberId;
  final String? displayPhoneNumber;
  final String? verifiedName;
  final String? qualityRating;
  final String? status;
  final String? codeVerificationStatus;
  final String? nameStatus;
  final String? platformType;

  /// Meta: a number must be CONNECTED to send and receive.
  bool get connected => (status ?? '').toUpperCase() == 'CONNECTED';

  factory WaCloudPhoneFacts.fromJson(Map<String, dynamic> json) =>
      WaCloudPhoneFacts(
        phoneNumberId: (json['phone_number_id'] ?? '').toString(),
        displayPhoneNumber: json['display_phone_number'] as String?,
        verifiedName: json['verified_name'] as String?,
        qualityRating: json['quality_rating'] as String?,
        status: json['status'] as String?,
        codeVerificationStatus: json['code_verification_status'] as String?,
        nameStatus: json['name_status'] as String?,
        platformType: json['platform_type'] as String?,
      );
}

/// The shared read-only report behind `POST /verify` (pre-save) and `GET /health`
/// (post-connect): phone facts, the token's app, WABA membership, and where the app's
/// webhooks currently point.
class WaCloudVerification {
  const WaCloudVerification({
    required this.phone,
    this.appId,
    this.appName,
    this.wabaPhoneMatch,
    this.appSubscribed = false,
    this.overrideCallbackUri,
    this.pointsToCrm = false,
  });

  final WaCloudPhoneFacts phone;
  final String? appId;
  final String? appName;

  /// null = Meta did not answer the WABA phone list (token cannot read the WABA).
  final bool? wabaPhoneMatch;
  final bool appSubscribed;
  final String? overrideCallbackUri;
  final bool pointsToCrm;

  factory WaCloudVerification.fromJson(Map<String, dynamic> json) {
    final app = (json['app'] as Map?)?.cast<String, dynamic>();
    final webhook = (json['webhook'] as Map?)?.cast<String, dynamic>() ?? const {};
    final match = json['waba_phone_match'];
    return WaCloudVerification(
      phone: WaCloudPhoneFacts.fromJson(
        (json['phone'] as Map?)?.cast<String, dynamic>() ?? const {},
      ),
      appId: app?['id']?.toString(),
      appName: app?['name'] as String?,
      wabaPhoneMatch: match is bool ? match : null,
      appSubscribed: webhook['app_subscribed'] == true,
      overrideCallbackUri: webhook['override_callback_uri'] as String?,
      pointsToCrm: webhook['points_to_crm'] == true,
    );
  }
}

/// `GET /v1/settings/whatsapp/health` — a Meta failure is data here, never an exception.
class WaConnectionHealth {
  const WaConnectionHealth({
    required this.ok,
    this.error,
    this.detail,
    this.checkedAt,
    this.verification,
  });

  final bool ok;
  final String? error;
  final String? detail;
  final String? checkedAt;
  final WaCloudVerification? verification;

  factory WaConnectionHealth.fromJson(Map<String, dynamic> json) =>
      WaConnectionHealth(
        ok: json['ok'] == true,
        error: json['error'] as String?,
        detail: json['detail'] as String?,
        checkedAt: json['checked_at'] as String?,
        verification: json['ok'] == true
            ? WaCloudVerification.fromJson(json)
            : null,
      );
}

/// The tenant's WhatsApp Cloud API connection state, as returned by `/v1/settings/whatsapp`.
/// The access token is NEVER returned — only [accessTokenSet] (whether one is stored).
class WaConnection {
  const WaConnection({
    required this.connected,
    required this.phoneNumberId,
    required this.wabaId,
    required this.accessTokenSet,
    required this.webhookConfigured,
    required this.webhookVerifyTokenSet,
    required this.appSecretSet,
    required this.webhookUrl,
    required this.notMigrated,
    required this.embeddedSignupConfigured,
    required this.embeddedSignupAppId,
    required this.embeddedSignupConfigId,
    required this.graphApiVersion,
    this.embeddedSignupCompletion,
    this.connectMode,
    this.registrationState,
    this.pinRequired = false,
    this.webhookState,
    this.webhookSetup,
  });

  /// True once a token + phone-number-id are stored and the active provider is Cloud API.
  final bool connected;
  final String? phoneNumberId;
  final String? wabaId;

  /// Whether an access token is stored (the token itself is never sent to the client).
  final bool accessTokenSet;
  final bool webhookConfigured;
  final bool webhookVerifyTokenSet;
  final bool appSecretSet;
  final String? webhookUrl;
  final bool embeddedSignupConfigured;
  final String? embeddedSignupAppId;
  final String? embeddedSignupConfigId;
  final String graphApiVersion;
  final WaEmbeddedSignupCompletion? embeddedSignupCompletion;

  /// `embedded_signup` (Meta popup) or `own_cloud_api` (client's existing Cloud API number).
  final String? connectMode;

  /// `registered` | `pin_required` — see [pinRequired].
  final String? registrationState;

  /// The number is connected but Meta still needs its existing two-step PIN before it can
  /// send; finished via [WhatsAppConnectApi.registerPhone].
  final bool pinRequired;

  /// `overridden` (webhooks already point at this tenant) | `manual` (the admin must set
  /// the CRM webhook URL + verify token in their Meta app).
  final String? webhookState;
  final WaWebhookSetup? webhookSetup;

  bool get isOwnCloudApi => connectMode == 'own_cloud_api';
  bool get webhookNeedsManualSetup => webhookState == 'manual';

  /// The comms backend table isn't migrated yet (owner must run migrate-comms-tables.sql +
  /// migrate-wa-cloud-api-creds.sql). The form is shown read-only with a notice in that case.
  final bool notMigrated;

  factory WaConnection.fromResponse(Map<String, dynamic> data) {
    final w = (data['whatsapp'] as Map?)?.cast<String, dynamic>() ?? const {};
    final completionJson = (data['embedded_signup'] as Map?)
        ?.cast<String, dynamic>();
    final webhookSetupJson = (data['webhook_setup'] as Map?)
        ?.cast<String, dynamic>();
    return WaConnection(
      connected: w['connected'] == true,
      phoneNumberId: w['phone_number_id'] as String?,
      wabaId: w['waba_id'] as String?,
      accessTokenSet: w['access_token_set'] == true,
      webhookConfigured: w['webhook_configured'] == true,
      webhookVerifyTokenSet: w['webhook_verify_token_set'] == true,
      appSecretSet: w['app_secret_set'] == true,
      webhookUrl: w['webhook_url'] as String?,
      notMigrated: data['not_migrated'] == true,
      embeddedSignupConfigured: w['embedded_signup_configured'] == true,
      embeddedSignupAppId: w['embedded_signup_app_id'] as String?,
      embeddedSignupConfigId: w['embedded_signup_config_id'] as String?,
      graphApiVersion: w['graph_api_version'] as String? ?? 'v26.0',
      embeddedSignupCompletion: completionJson == null
          ? null
          : WaEmbeddedSignupCompletion.fromJson(completionJson),
      connectMode: w['connect_mode'] as String?,
      registrationState: w['registration_state'] as String?,
      pinRequired: w['pin_required'] == true,
      webhookState: w['webhook_state'] as String?,
      webhookSetup: webhookSetupJson == null
          ? null
          : WaWebhookSetup.fromJson(webhookSetupJson),
    );
  }
}

/// Admin API for connecting the tenant's own WhatsApp Business number via Meta's Cloud API
/// directly (no BSP). Backed by `/v1/settings/whatsapp` (super_admin/admin only). The token is
/// encrypted server-side at rest; the GET only ever reports whether one is set.
class WhatsAppConnectApi {
  WhatsAppConnectApi(this._client);

  final ApiClient _client;

  /// `GET /v1/settings/whatsapp` — the current connection state (masked).
  Future<WaConnection> get() async {
    final res = await _client.dio.get('/v1/settings/whatsapp');
    return WaConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// `POST /v1/settings/whatsapp/verify` — dry-run a client's EXISTING Cloud API number
  /// before anything is saved: proves the token reads the phone, returns the verified
  /// name/number Meta knows, WABA membership, and where webhooks currently point.
  Future<WaCloudVerification> verify({
    required String phoneNumberId,
    required String wabaId,
    required String accessToken,
  }) async {
    final res = await _client.dio.post(
      '/v1/settings/whatsapp/verify',
      options: Options(receiveTimeout: const Duration(seconds: 30)),
      data: {
        'phone_number_id': phoneNumberId.trim(),
        'waba_id': wabaId.trim(),
        'access_token': accessToken.trim(),
      },
    );
    return WaCloudVerification.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  /// `PUT /v1/settings/whatsapp` — connect (or update) a client's own Cloud API number.
  /// With [autoWebhook] the backend uses the client's token to subscribe their app to the
  /// WABA and set the per-tenant webhook override; the result rides `webhookSetup`.
  Future<WaConnection> connect({
    required String phoneNumberId,
    required String wabaId,
    required String accessToken,
    required String webhookVerifyToken,
    required String appSecret,
    bool autoWebhook = true,
  }) async {
    final res = await _client.dio.put(
      '/v1/settings/whatsapp',
      options: Options(receiveTimeout: const Duration(seconds: 30)),
      data: {
        'phone_number_id': phoneNumberId.trim(),
        'waba_id': wabaId.trim(),
        'access_token': accessToken.trim(),
        'webhook_verify_token': webhookVerifyToken.trim(),
        'app_secret': appSecret.trim(),
        'auto_webhook': autoWebhook,
      },
    );
    return WaConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// `POST /v1/settings/whatsapp/embedded-signup/complete` - finalize self-serve
  /// Meta Embedded Signup after the browser popup returns the code + WABA/phone IDs.
  Future<WaConnection> completeEmbeddedSignup({
    required String code,
    required String phoneNumberId,
    required String wabaId,
    String? businessId,
    String? redirectUri,
  }) async {
    final res = await _client.dio.post(
      '/v1/settings/whatsapp/embedded-signup/complete',
      options: Options(receiveTimeout: const Duration(seconds: 30)),
      data: {
        'code': code.trim(),
        'phone_number_id': phoneNumberId.trim(),
        'waba_id': wabaId.trim(),
        if (businessId != null && businessId.trim().isNotEmpty)
          'business_id': businessId.trim(),
        if (redirectUri != null && redirectUri.trim().isNotEmpty)
          'redirect_uri': redirectUri.trim(),
      },
    );
    return WaConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// `POST /v1/settings/whatsapp/register` — finish a `pin_required` connection with the
  /// number's existing two-step PIN.
  Future<WaConnection> registerPhone({required String pin}) async {
    final res = await _client.dio.post(
      '/v1/settings/whatsapp/register',
      options: Options(receiveTimeout: const Duration(seconds: 30)),
      data: {'pin': pin.trim()},
    );
    return WaConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// `GET /v1/settings/whatsapp/health` — live Meta facts for the connected number.
  Future<WaConnectionHealth> health() async {
    final res = await _client.dio.get(
      '/v1/settings/whatsapp/health',
      options: Options(receiveTimeout: const Duration(seconds: 30)),
    );
    return WaConnectionHealth.fromJson(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  /// `DELETE /v1/settings/whatsapp` — disconnect (clears the stored creds).
  Future<WaConnection> disconnect() async {
    final res = await _client.dio.delete('/v1/settings/whatsapp');
    return WaConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }
}
