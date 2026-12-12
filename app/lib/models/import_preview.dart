/// The parsed preview of an uploaded import file (`GET /v1/imports/:id/preview`),
/// driving wizard step 3 (column mapping) + step 4 (date-format confirmation).
class ImportPreview {
  final List<String> headers;
  final List<List<String>> sampleRows;
  final int totalSample;
  final Map<String, String> suggestedMapping; // header → field
  final List<ImportDateColumn> dateColumns;
  final List<ImportFieldTarget> fieldTargets;

  const ImportPreview({
    required this.headers,
    required this.sampleRows,
    required this.totalSample,
    required this.suggestedMapping,
    required this.dateColumns,
    required this.fieldTargets,
  });

  factory ImportPreview.fromJson(Map<String, dynamic> j) {
    return ImportPreview(
      headers: _strList(j['headers']),
      sampleRows: ((j['sample_rows'] as List?) ?? const [])
          .map((r) => _strList(r))
          .toList(),
      totalSample: (j['total_sample'] as num?)?.toInt() ?? 0,
      suggestedMapping: ((j['suggested_mapping'] as Map?) ?? const {}).map(
        (k, v) => MapEntry(k.toString(), v.toString()),
      ),
      dateColumns: ((j['date_columns'] as List?) ?? const [])
          .map((e) => ImportDateColumn.fromJson(e as Map<String, dynamic>))
          .toList(),
      fieldTargets: ((j['field_targets'] as List?) ?? const [])
          .map((e) => ImportFieldTarget.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// First non-empty sample value for a column index (shown under each header).
  String sampleFor(int colIndex) {
    for (final row in sampleRows) {
      if (colIndex < row.length && row[colIndex].trim().isNotEmpty) {
        return row[colIndex].trim();
      }
    }
    return '';
  }

  static List<String> _strList(Object? raw) =>
      ((raw as List?) ?? const []).map((e) => (e ?? '').toString()).toList();
}

class ImportDateColumn {
  final String header;
  final int index;
  final String format; // ISO | DMY | MDY | ambiguous | mixed
  final String sample;

  const ImportDateColumn({
    required this.header,
    required this.index,
    required this.format,
    required this.sample,
  });

  factory ImportDateColumn.fromJson(Map<String, dynamic> j) => ImportDateColumn(
    header: (j['header'] ?? '').toString(),
    index: (j['index'] as num?)?.toInt() ?? 0,
    format: (j['format'] ?? 'ambiguous').toString(),
    sample: (j['sample'] ?? '').toString(),
  );

  bool get needsConfirm => format == 'ambiguous' || format == 'mixed';
}

/// Result of `POST /v1/imports/:id/validate` (dry run) — drives step 5's preview.
class ImportValidation {
  final int total;
  final int valid;
  final int errored;
  final List<ImportRowError> errors;
  final List<Map<String, dynamic>>
  preview; // first valid rows, as {field: value}

  const ImportValidation({
    required this.total,
    required this.valid,
    required this.errored,
    required this.errors,
    required this.preview,
  });

  factory ImportValidation.fromJson(Map<String, dynamic> j) => ImportValidation(
    total: (j['total'] as num?)?.toInt() ?? 0,
    valid: (j['valid'] as num?)?.toInt() ?? 0,
    errored: (j['errored'] as num?)?.toInt() ?? 0,
    errors: ((j['errors'] as List?) ?? const [])
        .map((e) => ImportRowError.fromJson(e as Map<String, dynamic>))
        .toList(),
    preview: ((j['preview'] as List?) ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList(),
  );
}

class ImportRowError {
  final int row;
  final String message;
  const ImportRowError({required this.row, required this.message});
  factory ImportRowError.fromJson(Map<String, dynamic> j) => ImportRowError(
    row: (j['row'] as num?)?.toInt() ?? 0,
    message: (j['message'] ?? '').toString(),
  );
}

/// Result of `POST /v1/imports/:id/run` — the post-import summary.
class ImportResult {
  final int imported;
  final int updated;
  final int errored;
  final List<ImportRowError> errors;
  const ImportResult({
    required this.imported,
    required this.updated,
    required this.errored,
    this.errors = const [],
  });
  factory ImportResult.fromJson(Map<String, dynamic> j) => ImportResult(
    imported: (j['imported'] as num?)?.toInt() ?? 0,
    updated: (j['updated'] as num?)?.toInt() ?? 0,
    errored: (j['errored'] as num?)?.toInt() ?? 0,
    errors: ((j['errors'] as List?) ?? const [])
        .map((e) => ImportRowError.fromJson(e as Map<String, dynamic>))
        .toList(),
  );
}

/// One row of the import HISTORY (`GET /v1/imports`). `undoable` = a done import
/// (with rows added) still inside its 24h window.
class ImportRunSummary {
  final String id;
  final String fileName;
  final String status;
  final int total;
  final int imported;
  final int updated;
  final int errored;
  final bool undoable;
  final DateTime? createdAt;

  const ImportRunSummary({
    required this.id,
    required this.fileName,
    required this.status,
    required this.total,
    required this.imported,
    required this.updated,
    required this.errored,
    required this.undoable,
    this.createdAt,
  });

  factory ImportRunSummary.fromJson(Map<String, dynamic> j) {
    int n(Object? v) =>
        v is num ? v.toInt() : (v is String ? int.tryParse(v) ?? 0 : 0);
    return ImportRunSummary(
      id: (j['id'] ?? '').toString(),
      fileName: (j['file_name'] ?? 'Import').toString(),
      status: (j['status'] ?? '').toString(),
      total: n(j['rows_total']),
      imported: n(j['rows_imported']),
      updated: n(j['rows_updated']),
      errored: n(j['rows_errored']),
      undoable: j['undoable'] == true,
      createdAt: j['created_at'] == null
          ? null
          : DateTime.tryParse(j['created_at'].toString()),
    );
  }
}

class ImportFieldTarget {
  final String field;
  final String label;
  final bool required;
  final bool isDate;

  const ImportFieldTarget({
    required this.field,
    required this.label,
    this.required = false,
    this.isDate = false,
  });

  factory ImportFieldTarget.fromJson(Map<String, dynamic> j) =>
      ImportFieldTarget(
        field: (j['field'] ?? '').toString(),
        label: (j['label'] ?? j['field'] ?? '').toString(),
        required: j['required'] == true,
        isDate: j['date'] == true,
      );
}
