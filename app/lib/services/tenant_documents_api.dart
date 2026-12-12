import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api_client.dart';

/// A per-tenant custom legal document (GET `/v1/tenant-documents`, Day 189 — a
/// `tenant_documents` row, plus a short-lived `download_url` the server presigns per
/// request; null when storage is unconfigured, so callers must null-check before opening).
///
/// This is the TENANT-level analogue of [EmployeeDocument] (per-employee KYC): an admin's
/// signed DPA / contract addendum, stored in the PRIVATE R2 bucket.
class TenantDocument {
  const TenantDocument({
    required this.id,
    required this.docType,
    required this.title,
    this.fileName,
    this.mimeType,
    this.sizeBytes,
    this.notes,
    this.downloadUrl,
    this.uploadedBy,
    this.createdAt,
  });

  final String id;
  final String docType; // dpa_custom | contract_addendum | other
  final String title;
  final String? fileName;
  final String? mimeType;
  final int? sizeBytes;
  final String? notes;
  final String? downloadUrl; // presigned GET (≤300s) — null when storage is off
  final String? uploadedBy;
  final DateTime? createdAt;

  /// A human label for the [docType] enum (used in the chip).
  String get docTypeLabel => switch (docType) {
    'dpa_custom' => 'DPA',
    'contract_addendum' => 'Contract addendum',
    _ => 'Other',
  };

  static DateTime? _dt(dynamic o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;
  static String? _s(dynamic o) => o is String && o.isNotEmpty ? o : null;

  factory TenantDocument.fromJson(Map<String, dynamic> j) => TenantDocument(
    id: (j['id'] ?? '').toString(),
    docType: (j['doc_type'] ?? 'other').toString(),
    title: (j['title'] ?? '').toString(),
    fileName: _s(j['file_name']),
    mimeType: _s(j['mime_type']),
    sizeBytes: (j['size_bytes'] as num?)?.toInt(),
    notes: _s(j['notes']),
    downloadUrl: _s(j['download_url']),
    uploadedBy: _s(j['uploaded_by']),
    createdAt: _dt(j['created_at']),
  );
}

/// A presigned PUT target for a tenant document (POST `/v1/tenant-documents/presign`,
/// Day 189 — `{upload_url, key, content_type}`). [key] is the R2 object key to echo back
/// to [TenantDocumentsApi.createDocument] after the bytes land.
class TenantDocumentPresign {
  const TenantDocumentPresign({
    required this.uploadUrl,
    required this.key,
    required this.contentType,
  });

  final String uploadUrl;
  final String key;
  final String contentType;

  factory TenantDocumentPresign.fromJson(Map<String, dynamic> j) =>
      TenantDocumentPresign(
        uploadUrl: (j['upload_url'] ?? '').toString(),
        key: (j['key'] ?? '').toString(),
        contentType: (j['content_type'] ?? '').toString(),
      );
}

/// Typed wrapper over the per-tenant legal-document endpoints
/// (src/routes/tenantDocuments.js, Day 189 — admin-only). All paths hang off
/// `/v1/tenant-documents`.
///
/// Upload is a THREE-LEG flow mirroring [DocumentApi] (document_api.dart): (1) presign via
/// `_client.dio` so the bearer token authorises the presign, (2) PUT the bytes STRAIGHT to
/// R2 with a bare http client — the presigned URL carries its own auth, so this leg must NOT
/// go through ApiClient/Dio (its bearer header would break the signature), (3) confirm the
/// row. A typical caller does: `presign` → `uploadBytes` → `createDocument`.
class TenantDocumentsApi {
  TenantDocumentsApi(this._client);
  final ApiClient _client;

  /// `GET /v1/tenant-documents` — this tenant's documents (each with a short-lived
  /// `download_url`), newest first.
  Future<List<TenantDocument>> list() async {
    final res = await _client.dio.get('/v1/tenant-documents');
    final raw =
        ((res.data as Map<String, dynamic>)['documents'] as List?) ?? const [];
    return raw
        .map((e) => TenantDocument.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `POST /v1/tenant-documents/presign` — ask for a PRIVATE-bucket presigned PUT URL (leg 1).
  /// [contentType] must be one of the allowed types (pdf/png/jpeg/doc/docx) or the server 400s.
  Future<TenantDocumentPresign> presign({
    required String docType,
    required String title,
    required String fileName,
    required String contentType,
  }) async {
    final res = await _client.dio.post(
      '/v1/tenant-documents/presign',
      data: {
        'doc_type': docType,
        'title': title,
        'file_name': fileName,
        'content_type': contentType,
      },
    );
    return TenantDocumentPresign.fromJson(res.data as Map<String, dynamic>);
  }

  /// Leg 2 of the upload: PUT the bytes STRAIGHT to R2 using the presigned [uploadUrl].
  /// Bare http client on purpose — never ApiClient/Dio (see class doc).
  Future<void> uploadBytes(
    String uploadUrl,
    String contentType,
    Uint8List bytes,
  ) async {
    final put = await http.put(
      Uri.parse(uploadUrl),
      headers: {'Content-Type': contentType},
      body: bytes,
    );
    if (put.statusCode < 200 || put.statusCode >= 300) {
      throw Exception('Upload to storage failed (${put.statusCode}).');
    }
  }

  /// `POST /v1/tenant-documents` — confirm an uploaded object by persisting its row (leg 3,
  /// after the bytes land via [uploadBytes]). [r2Key] is the `key` from [presign].
  Future<TenantDocument> createDocument({
    required String docType,
    required String title,
    required String r2Key,
    String? fileName,
    String? mimeType,
    int? sizeBytes,
    String? notes,
  }) async {
    final res = await _client.dio.post(
      '/v1/tenant-documents',
      data: {
        'doc_type': docType,
        'title': title,
        'r2_key': r2Key,
        'file_name': ?fileName,
        'mime_type': ?mimeType,
        'size_bytes': ?sizeBytes,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
      },
    );
    return TenantDocument.fromJson(
      (res.data as Map<String, dynamic>)['document'] as Map<String, dynamic>,
    );
  }

  /// `GET /v1/tenant-documents/:id/download-url` — a fresh short-lived attachment download URL
  /// for one document (used when the list's baked `download_url` may have expired).
  Future<String?> downloadUrl(String id) async {
    final res = await _client.dio.get('/v1/tenant-documents/$id/download-url');
    final url = (res.data as Map<String, dynamic>)['download_url'];
    return url is String && url.isNotEmpty ? url : null;
  }

  /// `DELETE /v1/tenant-documents/:id` — remove a document row (+ best-effort R2 object delete).
  Future<void> delete(String id) async {
    await _client.dio.delete('/v1/tenant-documents/$id');
  }
}
