import 'api_client.dart';

// ============================================================================
// Custom (saved) lead reports (Day 176) — admin builder over /v1/saved-reports. The user picks columns
// + filters + an optional group-by from a server CATALOG; the backend builds injection-safe SQL. A run
// returns a tabular result the page renders + exports.
// ============================================================================

/// One column the builder can use (from GET /catalog). [enumVals] is non-null for enum columns.
class CatalogColumn {
  const CatalogColumn({
    required this.key,
    required this.label,
    required this.type,
    required this.groupable,
    required this.ops,
    required this.enumVals,
  });

  final String key;
  final String label;
  final String type; // text | enum | number | date
  final bool groupable;
  final List<String> ops;
  final List<String>? enumVals;

  factory CatalogColumn.fromJson(Map<String, dynamic> j) => CatalogColumn(
    key: (j['key'] ?? '').toString(),
    label: (j['label'] ?? '').toString(),
    type: (j['type'] ?? 'text').toString(),
    groupable: j['groupable'] == true,
    ops: (j['ops'] as List? ?? const []).map((e) => e.toString()).toList(),
    enumVals: j['enumVals'] == null
        ? null
        : (j['enumVals'] as List).map((e) => e.toString()).toList(),
  );
}

/// One filter row in a definition. [value] is a String, or a list of strings for the 'in' op.
class ReportFilter {
  ReportFilter({required this.column, required this.op, required this.value});

  String column;
  String op;
  Object value;

  Map<String, dynamic> toJson() => {'column': column, 'op': op, 'value': value};

  factory ReportFilter.fromJson(Map<String, dynamic> j) => ReportFilter(
    column: (j['column'] ?? '').toString(),
    op: (j['op'] ?? 'eq').toString(),
    value: j['value'] is List
        ? (j['value'] as List).map((e) => e.toString()).toList()
        : (j['value'] ?? '').toString(),
  );
}

class SavedReport {
  const SavedReport({
    required this.id,
    required this.name,
    required this.columns,
    required this.filters,
    required this.groupBy,
  });

  final String id;
  final String name;
  final List<String> columns;
  final List<ReportFilter> filters;
  final String? groupBy;

  factory SavedReport.fromJson(Map<String, dynamic> j) => SavedReport(
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    columns: (j['columns'] as List? ?? const [])
        .map((e) => e.toString())
        .toList(),
    filters: (j['filters'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => ReportFilter.fromJson(e.cast<String, dynamic>()))
        .toList(),
    groupBy: j['group_by']?.toString(),
  );
}

/// A run result — the output [columns] (key/label/type) + the [rows] (each a key→value map).
class ReportRunResult {
  const ReportRunResult({
    required this.columns,
    required this.rows,
    required this.grouped,
  });

  final List<CatalogColumn>
  columns; // reuses the shape (key/label/type); ops/enum unused here
  final List<Map<String, dynamic>> rows;
  final bool grouped;

  factory ReportRunResult.fromJson(Map<String, dynamic> j) => ReportRunResult(
    columns: (j['columns'] as List? ?? const [])
        .whereType<Map>()
        .map(
          (e) => CatalogColumn(
            key: (e['key'] ?? '').toString(),
            label: (e['label'] ?? '').toString(),
            type: (e['type'] ?? 'text').toString(),
            groupable: false,
            ops: const [],
            enumVals: null,
          ),
        )
        .toList(),
    rows: (j['rows'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => e.cast<String, dynamic>())
        .toList(),
    grouped: j['grouped'] == true,
  );
}

class SavedReportApi {
  SavedReportApi(this._client);
  final ApiClient _client;

  Future<List<CatalogColumn>> catalog() async {
    final res = await _client.dio.get('/v1/saved-reports/catalog');
    return ((res.data as Map)['columns'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => CatalogColumn.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  Future<List<SavedReport>> list() async {
    final res = await _client.dio.get('/v1/saved-reports');
    return ((res.data as Map)['reports'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => SavedReport.fromJson(e.cast<String, dynamic>()))
        .toList();
  }

  Map<String, dynamic> _def(
    List<String> columns,
    List<ReportFilter> filters,
    String? groupBy,
  ) => {
    'columns': columns,
    'filters': filters.map((f) => f.toJson()).toList(),
    if (groupBy != null && groupBy.isNotEmpty) 'group_by': groupBy,
  };

  Future<ReportRunResult> run({
    required List<String> columns,
    required List<ReportFilter> filters,
    String? groupBy,
  }) async {
    final res = await _client.dio.post(
      '/v1/saved-reports/run',
      data: _def(columns, filters, groupBy),
    );
    return ReportRunResult.fromJson((res.data as Map).cast<String, dynamic>());
  }

  Future<ReportRunResult> runSaved(String id) async {
    final res = await _client.dio.post('/v1/saved-reports/$id/run');
    return ReportRunResult.fromJson((res.data as Map).cast<String, dynamic>());
  }

  Future<SavedReport> create({
    required String name,
    required List<String> columns,
    required List<ReportFilter> filters,
    String? groupBy,
  }) async {
    final res = await _client.dio.post(
      '/v1/saved-reports',
      data: {'name': name, ..._def(columns, filters, groupBy)},
    );
    return SavedReport.fromJson(
      ((res.data as Map)['report'] as Map).cast<String, dynamic>(),
    );
  }

  Future<void> delete(String id) async {
    await _client.dio.delete('/v1/saved-reports/$id');
  }
}
