import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api_client.dart';
import '../models/import_preview.dart';
import '../models/import_run.dart';

/// Typed wrapper over the `/v1/imports` endpoints (Day-21 import wizard).
///
/// Flow:
///   1. [create]      → row + presigned R2 PUT url (bytes never touch our server)
///   2. [putToR2]     → client PUTs the bytes straight to R2 (bare Dio, no auth)
///   3. [markUploaded]→ backend confirms + detects encoding (status → queued)
///   4. [setEncoding] → optional user override of the detected encoding
///   5. [status]      → poll a run (drives the progress UI on later steps)
class ImportApi {
  ImportApi(this._client);

  final ApiClient _client;

  /// Guess a content-type from the filename so the presign signs a known value
  /// and the PUT can echo the SAME one (R2 503s on a content-type mismatch).
  static String contentTypeFor(String fileName) {
    final lower = fileName.toLowerCase();
    if (lower.endsWith('.csv')) return 'text/csv';
    if (lower.endsWith('.xlsx')) {
      return 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet';
    }
    if (lower.endsWith('.xls')) return 'application/vnd.ms-excel';
    if (lower.endsWith('.tsv') || lower.endsWith('.txt')) return 'text/plain';
    return 'application/octet-stream';
  }

  /// `POST /v1/imports` — create a run and get a presigned PUT target. Always
  /// sends a content_type so the PUT (step 2) can echo the exact value back.
  Future<ImportRun> create({
    required String fileName,
    String? contentType,
    int? fileSize,
  }) async {
    final res = await _client.dio.post(
      '/v1/imports',
      data: {
        'file_name': fileName,
        'content_type': contentType ?? contentTypeFor(fileName),
        'file_size': ?fileSize,
      },
    );
    return ImportRun.fromCreate(res.data as Map<String, dynamic>);
  }

  /// Raw PUT of the file bytes straight to the presigned R2 URL. Uses
  /// `package:http` (NOT Dio): the presigned URL carries its own auth in the
  /// query string (no Bearer needed), AND — critically — Dio's request
  /// transformer does NOT send a Uint8List/Stream body on WEB (browser XHR can't
  /// stream), which silently uploaded a 0-byte object → the backend then parsed
  /// an empty file (422). `http` sends a `List<int>` body as raw bytes reliably
  /// on web AND native. [contentType] is the value [create] returned.
  Future<void> putToR2(
    String uploadUrl,
    Uint8List bytes,
    String contentType,
  ) async {
    final res = await http.put(
      Uri.parse(uploadUrl),
      headers: {'content-type': contentType},
      body: bytes,
    );
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw Exception('R2 upload failed (HTTP ${res.statusCode})');
    }
  }

  /// `POST /v1/imports/:id/uploaded` — confirm the upload landed; backend detects
  /// the encoding and flips status uploading → queued. Returns the updated run.
  Future<ImportRun> markUploaded(String id) async {
    final res = await _client.dio.post('/v1/imports/$id/uploaded');
    return ImportRun.fromJson(res.data as Map<String, dynamic>);
  }

  /// `PATCH /v1/imports/:id` — override the detected encoding.
  Future<ImportRun> setEncoding(String id, String encoding) async {
    final res = await _client.dio.patch(
      '/v1/imports/$id',
      data: {'encoding': encoding},
    );
    return ImportRun.fromJson(res.data as Map<String, dynamic>);
  }

  /// `GET /v1/imports/:id` — current run state.
  Future<ImportRun> status(String id) async {
    final res = await _client.dio.get('/v1/imports/$id');
    return ImportRun.fromJson(res.data as Map<String, dynamic>);
  }

  /// `DELETE /v1/imports/:id` — remove an import from history. [withLeads]=true also
  /// soft-deletes the leads it added. Returns how many leads were removed.
  Future<int> deleteRun(String id, {required bool withLeads}) async {
    final res = await _client.dio.delete(
      '/v1/imports/$id',
      queryParameters: {'with_leads': withLeads},
    );
    final data = res.data;
    return data is Map ? ((data['removed_leads'] as num?)?.toInt() ?? 0) : 0;
  }

  /// `GET /v1/imports` — recent import runs (history page).
  Future<List<ImportRunSummary>> history() async {
    final res = await _client.dio.get('/v1/imports');
    final items =
        (res.data is Map ? (res.data as Map)['items'] as List? : null) ??
        const [];
    return items
        .map((e) => ImportRunSummary.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `GET /v1/imports/:id/preview` — parsed headers + sample rows + auto column
  /// map + per-column date-format detection (drives wizard steps 3 + 4).
  /// [consentMode] swaps the field targets + auto-map to the consent set (Day 78 T2).
  Future<ImportPreview> preview(String id, {bool consentMode = false}) async {
    final res = await _client.dio.get(
      '/v1/imports/$id/preview',
      queryParameters: consentMode ? {'mode': 'consent'} : null,
    );
    return ImportPreview.fromJson(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/imports/:id/run-consent` (Day 78 T2) — bulk CONSENT update for migrated customers.
  /// MATCH-only (never creates a lead); admin-only server-side. Returns {total, matched, errored, errors}.
  Future<ConsentImportResult> runConsent(String id) async {
    final res = await _client.dio.post('/v1/imports/$id/run-consent');
    return ConsentImportResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/imports/:id/validate` — dry run: error count + first-rows preview.
  Future<ImportValidation> validate(String id) async {
    final res = await _client.dio.post('/v1/imports/$id/validate');
    return ImportValidation.fromJson(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/imports/:id/run` — commit the import; returns the summary.
  Future<ImportResult> runImport(String id) async {
    final res = await _client.dio.post('/v1/imports/$id/run');
    return ImportResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// `POST /v1/imports/:id/undo` — roll back a just-run import (≤24h). Returns the
  /// number of leads removed.
  Future<int> undo(String id) async {
    final res = await _client.dio.post('/v1/imports/$id/undo');
    final data = res.data;
    return data is Map ? ((data['removed'] as num?)?.toInt() ?? 0) : 0;
  }

  /// `PUT /v1/imports/:id/mapping` — persist the confirmed column→field map and
  /// per-column date formats to `mapping_config`.
  Future<void> saveMapping(
    String id, {
    required Map<String, String> mapping,
    Map<String, String>? dateFormats,
  }) async {
    await _client.dio.put(
      '/v1/imports/$id/mapping',
      data: {
        'mapping': mapping,
        if (dateFormats != null && dateFormats.isNotEmpty)
          'date_formats': dateFormats,
      },
    );
  }
}

/// Result of a bulk CONSENT import (Day 78 T2). [matched] customers were updated; [errored] rows
/// could not be applied (unmatched phone / missing proof / duplicate-in-file) — each in [errors].
class ConsentImportResult {
  const ConsentImportResult({
    required this.total,
    required this.matched,
    required this.errored,
    required this.errors,
  });

  final int total;
  final int matched;
  final int errored;
  final List<({int row, String error})> errors;

  factory ConsentImportResult.fromJson(Map<String, dynamic> j) =>
      ConsentImportResult(
        total: (j['total'] as num?)?.toInt() ?? 0,
        matched: (j['matched'] as num?)?.toInt() ?? 0,
        errored: (j['errored'] as num?)?.toInt() ?? 0,
        errors: ((j['errors'] as List?) ?? const [])
            .map(
              (e) => (
                row: ((e as Map)['row'] as num?)?.toInt() ?? 0,
                error: e['error']?.toString() ?? 'error',
              ),
            )
            .toList(),
      );
}
