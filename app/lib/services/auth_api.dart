import 'api_client.dart';
import '../models/user.dart';

/// A fully-hydrated session returned by the auth endpoints
/// (`POST /auth/login`, `POST /auth/refresh`). Mirrors the backend payload
/// shape from src/routes/auth.js: {access_token, refresh_token,
/// refresh_expires_at, user}.
class AuthSession {
  final AppUser user;
  final String accessToken;
  final String refreshToken;
  final DateTime? refreshExpiresAt;

  const AuthSession({
    required this.user,
    required this.accessToken,
    required this.refreshToken,
    this.refreshExpiresAt,
  });

  factory AuthSession.fromJson(Map<String, dynamic> json) {
    return AuthSession(
      user: AppUser.fromJson(json['user'] as Map<String, dynamic>),
      accessToken: json['access_token'] as String,
      refreshToken: json['refresh_token'] as String,
      refreshExpiresAt: _parseDate(json['refresh_expires_at']),
    );
  }

  static DateTime? _parseDate(Object? raw) {
    if (raw is String && raw.isNotEmpty) return DateTime.tryParse(raw);
    return null;
  }
}

/// Thin wrapper over the auth endpoints. All network I/O flows through
/// [ApiClient] so the bearer-token + 401→refresh interceptor applies uniformly.
///
/// Note: auth is mounted UNVERSIONED on the backend (`/auth/...`, not
/// `/v1/auth/...`) — see src/server.js. So we pass full paths here.
class AuthApi {
  AuthApi(this._client);

  final ApiClient _client;

  /// `POST /auth/login` → a full session. Throws `DioException` on failure;
  /// the caller decides how to surface it (sign-in is wired up Day 14).
  Future<AuthSession> login({
    required String email,
    required String password,
  }) async {
    final res = await _client.dio.post(
      '/auth/login',
      data: {'email': email, 'password': password},
    );
    return AuthSession.fromJson(res.data as Map<String, dynamic>);
  }

  /// `POST /auth/forgot-password` — email a password-reset link to [email].
  /// The backend ALWAYS responds 200 (anti-enumeration: it never reveals whether
  /// the address has an account), so the UI shows the same generic "check your
  /// email" confirmation regardless. Throws `DioException` only on transport /
  /// 400 (malformed email) / 429 (rate-limited via the sensitive limiter).
  Future<void> forgotPassword({required String email}) async {
    await _client.dio.post('/auth/forgot-password', data: {'email': email});
  }

  /// `GET /auth/me` → the current user (access token injected by interceptor).
  Future<AppUser> me() async {
    final res = await _client.dio.get('/auth/me');
    final data = res.data as Map<String, dynamic>;
    return AppUser.fromJson(data['user'] as Map<String, dynamic>);
  }

  /// `POST /auth/logout` → revoke the refresh token server-side.
  Future<void> logout(String refreshToken) async {
    await _client.dio.post(
      '/auth/logout',
      data: {'refresh_token': refreshToken},
    );
  }

  /// `POST /auth/otp/send` — email a 6-digit verification code to [email]
  /// (self-serve signup, Day 36). Throws `DioException` on rate-limit (429) etc.
  Future<void> otpSend({required String email, String? name}) async {
    await _client.dio.post(
      '/auth/otp/send',
      data: {
        'email': email,
        if (name != null && name.trim().isNotEmpty) 'name': name.trim(),
      },
    );
  }

  /// `POST /auth/otp/verify` — verify the emailed code. Returns true on success.
  /// Throws `DioException` (400 `otp_invalid`/`otp_expired`, 429 `otp_too_many_attempts`).
  Future<bool> otpVerify({required String email, required String code}) async {
    final res = await _client.dio.post(
      '/auth/otp/verify',
      data: {'email': email, 'code': code},
    );
    final data = res.data as Map<String, dynamic>;
    return data['verified'] == true;
  }

  /// `POST /auth/provision` — self-serve tenant creation (Day 39). Creates the
  /// tenant + default branch + super-admin + the chosen industry template, then
  /// returns a full session (the SAME shape as `/auth/login`). [email] MUST
  /// already be OTP-verified (within 30 min) or the backend returns 400.
  ///
  /// Field names mirror the backend zod schema (snake_case). Throws `DioException`:
  ///   • 409 `email_already_registered` — that email already owns a workspace
  ///   • 400 `email_not_verified` — re-run the email OTP first
  ///   • 400 `invalid_body` — a field failed validation
  ///   • 429 `too_many_requests` — 5 signups / hour / IP
  ///   • 503 `plan_not_seeded` / `template_not_seeded` — server-side misconfig
  Future<AuthSession> provision({
    required String company,
    required String name,
    required String mobile,
    required String email,
    required String password,
    required String
    industryKey, // 'real_estate' | 'loan_dsa' (edutech + jewellery seeded-only → rejected)
    required String
    planKey, // 'free' | 'starter' (starter = 7-day card-free trial)
    String? city,
    String? stateCode,
    String? gstin,
    String? employeeBand,
    required String
    grievanceOfficerName, // DPDP §13.3 — mandatory at signup, published in privacy policy
    required String grievanceOfficerEmail, // DPDP §13.3 — mandatory at signup
    required bool termsAccepted, // DPDP §10.3 gate — server rejects unless true
    required bool
    dataAuthorityConfirmed, // DPDP §10.3 gate — server rejects unless true
    bool marketingOptin = false, // separate, default-off opt-in
  }) async {
    final res = await _client.dio.post(
      '/auth/provision',
      data: {
        'company': company,
        'name': name,
        'mobile': mobile,
        'email': email,
        'password': password,
        'industry_key': industryKey,
        'plan_key': planKey,
        'grievance_officer_name': grievanceOfficerName.trim(),
        'grievance_officer_email': grievanceOfficerEmail.trim(),
        'terms_accepted': termsAccepted,
        'data_authority_confirmed': dataAuthorityConfirmed,
        'marketing_optin': marketingOptin,
        if (city != null && city.trim().isNotEmpty) 'city': city.trim(),
        if (stateCode != null && stateCode.isNotEmpty) 'state_code': stateCode,
        if (gstin != null && gstin.trim().isNotEmpty) 'gstin': gstin.trim(),
        if (employeeBand != null && employeeBand.isNotEmpty)
          'employee_band': employeeBand,
      },
    );
    return AuthSession.fromJson(res.data as Map<String, dynamic>);
  }
}
