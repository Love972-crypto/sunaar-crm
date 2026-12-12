import 'api_client.dart';

/// One tab in a connected spreadsheet (from `GET /v1/social/google/spreadsheet`).
class GsTab {
  const GsTab({required this.title, this.gid, this.rows, this.cols});
  final String title;
  final int? gid;
  final int? rows;
  final int? cols;

  factory GsTab.fromJson(Map<String, dynamic> j) => GsTab(
    title: (j['title'] ?? '').toString(),
    gid: (j['gid'] as num?)?.toInt(),
    rows: (j['rows'] as num?)?.toInt(),
    cols: (j['cols'] as num?)?.toInt(),
  );
}

/// The tenant's bound sheet (summary shown on the Connect page).
class GsBinding {
  const GsBinding({
    required this.id,
    required this.spreadsheetId,
    required this.sheetTitle,
    required this.headerRow,
    required this.columnMap,
    required this.status,
    this.spreadsheetUrl,
    this.spreadsheetTitle,
    this.isDefault = false,
    this.columnCount = 0,
    this.lastSyncedAt,
    this.lastError,
    this.lastRowsRead = 0,
    this.lastLeadsAdded = 0,
    this.lastRowsSkipped = 0,
    this.lawfulBasisAckAt,
    this.outboundEnabled = false,
    this.outboundIncludeOwner = false,
    this.lastPushedAt,
    this.lastRowsPushed = 0,
    this.lastRowsUnmatched = 0,
    this.lastPushError,
  });

  final String id;
  final String spreadsheetId;
  final String? spreadsheetUrl;
  final String?
  spreadsheetTitle; // the file name (e.g. "Leads"), separate from the tab
  final bool isDefault; // the oldest binding — cosmetic "Default" chip
  final int columnCount; // mapped-column count (server-confirmed)
  final String sheetTitle; // the tab/worksheet title (e.g. "Sheet1")
  final int headerRow;
  final Map<String, String> columnMap;
  final String status; // active · paused · error

  /// Card label: `<File> — <Tab>` when the file title is known, else just the tab.
  String get displayTitle =>
      (spreadsheetTitle != null && spreadsheetTitle!.trim().isNotEmpty)
      ? '$spreadsheetTitle — $sheetTitle'
      : sheetTitle;
  final DateTime? lastSyncedAt;
  final String? lastError;
  final int lastRowsRead;
  final int lastLeadsAdded;
  final int lastRowsSkipped;
  final DateTime? lawfulBasisAckAt;
  // D117 outbound status mirror
  final bool outboundEnabled;
  final bool outboundIncludeOwner;
  final DateTime? lastPushedAt;
  final int lastRowsPushed;
  final int lastRowsUnmatched;
  final String? lastPushError;

  factory GsBinding.fromJson(Map<String, dynamic> j) => GsBinding(
    id: (j['id'] ?? '').toString(),
    spreadsheetId: (j['spreadsheet_id'] ?? '').toString(),
    spreadsheetUrl: j['spreadsheet_url']?.toString(),
    spreadsheetTitle: j['spreadsheet_title']?.toString(),
    isDefault: j['is_default'] == true,
    columnCount:
        (j['column_count'] as num?)?.toInt() ??
        (j['column_map'] is Map ? (j['column_map'] as Map).length : 0),
    sheetTitle: (j['sheet_title'] ?? '').toString(),
    headerRow: (j['header_row'] as num?)?.toInt() ?? 1,
    columnMap: j['column_map'] is Map
        ? (j['column_map'] as Map).map(
            (k, v) => MapEntry(k.toString(), v.toString()),
          )
        : const {},
    status: (j['status'] ?? 'active').toString(),
    lastSyncedAt: _date(j['last_synced_at']),
    lastError: j['last_error']?.toString(),
    lastRowsRead: (j['last_rows_read'] as num?)?.toInt() ?? 0,
    lastLeadsAdded: (j['last_leads_added'] as num?)?.toInt() ?? 0,
    lastRowsSkipped: (j['last_rows_skipped'] as num?)?.toInt() ?? 0,
    lawfulBasisAckAt: _date(j['lawful_basis_ack_at']),
    outboundEnabled: j['outbound_enabled'] == true,
    outboundIncludeOwner: j['outbound_include_owner'] == true,
    lastPushedAt: _date(j['last_pushed_at']),
    lastRowsPushed: (j['last_rows_pushed'] as num?)?.toInt() ?? 0,
    lastRowsUnmatched: (j['last_rows_unmatched'] as num?)?.toInt() ?? 0,
    lastPushError: j['last_push_error']?.toString(),
  );

  static DateTime? _date(Object? raw) =>
      raw is String && raw.isNotEmpty ? DateTime.tryParse(raw) : null;
}

/// Masked Google connection + binding state from `GET /v1/social/google`. Tokens are never returned.
class GsConnection {
  const GsConnection({
    required this.connected,
    required this.status,
    required this.accountEmail,
    required this.googleConfigured,
    required this.notMigrated,
    required this.pollIntervalSeconds,
    this.hasWriteScope = false,
    this.needsWriteScope = false,
    this.hasBrowseScope = false,
    this.outboundAvailable = false,
    this.googleClientId,
    this.pickerApiKey,
    this.pickerAvailable = false,
    this.bindings = const [],
  });

  final bool connected;
  final String? status; // active · token_expired · revoked · error
  final String? accountEmail;
  final bool
  googleConfigured; // server has GOOGLE_OAUTH_CLIENT_ID/SECRET + redirect uri
  final bool notMigrated;
  final int pollIntervalSeconds;
  final bool hasWriteScope; // D117 — the granted scope allows write-back
  final bool
  needsWriteScope; // D117 — connected but read-only → prompt a write-scope reconnect
  final bool
  hasBrowseScope; // Hybrid picker — the granted scope allows listing the account's sheets
  final bool
  outboundAvailable; // D117 — server-wide outbound switch (per-binding opt-in still required)
  final String?
  googleClientId; // OAuth Web client id (non-secret) — used to open the Google Picker
  final String?
  pickerApiKey; // Picker browser API key (non-secret, HTTP-referrer-restricted)
  final bool
  pickerAvailable; // both Picker keys configured server-side → the page can offer the Picker
  final List<GsBinding> bindings; // all connected sheets, oldest first

  /// Back-compat: the first (default) binding. Older call sites read a single `binding`.
  GsBinding? get binding => bindings.isEmpty ? null : bindings.first;

  factory GsConnection.fromResponse(Map<String, dynamic> data) {
    final g = (data['google'] as Map?)?.cast<String, dynamic>() ?? const {};
    // Prefer the `bindings` array; fall back to the legacy single `binding` so an older backend that
    // hasn't shipped the multi-sheet shape still renders one card.
    final raw = g['bindings'] is List
        ? (g['bindings'] as List)
        : (g['binding'] is Map ? [g['binding']] : const []);
    return GsConnection(
      connected: g['connected'] == true,
      status: g['status'] as String?,
      accountEmail: g['account_email'] as String?,
      googleConfigured: g['google_configured'] == true,
      notMigrated: g['not_migrated'] == true,
      pollIntervalSeconds: (g['poll_interval_seconds'] as num?)?.toInt() ?? 300,
      hasWriteScope: g['has_write_scope'] == true,
      needsWriteScope: g['needs_write_scope'] == true,
      hasBrowseScope: g['has_browse_scope'] == true,
      outboundAvailable: g['outbound_available'] == true,
      googleClientId: g['google_client_id'] as String?,
      pickerApiKey: g['picker_api_key'] as String?,
      pickerAvailable: g['picker_available'] == true,
      bindings: raw
          .whereType<Map>()
          .map((b) => GsBinding.fromJson(b.cast<String, dynamic>()))
          .toList(),
    );
  }
}

class GsOAuthStart {
  const GsOAuthStart({
    required this.authUrl,
    required this.redirectUri,
    required this.expiresIn,
  });
  final String authUrl;
  final String redirectUri;
  final int expiresIn;
  factory GsOAuthStart.fromJson(Map<String, dynamic> j) => GsOAuthStart(
    authUrl: (j['auth_url'] ?? '').toString(),
    redirectUri: (j['redirect_uri'] ?? '').toString(),
    expiresIn: (j['expires_in'] as num?)?.toInt() ?? 0,
  );
}

class GsSpreadsheet {
  const GsSpreadsheet({
    required this.spreadsheetId,
    this.title,
    this.tabs = const [],
  });
  final String spreadsheetId;
  final String? title;
  final List<GsTab> tabs;
  factory GsSpreadsheet.fromJson(Map<String, dynamic> j) => GsSpreadsheet(
    spreadsheetId: (j['spreadsheet_id'] ?? '').toString(),
    title: j['title']?.toString(),
    tabs: (j['tabs'] as List? ?? const [])
        .whereType<Map>()
        .map((t) => GsTab.fromJson(t.cast<String, dynamic>()))
        .where((t) => t.title.isNotEmpty)
        .toList(),
  );
}

/// One spreadsheet from the optional "Browse my sheets" picker (`GET /v1/social/google/sheets`).
class GsSheetItem {
  const GsSheetItem({required this.id, required this.name, required this.url});
  final String id;
  final String name;
  final String url;
  factory GsSheetItem.fromJson(Map<String, dynamic> j) => GsSheetItem(
    id: (j['id'] ?? '').toString(),
    name: (j['name'] ?? '').toString(),
    url: (j['url'] ?? '').toString(),
  );
}

/// Admin API for the Google Sheets lead-sync Connect page (Day 116). Backed by `/v1/social/google`
/// (super_admin/admin only). OAuth tokens are encrypted server-side; the GET never returns them.
class GoogleSheetsConnectApi {
  GoogleSheetsConnectApi(this._client);
  final ApiClient _client;

  Future<GsConnection> get() async {
    final res = await _client.dio.get('/v1/social/google');
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// [write] = the writable Sheets scope (push-back); [browse] = the Drive metadata scope (sheet
  /// picker). Both are re-consent add-ons — the default connect stays read-only + Drive-free.
  Future<GsOAuthStart> startOAuth({
    bool write = false,
    bool browse = false,
  }) async {
    final data = <String, dynamic>{};
    if (write) data['write'] = true;
    if (browse) data['browse'] = true;
    final res = await _client.dio.post(
      '/v1/social/google/oauth/start',
      data: data.isEmpty ? null : data,
    );
    return GsOAuthStart.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// PATCH the outbound (CRM→sheet) push-back toggle for ONE sheet. Throws a 409 `insufficient_scope`
  /// DioException when enabling on a read-only connection (the page then prompts a write-scope reconnect).
  Future<GsConnection> setOutbound({
    required String bindingId,
    required bool enabled,
    bool? includeOwner,
  }) async {
    final data = <String, dynamic>{'enabled': enabled};
    if (includeOwner != null) data['include_owner'] = includeOwner;
    final res = await _client.dio.patch(
      '/v1/social/google/binding/$bindingId/outbound',
      data: data,
    );
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// Pause / resume ONE sheet (paused sheets are skipped by the sync sweeper).
  Future<GsConnection> setPaused({
    required String bindingId,
    required bool paused,
  }) async {
    final res = await _client.dio.patch(
      '/v1/social/google/binding/$bindingId/pause',
      data: {'paused': paused},
    );
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// Remove ONE sheet (the Google account stays connected; other sheets keep syncing).
  Future<GsConnection> removeBinding(String bindingId) async {
    final res = await _client.dio.delete(
      '/v1/social/google/binding/$bindingId',
    );
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  Future<GsConnection> completeOAuth({required String resultId}) async {
    final res = await _client.dio.post(
      '/v1/social/google/oauth/complete',
      data: {'result_id': resultId},
    );
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  Future<GsSpreadsheet> spreadsheet(String url) async {
    final res = await _client.dio.get(
      '/v1/social/google/spreadsheet',
      queryParameters: {'url': url.trim()},
    );
    return GsSpreadsheet.fromJson((res.data as Map).cast<String, dynamic>());
  }

  Future<List<String>> headers({
    required String url,
    required String tab,
    int headerRow = 1,
  }) async {
    final res = await _client.dio.get(
      '/v1/social/google/headers',
      queryParameters: {'url': url.trim(), 'tab': tab, 'header_row': headerRow},
    );
    final data = (res.data as Map).cast<String, dynamic>();
    return (data['headers'] as List? ?? const [])
        .map((e) => e.toString())
        .toList();
  }

  /// Optional "Browse my sheets" picker — lists the connected account's spreadsheets (needs the Drive
  /// metadata scope). A 409 `needs_browse_scope` DioException means the page should prompt a browse
  /// reconnect (`startOAuth(browse: true)`).
  Future<List<GsSheetItem>> listSheets({String? query}) async {
    final res = await _client.dio.get(
      '/v1/social/google/sheets',
      queryParameters: {
        if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
      },
    );
    final data = (res.data as Map).cast<String, dynamic>();
    return (data['sheets'] as List? ?? const [])
        .whereType<Map>()
        .map((e) => GsSheetItem.fromJson(e.cast<String, dynamic>()))
        .where((s) => s.id.isNotEmpty)
        .toList();
  }

  Future<GsConnection> saveBinding({
    required String url,
    required String sheetTitle,
    required Map<String, String> columnMap,
    int headerRow = 1,
  }) async {
    final res = await _client.dio.post(
      '/v1/social/google/binding',
      data: {
        'spreadsheet_url': url.trim(),
        'sheet_title': sheetTitle,
        'header_row': headerRow,
        'column_map': columnMap,
        'lawful_basis_ack': true,
      },
    );
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// Sync ALL of the tenant's active sheets once (the page header "Sync now").
  Future<GsConnection> syncNow() async {
    final res = await _client.dio.post('/v1/social/google/sync-now');
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// Sync ONE specific sheet (the per-card "Sync now").
  Future<GsConnection> syncNowBinding(String bindingId) async {
    final res = await _client.dio.post(
      '/v1/social/google/sync-now',
      data: {'binding_id': bindingId},
    );
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  Future<GsConnection> disconnect() async {
    final res = await _client.dio.delete('/v1/social/google');
    return GsConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }
}
