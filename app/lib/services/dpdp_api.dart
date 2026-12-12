import '../widgets/paged_list_view.dart';
import 'api_client.dart';

/// A Data Subject Request (DPDP Act compliance) submitted by or on behalf of a data subject.
/// [DsrEntry] is the canonical name used by the UI layer; [DsrRequest] is kept as a typedef
/// for any existing callers.
class DsrEntry {
  const DsrEntry({
    required this.id,
    required this.requestType,
    required this.status,
    required this.requestedBy,
    this.customerId,
    this.subjectName,
    this.subjectEmail,
    this.subjectPhone,
    this.details,
    this.resolvedBy,
    this.resolvedAt,
    this.resolutionNote,
    this.createdAt,
    this.updatedAt,
  });

  final String id;
  final String requestType; // 'access' | 'correction' | 'erasure'
  final String status; // 'pending' | 'in_progress' | 'completed' | 'rejected'
  final String requestedBy;
  final String? customerId;
  final String? subjectName;
  final String? subjectEmail;
  final String? subjectPhone;
  final String? details;
  final String? resolvedBy;
  final DateTime? resolvedAt;
  final String? resolutionNote;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  factory DsrEntry.fromJson(Map<String, dynamic> j) => DsrEntry(
    id: (j['id'] ?? '').toString(),
    requestType: (j['request_type'] ?? '').toString(),
    status: (j['status'] ?? 'pending').toString(),
    requestedBy: (j['requested_by'] ?? '').toString(),
    customerId: j['customer_id']?.toString(),
    subjectName: j['subject_name']?.toString(),
    subjectEmail: j['subject_email']?.toString(),
    subjectPhone: j['subject_phone']?.toString(),
    details: j['details']?.toString(),
    resolvedBy: j['resolved_by']?.toString(),
    resolvedAt: _date(j['resolved_at']),
    resolutionNote: j['resolution_note']?.toString(),
    createdAt: _date(j['created_at']),
    updatedAt: _date(j['updated_at']),
  );
}

/// Backward-compatible alias for any existing code that used [DsrRequest].
typedef DsrRequest = DsrEntry;

/// Typed wrapper returned by [DpdpApi.listDsr].
class DsrListResponse {
  const DsrListResponse({required this.items, this.nextCursor});
  final List<DsrEntry> items;
  final String? nextCursor;
}

/// A tenant-wide data export job (DPDP portability / erasure evidence).
class TenantExport {
  const TenantExport({
    required this.id,
    required this.status,
    required this.expired,
    required this.requestedBy,
    this.downloadUrl,
    this.urlExpiresAt,
    this.sizeBytes,
    this.tableCount,
    this.rowCount,
    this.deliveredTo,
    this.error,
    this.createdAt,
    this.completedAt,
  });

  final String id;
  final String status; // 'pending' | 'processing' | 'completed' | 'failed'
  final bool expired;
  final String requestedBy;
  final String? downloadUrl;
  final DateTime? urlExpiresAt;
  final int? sizeBytes;
  final int? tableCount;
  final int? rowCount;
  final String? deliveredTo;
  final String? error;
  final DateTime? createdAt;
  final DateTime? completedAt;

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;

  factory TenantExport.fromJson(Map<String, dynamic> j) => TenantExport(
    id: (j['id'] ?? '').toString(),
    status: (j['status'] ?? 'pending').toString(),
    expired: j['expired'] == true,
    requestedBy: (j['requested_by'] ?? '').toString(),
    downloadUrl: j['download_url']?.toString(),
    urlExpiresAt: _date(j['url_expires_at']),
    sizeBytes: (j['size_bytes'] as num?)?.toInt(),
    tableCount: (j['table_count'] as num?)?.toInt(),
    rowCount: (j['row_count'] as num?)?.toInt(),
    deliveredTo: j['delivered_to']?.toString(),
    error: j['error']?.toString(),
    createdAt: _date(j['created_at']),
    completedAt: _date(j['completed_at']),
  );
}

/// API client for DPDP (Digital Personal Data Protection) endpoints —
/// Data Subject Requests and Tenant Data Exports.
class DpdpApi {
  DpdpApi(this._client);
  final ApiClient _client;

  // ── DSR — Data Subject Requests ───────────────────────────────────────────

  /// Submit a new DSR on behalf of a data subject.
  Future<DsrEntry> createDsr({
    required String requestType,
    String? customerId,
    String? subjectName,
    String? subjectEmail,
    String? subjectPhone,
    String? details,
  }) async {
    final res = await _client.dio.post(
      '/v1/dpdp/dsr',
      data: {
        'request_type': requestType,
        if (customerId != null && customerId.isNotEmpty)
          'customer_id': customerId,
        if (subjectName != null && subjectName.isNotEmpty)
          'subject_name': subjectName,
        if (subjectEmail != null && subjectEmail.isNotEmpty)
          'subject_email': subjectEmail,
        if (subjectPhone != null && subjectPhone.isNotEmpty)
          'subject_phone': subjectPhone,
        if (details != null && details.isNotEmpty) 'details': details,
      },
    );
    return DsrEntry.fromJson(
      ((res.data as Map)['request'] as Map).cast<String, dynamic>(),
    );
  }

  /// List DSRs with optional filters and cursor-based pagination.
  /// Returns a [DsrListResponse] with [items] and [nextCursor].
  Future<DsrListResponse> listDsr({
    String? status,
    String? requestType,
    String? query,
    String? from,
    String? to,
    String? cursor,
    int limit = 50,
  }) async {
    final res = await _client.dio.get(
      '/v1/dpdp/dsr',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (requestType != null && requestType.isNotEmpty)
          'request_type': requestType,
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        if (from != null && from.isNotEmpty) 'from': from,
        if (to != null && to.isNotEmpty) 'to': to,
        'cursor': ?cursor,
        'limit': limit,
      },
    );
    final data = (res.data as Map).cast<String, dynamic>();
    final list = (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => DsrEntry.fromJson(e.cast<String, dynamic>()))
        .toList();
    return DsrListResponse(
      items: list,
      nextCursor: data['next_cursor']?.toString(),
    );
  }

  /// Exact filtered page used by the large-screen privacy-request registry.
  /// Search and date constraints are server-owned so [total] and rows always
  /// describe the same result set.
  Future<PagedResult<DsrEntry>> listDsrPage({
    String? status,
    String? requestType,
    String? query,
    String? from,
    String? to,
    required int page,
    required int limit,
  }) async {
    final res = await _client.dio.get(
      '/v1/dpdp/dsr',
      queryParameters: {
        if (status != null && status.isNotEmpty) 'status': status,
        if (requestType != null && requestType.isNotEmpty)
          'request_type': requestType,
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
        if (from != null && from.isNotEmpty) 'from': from,
        if (to != null && to.isNotEmpty) 'to': to,
        'page': page,
        'limit': limit,
      },
    );
    final data = (res.data as Map).cast<String, dynamic>();
    final rawTotal = data['total'];
    if (rawTotal is! num || rawTotal < 0) {
      throw StateError('unexpected_dsr_total');
    }
    final items = (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((entry) => DsrEntry.fromJson(entry.cast<String, dynamic>()))
        .toList();
    return PagedResult<DsrEntry>(items, rawTotal.toInt());
  }

  /// Fetch a single DSR by ID.
  Future<DsrEntry> getDsr(String id) async {
    final res = await _client.dio.get('/v1/dpdp/dsr/$id');
    return DsrEntry.fromJson(
      ((res.data as Map)['request'] as Map).cast<String, dynamic>(),
    );
  }

  /// Update the status or resolution note of a DSR.
  /// [updateDsrStatus] is the primary name used by the UI; [patchDsr] is kept as an alias.
  Future<DsrEntry> updateDsrStatus({
    required String id,
    String? status,
    String? resolutionNote,
  }) async {
    final body = <String, dynamic>{};
    if (status != null) body['status'] = status;
    if (resolutionNote != null) body['resolution_note'] = resolutionNote;
    final res = await _client.dio.patch('/v1/dpdp/dsr/$id', data: body);
    return DsrEntry.fromJson(
      ((res.data as Map)['request'] as Map).cast<String, dynamic>(),
    );
  }

  /// Backward-compatible alias for [updateDsrStatus].
  Future<DsrEntry> patchDsr(
    String id, {
    String? status,
    String? resolutionNote,
  }) => updateDsrStatus(id: id, status: status, resolutionNote: resolutionNote);

  // ── Tenant Data Export ────────────────────────────────────────────────────

  /// Enqueue a new tenant data export. Returns the export record and whether
  /// an export was already queued (de-duplicated server-side).
  Future<({TenantExport export, bool alreadyQueued})> requestExport() async {
    final res = await _client.dio.post('/v1/dpdp/export');
    final data = (res.data as Map).cast<String, dynamic>();
    return (
      export: TenantExport.fromJson(
        (data['export'] as Map).cast<String, dynamic>(),
      ),
      alreadyQueued: data['already_queued'] == true,
    );
  }

  /// List all tenant data export jobs (most recent first).
  Future<List<TenantExport>> listExports() async {
    final res = await _client.dio.get('/v1/dpdp/export');
    final data = (res.data as Map).cast<String, dynamic>();
    return (data['data'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => TenantExport.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  /// Fetch a single export job by ID (includes download URL when completed).
  Future<TenantExport> getExport(String id) async {
    final res = await _client.dio.get('/v1/dpdp/export/$id');
    return TenantExport.fromJson(
      ((res.data as Map)['export'] as Map).cast<String, dynamic>(),
    );
  }
}

/// Alias used by DataExportPage — keeps the public API consistent with the
/// page-layer naming convention without duplicating the model definition.
typedef DataExport = TenantExport;
