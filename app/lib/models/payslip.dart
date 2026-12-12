/// A payslip pointer row as returned by the payslip endpoints
/// (src/routes/payslips.js, HRMS Phase 3 · Day 8 — `shapePayslip`).
///
/// A payslip is salary PII stored in the PRIVATE R2 bucket; this model carries NO
/// money — only the pointer (ids), the period, publish/created timestamps, and a
/// short-lived presigned [downloadUrl] the server mints per request. The URL is
/// `null` when R2 storage is unconfigured server-side OR the row has no file yet,
/// so callers MUST null-check before opening it (mirrors [EmployeeDocument]).
///
/// [periodMonth] is a plain `YYYY-MM` string (`payroll_runs.period_start` sliced
/// server-side) and can be empty/`null` on a malformed row, so it is parsed
/// defensively. [publishedAt]/[createdAt] are nullable `TIMESTAMPTZ`s.
class Payslip {
  const Payslip({
    required this.id,
    required this.userId,
    this.runLineId,
    this.periodMonth = '',
    this.publishedAt,
    this.createdAt,
    this.downloadUrl,
  });

  final String id;
  final String userId;
  final String? runLineId;

  /// `YYYY-MM` (e.g. `2026-06`). Empty when the server row carries no month.
  final String periodMonth;

  /// When the PDF was (re-)generated/published. Null until generated.
  final DateTime? publishedAt;

  /// Row insert time.
  final DateTime? createdAt;

  /// Presigned GET (≤300s) — null when storage is off or there is no file.
  final String? downloadUrl;

  /// `true` when a presigned [downloadUrl] is present and non-empty.
  bool get hasDownload => downloadUrl != null && downloadUrl!.isNotEmpty;

  static DateTime? _dt(Object? o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;

  static String? _strOrNull(Object? o) {
    final s = o?.toString();
    return (s != null && s.isNotEmpty) ? s : null;
  }

  factory Payslip.fromJson(Map<String, dynamic> j) => Payslip(
    id: (j['id'] ?? '').toString(),
    userId: (j['user_id'] ?? '').toString(),
    runLineId: _strOrNull(j['run_line_id']),
    periodMonth: (j['period_month'] ?? '').toString(),
    publishedAt: _dt(j['published_at']),
    createdAt: _dt(j['created_at']),
    downloadUrl: _strOrNull(j['download_url']),
  );
}

/// The result of generating payslips for a finalized run
/// (`POST /v1/payroll-runs/:runId/payslips/generate` — `{ok, generated, run_id,
/// period_month}`). [generated] is the count of PDFs written (one per finalized
/// line that still maps to an employee).
class PayslipGenerateResult {
  const PayslipGenerateResult({
    required this.ok,
    required this.generated,
    this.runId,
    this.periodMonth = '',
  });

  final bool ok;
  final int generated;
  final String? runId;
  final String periodMonth; // YYYY-MM

  static int _int(Object? o) =>
      o is num ? o.toInt() : (o is String ? int.tryParse(o) ?? 0 : 0);

  factory PayslipGenerateResult.fromJson(Map<String, dynamic> j) =>
      PayslipGenerateResult(
        ok: j['ok'] == true,
        generated: _int(j['generated']),
        runId: (j['run_id'] as String?)?.isNotEmpty == true
            ? j['run_id'] as String
            : null,
        periodMonth: (j['period_month'] ?? '').toString(),
      );
}
