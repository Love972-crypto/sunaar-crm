import 'api_client.dart';

/// Parental-consent status for a lead (DPDP §9 — Day 143). `required` is true only for
/// edu-tech workspaces; `verified` flips once a guardian completes the email OTP.
class ParentalConsentStatus {
  const ParentalConsentStatus({
    required this.required,
    required this.verified,
    this.guardianName,
    this.guardianEmail,
    this.verifiedAt,
  });

  final bool required;
  final bool verified;
  final String? guardianName;
  final String? guardianEmail;
  final String? verifiedAt;

  factory ParentalConsentStatus.fromJson(Map<String, dynamic> j) {
    return ParentalConsentStatus(
      required: j['required'] == true,
      verified: j['verified'] == true,
      guardianName: (j['guardian_name'] as String?)?.trim(),
      guardianEmail: (j['guardian_email'] as String?)?.trim(),
      verifiedAt: j['parental_consent_verified_at'] as String?,
    );
  }
}

/// Typed wrapper over `/v1/dpdp/parental-consent/:customerId` (Day 143). The verification
/// channel is an email OTP to the guardian (no SMS in this product).
class ParentalConsentApi {
  ParentalConsentApi(this._client);
  final ApiClient _client;

  /// `GET /v1/dpdp/parental-consent/:id` — current status for a lead.
  Future<ParentalConsentStatus> status(String customerId) async {
    final res = await _client.dio.get('/v1/dpdp/parental-consent/$customerId');
    return ParentalConsentStatus.fromJson(
      (res.data as Map<String, dynamic>)['parental_consent']
          as Map<String, dynamic>,
    );
  }

  /// `POST /v1/dpdp/parental-consent/:id/send` — record the guardian + email them a 6-digit code.
  Future<void> sendCode(
    String customerId, {
    required String guardianName,
    required String guardianEmail,
  }) async {
    await _client.dio.post(
      '/v1/dpdp/parental-consent/$customerId/send',
      data: {
        'guardian_name': guardianName.trim(),
        'guardian_email': guardianEmail.trim(),
      },
    );
  }

  /// `POST /v1/dpdp/parental-consent/:id/verify` — verify the guardian's code → stamps consent.
  Future<ParentalConsentStatus> verify(String customerId, String code) async {
    await _client.dio.post(
      '/v1/dpdp/parental-consent/$customerId/verify',
      data: {'code': code.trim()},
    );
    // The verify response carries the timestamp; re-fetch the full status for the UI.
    return status(customerId);
  }
}
