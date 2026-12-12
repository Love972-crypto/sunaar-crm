import 'api_client.dart';
import '../models/payslip.dart';

/// Typed wrapper over the payslip endpoints
/// (src/routes/payslips.js, HRMS Phase 3 · Day 8). All I/O flows through
/// [ApiClient], so the bearer-token + 401→refresh interceptor applies. Standalone —
/// it never imports another api file (mirrors [HolidayApi]).
///
/// Endpoints (the router is mounted at `/v1`):
///   • `GET    /v1/payslips?month=YYYY-MM`              self-service: ONLY the caller's
///   • `GET    /v1/users/:id/payslips`                  admin/manager (branch-scoped)
///   • `POST   /v1/payroll-runs/:runId/payslips/generate` admin; finalized/paid only
///   • `GET    /v1/payslips/:id/download`               a single fresh presigned URL
///
/// A payslip lives in the PRIVATE R2 bucket; every list row already carries a
/// short-lived `download_url`, but it expires (~300s). [downloadUrl] re-mints a
/// fresh one on demand for the moment the user actually taps Download/Open.
class PayslipApi {
  PayslipApi(this._client);
  final ApiClient _client;

  static List<Payslip> _parseList(Object? data) {
    final raw =
        ((data as Map<String, dynamic>?)?['payslips'] as List?) ?? const [];
    return raw.map((e) => Payslip.fromJson(e as Map<String, dynamic>)).toList();
  }

  /// `GET /v1/payslips?month=` — the SIGNED-IN employee's own payslips (newest
  /// first), each with a short-lived presigned `download_url`. [month] is an
  /// optional `YYYY-MM` filter (a malformed value → 400 server-side).
  Future<List<Payslip>> myPayslips({String? month}) async {
    final res = await _client.dio.get(
      '/v1/payslips',
      queryParameters: {
        if (month != null && month.trim().isNotEmpty) 'month': month.trim(),
      },
    );
    return _parseList(res.data);
  }

  /// `GET /v1/users/:id/payslips` — an employee's payslips for an admin/manager
  /// (a manager is FORCE-scoped to their own branch server-side; an
  /// out-of-branch employee 404s). Returns newest first with presigned URLs.
  Future<List<Payslip>> userPayslips(String userId) async {
    final res = await _client.dio.get('/v1/users/$userId/payslips');
    return _parseList(res.data);
  }

  /// `POST /v1/payroll-runs/:runId/payslips/generate` (admin) — render every
  /// finalized line's PDF → PRIVATE R2 and (re-)insert the `payslips` rows.
  /// Idempotent (re-generate replaces). Allowed only on a finalized/paid run —
  /// a draft throws a DioException with a 409 `not_finalized` body the caller
  /// surfaces as a clear snack.
  Future<PayslipGenerateResult> generateForRun(String runId) async {
    final res = await _client.dio.post(
      '/v1/payroll-runs/$runId/payslips/generate',
    );
    return PayslipGenerateResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// `GET /v1/payslips/:id/download` — a FRESH short-lived presigned download URL
  /// for one payslip (self OR admin/manager, branch-scoped). Use this at the
  /// moment of download so the URL hasn't expired. Returns `null` when storage is
  /// unconfigured or the row has no file (the server returns 503/404 in those
  /// cases, surfaced as a DioException — see callers).
  Future<String?> downloadUrl(String payslipId) async {
    final res = await _client.dio.get('/v1/payslips/$payslipId/download');
    final url = (res.data as Map<String, dynamic>?)?['download_url'];
    return (url is String && url.isNotEmpty) ? url : null;
  }
}
