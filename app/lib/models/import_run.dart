/// An import run as returned by the `/v1/imports` endpoints (Day-21). The wizard
/// keeps one of these and updates it as each step confirms with the backend.
class ImportRun {
  final String id;
  final String status; // uploading · queued · processing · done · failed · undone
  final String? encoding; // detected/overridden (UTF-8, windows-1252, …)
  final String? fileName;
  final int? fileSize;
  final int? rowsTotal;

  // Only present in the create() response (presigned PUT target).
  final String? uploadUrl;
  final String? contentType;

  const ImportRun({
    required this.id,
    this.status = 'uploading',
    this.encoding,
    this.fileName,
    this.fileSize,
    this.rowsTotal,
    this.uploadUrl,
    this.contentType,
  });

  factory ImportRun.fromCreate(Map<String, dynamic> j) => ImportRun(
        id: j['id'] as String,
        status: 'uploading',
        uploadUrl: j['upload_url'] as String?,
        contentType: j['content_type'] as String?,
      );

  factory ImportRun.fromJson(Map<String, dynamic> j) => ImportRun(
        id: j['id'] as String,
        status: (j['status'] ?? 'uploading').toString(),
        encoding: j['encoding'] as String?,
        fileName: j['file_name'] as String?,
        fileSize: _int(j['file_size']), // BIGINT → node-pg sends a String
        rowsTotal: _int(j['rows_total']),
      );

  // Tolerant int parse — node-pg serialises BIGINT as a String (file_size).
  static int? _int(Object? raw) {
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is String) return int.tryParse(raw);
    return null;
  }
}
