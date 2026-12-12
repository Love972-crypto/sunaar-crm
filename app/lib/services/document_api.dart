import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'api_client.dart';

/// One row of the tenant's document-type catalog
/// (GET `/v1/users/:id/document-types`, src/routes/userDocuments.js Day 3 — shape
/// `{id, category, name, is_mandatory, conditional_rule, sort_order}`).
class DocumentType {
  const DocumentType({
    required this.id,
    required this.category,
    required this.name,
    this.isMandatory = false,
    this.conditionalRule,
    this.sortOrder = 0,
  });

  final String id;
  final String
  category; // Identity / KYC | Employment | Education | Bank | Statutory / Tax | Other
  final String name;
  final bool isMandatory;
  final String?
  conditionalRule; // experienced | pf_applicable | mid_year_joiner | null
  final int sortOrder;

  static int _i(dynamic o) => (o as num?)?.toInt() ?? 0;

  factory DocumentType.fromJson(Map<String, dynamic> j) => DocumentType(
    id: (j['id'] ?? '').toString(),
    category: (j['category'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    isMandatory: j['is_mandatory'] == true,
    conditionalRule: (j['conditional_rule'] as String?)?.trim().isEmpty == false
        ? (j['conditional_rule'] as String).trim()
        : null,
    sortOrder: _i(j['sort_order']),
  );
}

/// An uploaded employee document (GET `/v1/users/:id/documents`, Day 3 — the
/// `employee_documents` row JOINed to its `document_types` catalog entry, plus a
/// short-lived `download_url` the server presigns per request — null when storage
/// is unconfigured, so callers must null-check before opening it).
class EmployeeDocument {
  const EmployeeDocument({
    required this.id,
    required this.docTypeId,
    required this.fileName,
    required this.r2Key,
    this.category = '',
    this.name = '',
    this.isMandatory = false,
    this.downloadUrl,
    this.uploadedBy,
    this.createdAt,
  });

  final String id;
  final String docTypeId;
  final String fileName;
  final String r2Key;
  final String category; // from the joined document_types row
  final String name; // document-type name (from the join)
  final bool isMandatory;
  final String? downloadUrl; // presigned GET (≤300s) — null when storage is off
  final String? uploadedBy;
  final DateTime? createdAt;

  static DateTime? _dt(dynamic o) =>
      o is String && o.isNotEmpty ? DateTime.tryParse(o) : null;

  factory EmployeeDocument.fromJson(Map<String, dynamic> j) => EmployeeDocument(
    id: (j['id'] ?? '').toString(),
    docTypeId: (j['doc_type_id'] ?? '').toString(),
    fileName: (j['file_name'] ?? '').toString(),
    r2Key: (j['r2_key'] ?? '').toString(),
    category: (j['category'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    isMandatory: j['is_mandatory'] == true,
    downloadUrl: (j['download_url'] as String?)?.isNotEmpty == true
        ? j['download_url'] as String
        : null,
    uploadedBy: (j['uploaded_by'] as String?)?.isNotEmpty == true
        ? j['uploaded_by'] as String
        : null,
    createdAt: _dt(j['created_at']),
  );
}

/// The onboarding-completeness summary the documents list carries
/// (Day 3 step 6 — `{missing_mandatory:[…], missing_conditional:[…]}`, each a list
/// of document-type names still outstanding). Phase 1 evaluates mandatory +
/// `pf_applicable` only (Risk #4).
class DocumentCompleteness {
  const DocumentCompleteness({
    this.missingMandatory = const [],
    this.missingConditional = const [],
  });

  final List<String> missingMandatory;
  final List<String> missingConditional;

  bool get isComplete => missingMandatory.isEmpty && missingConditional.isEmpty;

  static List<String> _strs(dynamic o) =>
      ((o as List?) ?? const []).map((e) => e.toString()).toList();

  factory DocumentCompleteness.fromJson(Map<String, dynamic> j) =>
      DocumentCompleteness(
        missingMandatory: _strs(j['missing_mandatory']),
        missingConditional: _strs(j['missing_conditional']),
      );
}

/// The uploaded documents for an employee + the computed completeness summary —
/// the parsed body of GET `/v1/users/:id/documents`.
class DocumentList {
  const DocumentList({required this.documents, required this.completeness});
  final List<EmployeeDocument> documents;
  final DocumentCompleteness completeness;
}

/// A presigned PUT target for an employee document (POST
/// `/v1/users/:id/documents/presign`, Day 3 — `{upload_url, key, content_type}`).
/// [key] is the R2 object key to echo back to [DocumentApi.createDoc] after the
/// bytes land.
class DocumentPresign {
  const DocumentPresign({
    required this.uploadUrl,
    required this.key,
    required this.contentType,
  });

  final String uploadUrl;
  final String key;
  final String contentType;

  factory DocumentPresign.fromJson(Map<String, dynamic> j) => DocumentPresign(
    uploadUrl: (j['upload_url'] ?? '').toString(),
    key: (j['key'] ?? '').toString(),
    contentType: (j['content_type'] ?? '').toString(),
  );
}

/// Typed wrapper over the employee-document endpoints
/// (src/routes/userDocuments.js, Day 3). All paths are nested under the employee:
/// `/v1/users/:id/...`.
///
/// Upload is a TWO-LEG flow mirroring [UploadApi] (upload_api.dart): (1) presign
/// via `_client.dio` so the bearer token authorises the presign, (2) PUT the bytes
/// STRAIGHT to R2 with a bare http client — the presigned URL carries its own auth,
/// so this leg must NOT go through ApiClient/Dio (its bearer header would break the
/// signature). A typical caller does: `presignDoc` → `uploadBytes` → `createDoc`.
class DocumentApi {
  DocumentApi(this._client);
  final ApiClient _client;

  /// `GET /v1/users/:id/document-types` — the tenant's document-type catalog
  /// (lazy-seeded server-side), ordered by sort_order/category.
  Future<List<DocumentType>> listDocumentTypes(String userId) async {
    final res = await _client.dio.get('/v1/users/$userId/document-types');
    final raw =
        ((res.data as Map<String, dynamic>)['document_types'] as List?) ??
        const [];
    return raw
        .map((e) => DocumentType.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// `POST /v1/users/:id/documents/presign` — ask the backend for a PRIVATE-bucket
  /// presigned PUT URL (leg 1 of the upload). [contentType] must be one of the
  /// allowed doc types (png/jpeg/webp/pdf) or the server returns 400.
  Future<DocumentPresign> presignDoc(
    String userId, {
    required String docTypeId,
    required String fileName,
    required String contentType,
  }) async {
    final res = await _client.dio.post(
      '/v1/users/$userId/documents/presign',
      data: {
        'doc_type_id': docTypeId,
        'file_name': fileName,
        'content_type': contentType,
      },
    );
    return DocumentPresign.fromJson(res.data as Map<String, dynamic>);
  }

  /// Leg 2 of the upload: PUT the bytes STRAIGHT to R2 using the presigned
  /// [uploadUrl]. Bare http client on purpose — never ApiClient/Dio (see class doc).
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

  /// `POST /v1/users/:id/documents` — confirm an uploaded object by persisting its
  /// row (leg 3, after the bytes land via [uploadBytes]). [r2Key] is the `key`
  /// returned by [presignDoc]. Returns the saved document row.
  Future<EmployeeDocument> createDoc(
    String userId, {
    required String docTypeId,
    required String fileName,
    required String r2Key,
  }) async {
    final res = await _client.dio.post(
      '/v1/users/$userId/documents',
      data: {'doc_type_id': docTypeId, 'file_name': fileName, 'r2_key': r2Key},
    );
    return EmployeeDocument.fromJson(
      (res.data as Map<String, dynamic>)['document'] as Map<String, dynamic>,
    );
  }

  /// `GET /v1/users/:id/documents` — the employee's uploaded documents (each with a
  /// short-lived `download_url`) plus the onboarding `completeness` summary.
  Future<DocumentList> listDocuments(String userId) async {
    final res = await _client.dio.get('/v1/users/$userId/documents');
    final data = res.data as Map<String, dynamic>;
    return DocumentList(
      documents: ((data['documents'] as List?) ?? const [])
          .map((e) => EmployeeDocument.fromJson(e as Map<String, dynamic>))
          .toList(),
      completeness: DocumentCompleteness.fromJson(
        (data['completeness'] as Map<String, dynamic>?) ?? const {},
      ),
    );
  }

  /// `DELETE /v1/users/:id/documents/:docId` — remove a document row (+ best-effort
  /// R2 object delete server-side).
  Future<void> deleteDocument(String userId, String docId) async {
    await _client.dio.delete('/v1/users/$userId/documents/$docId');
  }
}
