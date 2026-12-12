import 'api_client.dart';

/// One agent's call-sync presence (Day 93, T3 — `GET /v1/calls/sync-health`).
///
/// [syncState] is the SERVER's honest classification, computed from the latest device's
/// server-stamped `last_seen_at`:
///   • `ok`    — phoned home within the staleness window (default 24h)
///   • `stale` — hasn't synced for longer than the window (may simply be on leave / a day off)
///   • `never` — has the app but no device has ever synced (the re-onboarding target)
class SyncHealthAgent {
  const SyncHealthAgent({
    required this.userId,
    required this.name,
    required this.syncState,
    this.empCode,
    this.mobile,
    this.branchId,
    this.branchName,
    this.lastSeenAt,
    this.lastSuccessAt,
    this.lastStatus,
    this.appVersion,
    this.platform,
  });

  final String userId;
  final String name;

  /// Employee identity — the agent's stable employee code
  /// (e.g. `EMP-0421`), when assigned. Null when absent (older servers / no code).
  final String? empCode;

  final String syncState; // 'ok' | 'stale' | 'never'
  final String? mobile;
  final String? branchId;
  final String? branchName;
  final DateTime? lastSeenAt;
  final DateTime? lastSuccessAt;
  final String? lastStatus;
  final String? appVersion;
  final String? platform;

  bool get needsAttention => syncState != 'ok';

  factory SyncHealthAgent.fromJson(Map<dynamic, dynamic> json) {
    DateTime? readDate(String key) {
      final raw = json[key];
      if (raw is! String || raw.trim().isEmpty) return null;
      return DateTime.tryParse(raw);
    }

    String? str(String key) {
      final v = json[key];
      if (v == null) return null;
      final s = v.toString().trim();
      return s.isEmpty ? null : s;
    }

    final state = str('sync_state') ?? 'never';
    return SyncHealthAgent(
      userId: str('user_id') ?? '',
      name: str('name') ?? 'Unnamed agent',
      empCode: str('emp_code'),
      syncState: state,
      mobile: str('mobile'),
      branchId: str('branch_id'),
      branchName: str('branch_name'),
      lastSeenAt: readDate('last_seen_at'),
      lastSuccessAt: readDate('last_success_at'),
      lastStatus: str('last_status'),
      appVersion: str('app_version'),
      platform: str('platform'),
    );
  }
}

/// Tenant-wide (or branch-scoped) counts for the sync-health summary banner + dashboard badge.
class SyncHealthSummary {
  const SyncHealthSummary({
    required this.total,
    required this.ok,
    required this.stale,
    required this.never,
  });

  final int total;
  final int ok;
  final int stale;
  final int never;

  /// Agents the admin may want to nudge (stale + never). Drives the dashboard badge count.
  int get needsAttention => stale + never;

  static const empty = SyncHealthSummary(total: 0, ok: 0, stale: 0, never: 0);

  factory SyncHealthSummary.fromJson(Map<dynamic, dynamic> json) {
    int n(String key) {
      final v = json[key];
      return v is int ? v : int.tryParse('${v ?? 0}') ?? 0;
    }

    return SyncHealthSummary(
      total: n('total'),
      ok: n('ok'),
      stale: n('stale'),
      never: n('never'),
    );
  }
}

class SyncHealthResult {
  const SyncHealthResult({
    required this.summary,
    required this.agents,
    required this.staleHours,
  });

  final SyncHealthSummary summary;
  final List<SyncHealthAgent> agents;
  final int staleHours;
}

// ── Day 95 (T2) — recording match rate ──────────────────────────────────────
int _asInt(Object? v) => v is int ? v : int.tryParse('${v ?? 0}') ?? 0;
// Like _asInt but preserves null (e.g. retention "kept indefinitely" vs a numeric window).
int? _asIntOrNull(Object? v) {
  if (v == null) return null;
  if (v is num) return v.toInt();
  return int.tryParse(v.toString().trim());
}

String? _asStr(Object? v) {
  if (v == null) return null;
  final s = v.toString().trim();
  return s.isEmpty ? null : s;
}

/// One branch's recording match rate. [eligible] = answered calls that COULD carry a recording
/// (incoming/outgoing, ≥3s) in the window; [matched] = those with an active recording.
class RecordingStatsBranch {
  const RecordingStatsBranch({
    this.branchId,
    this.branchName,
    required this.eligible,
    required this.matched,
  });

  final String? branchId;
  final String? branchName;
  final int eligible;
  final int matched;

  /// null when there are no eligible calls yet → render "no data", never a misleading 0%.
  double? get matchRate => eligible == 0 ? null : matched / eligible;

  factory RecordingStatsBranch.fromJson(Map<dynamic, dynamic> j) =>
      RecordingStatsBranch(
        branchId: _asStr(j['branch_id']),
        branchName: _asStr(j['branch_name']),
        eligible: _asInt(j['eligible']),
        matched: _asInt(j['matched']),
      );
}

/// Recording upload-pipeline counts (surfaced separately so upload failures don't distort the
/// match rate). A non-zero [failed]/[pending] is an ops signal, not a user-facing KPI.
class RecordingPipeline {
  const RecordingPipeline({
    required this.active,
    required this.pending,
    required this.failed,
    required this.deleted,
  });

  final int active;
  final int pending;
  final int failed;
  final int deleted;

  static const empty = RecordingPipeline(
    active: 0,
    pending: 0,
    failed: 0,
    deleted: 0,
  );

  factory RecordingPipeline.fromJson(Map<dynamic, dynamic> j) =>
      RecordingPipeline(
        active: _asInt(j['active']),
        pending: _asInt(j['pending']),
        failed: _asInt(j['failed']),
        deleted: _asInt(j['deleted']),
      );
}

/// `GET /v1/calls/recording-stats` result (T2). Per-branch breakdown plus a tenant/branch total.
class RecordingStatsResult {
  const RecordingStatsResult({
    required this.windowDays,
    required this.scope,
    required this.eligible,
    required this.matched,
    required this.branches,
    required this.pipeline,
  });

  final int windowDays;
  final String scope; // 'tenant' | 'branch'
  final int eligible;
  final int matched;
  final List<RecordingStatsBranch> branches;
  final RecordingPipeline pipeline;

  /// null when there are no eligible calls in the window → "no data", never a misleading 0%.
  double? get matchRate => eligible == 0 ? null : matched / eligible;

  factory RecordingStatsResult.fromJson(Map<dynamic, dynamic> j) {
    final summary = (j['summary'] as Map?) ?? const {};
    final branches = ((j['branches'] as List?) ?? const [])
        .whereType<Map>()
        .map(RecordingStatsBranch.fromJson)
        .toList();
    final win = _asInt(j['window_days']);
    return RecordingStatsResult(
      windowDays: win == 0 ? 30 : win,
      scope: _asStr(j['scope']) ?? 'tenant',
      eligible: _asInt(summary['eligible']),
      matched: _asInt(summary['matched']),
      branches: branches,
      pipeline: RecordingPipeline.fromJson((j['pipeline'] as Map?) ?? const {}),
    );
  }
}

/// `GET /v1/calls/storage-summary` result (T3) — this tenant's call-recording storage use.
class StorageSummary {
  const StorageSummary({
    required this.r2Configured,
    required this.recordingCount,
    required this.totalBytes,
    required this.unsizedCount,
    this.retentionDays,
  });

  final bool r2Configured;
  final int recordingCount;
  final int totalBytes;

  /// Active recordings with a NULL size (client never reported one) → the total is approximate.
  final int unsizedCount;

  /// Day 97 — how many days recordings are kept before auto-deletion, or null when this tenant
  /// is exempt (e.g. regulated industries) and recordings are retained indefinitely.
  final int? retentionDays;

  factory StorageSummary.fromJson(Map<dynamic, dynamic> j) => StorageSummary(
    r2Configured: j['r2_configured'] == true,
    recordingCount: _asInt(j['recording_count']),
    totalBytes: _asInt(j['total_bytes']),
    unsizedCount: _asInt(j['unsized_count']),
    retentionDays: _asIntOrNull(j['recording_retention_days']),
  );
}

/// One installation/pipeline heartbeat from the native reliability coordinator.
/// Pipelines remain independent so a late OEM recording can never make call
/// metadata or movement collection appear broken.
class MobilePipelineHealth {
  const MobilePipelineHealth({
    required this.deviceInstallId,
    required this.pipeline,
    required this.backlogCount,
    required this.batteryRestricted,
    this.dataSaverBlocked = false,
    this.backgroundRestricted = false,
    this.userId,
    this.userName,
    this.empCode,
    this.heartbeatAt,
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.statusCode,
    this.oldestPendingAt,
    this.backlogAgeSeconds,
    this.reasonCode,
    this.permissionState,
    this.providerState,
    this.workerStopReason,
    this.tokenExpiresAt,
    this.appVersion,
    this.apiVersion,
    this.bootGeneration,
    this.platform,
  });

  final String deviceInstallId;
  final String pipeline;
  final String? userId;
  final String? userName;
  final String? empCode;
  final DateTime? heartbeatAt;
  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;
  final String? statusCode;
  final int backlogCount;
  final DateTime? oldestPendingAt;
  final int? backlogAgeSeconds;
  final String? reasonCode;
  final String? permissionState;

  /// NOT "Android battery Restricted mode". The native reporter sets this from
  /// `!isIgnoringBatteryOptimizations`, i.e. the app is simply not exempt from battery
  /// optimisation — Android's normal **Optimized** state, true on almost every healthy phone.
  /// Informational only; the hard blocker is [backgroundRestricted] (audit 26-Aug-2026, P1-9).
  final bool batteryRestricted;

  /// Data Saver is ON and the active network is metered, so Android blocks EVERY background
  /// request for the app — sync stalls invisibly. Returned by `/v1/mobile/devices/health` and
  /// previously discarded by this model (audit 26-Aug-2026, P1-22).
  final bool dataSaverBlocked;

  /// App Info -> Battery -> **Restricted**: Android blocks background execution outright. This is
  /// the hard blocker, and it was also being discarded (audit 26-Aug-2026, P1-22).
  final bool backgroundRestricted;
  final String? providerState;
  final String? workerStopReason;
  final DateTime? tokenExpiresAt;
  final String? appVersion;
  final String? apiVersion;
  final int? bootGeneration;
  final String? platform;

  bool get isHealthy => const {
    'healthy',
    'ok',
    'idle',
    'running',
  }.contains(statusCode?.toLowerCase());

  String get pipelineLabel => switch (pipeline) {
    'call_metadata' => 'Call metadata',
    'recording_upload' => 'Recording upload',
    'movement_collection' => 'Movement collection',
    'movement_upload' => 'Movement upload',
    _ => pipeline.replaceAll('_', ' '),
  };

  factory MobilePipelineHealth.fromJson(Map<dynamic, dynamic> json) {
    DateTime? date(String key) {
      final value = _asStr(json[key]);
      return value == null ? null : DateTime.tryParse(value);
    }

    return MobilePipelineHealth(
      deviceInstallId: _asStr(json['device_install_id']) ?? '',
      pipeline: _asStr(json['pipeline']) ?? 'unknown',
      userId: _asStr(json['user_id']),
      userName: _asStr(json['user_name']),
      empCode: _asStr(json['emp_code']),
      heartbeatAt: date('heartbeat_at'),
      lastAttemptAt: date('last_attempt_at'),
      lastSuccessAt: date('last_success_at'),
      statusCode: _asStr(json['status_code']),
      backlogCount: _asInt(json['backlog_count']),
      oldestPendingAt: date('oldest_pending_at'),
      backlogAgeSeconds: json['backlog_age_seconds'] == null
          ? null
          : _asInt(json['backlog_age_seconds']),
      reasonCode: _asStr(json['reason_code']),
      permissionState: _asStr(json['permission_state']),
      batteryRestricted: json['battery_restricted'] == true,
      dataSaverBlocked: json['data_saver_blocked'] == true,
      backgroundRestricted: json['background_restricted'] == true,
      providerState: _asStr(json['provider_state']),
      workerStopReason: _asStr(json['worker_stop_reason']),
      tokenExpiresAt: date('token_expires_at'),
      appVersion: _asStr(json['app_version']),
      apiVersion: _asStr(json['api_version']),
      bootGeneration: json['boot_generation'] == null
          ? null
          : _asInt(json['boot_generation']),
      platform: _asStr(json['platform']),
    );
  }
}

class MobilePipelineHealthResult {
  const MobilePipelineHealthResult(this.items);

  final List<MobilePipelineHealth> items;
}

/// Typed wrapper over the Day-93/95 admin call-reliability endpoints (src/routes/calls.js). All
/// I/O flows through [ApiClient], so the bearer-token + 401→refresh interceptor applies. A 503
/// `not_migrated` (before the relevant migration runs) surfaces as a DioException the page maps
/// to a setup state.
class SyncHealthApi {
  SyncHealthApi(this._client);
  final ApiClient _client;

  /// `GET /v1/calls/sync-health[?branch_id=]` — admin/super_admin/manager. manager
  /// is server-force-scoped to their own branch; the optional [branchId] only narrows an admin.
  Future<SyncHealthResult> fetch({String? branchId}) async {
    final res = await _client.dio.get(
      '/v1/calls/sync-health',
      queryParameters: {
        if (branchId != null && branchId.trim().isNotEmpty)
          'branch_id': branchId.trim(),
      },
    );
    final data = res.data as Map<String, dynamic>;
    final agents = ((data['agents'] as List?) ?? const [])
        .whereType<Map>()
        .map(SyncHealthAgent.fromJson)
        .toList();
    return SyncHealthResult(
      summary: SyncHealthSummary.fromJson(
        (data['summary'] as Map?) ?? const {},
      ),
      agents: agents,
      staleHours: (data['stale_hours'] as num?)?.toInt() ?? 24,
    );
  }

  /// `GET /v1/calls/recording-stats[?branch_id=]` — recording match rate (T2). Same RBAC as
  /// [fetch]; manager is server-force-scoped to their own branch.
  Future<RecordingStatsResult> fetchRecordingStats({String? branchId}) async {
    final res = await _client.dio.get(
      '/v1/calls/recording-stats',
      queryParameters: {
        if (branchId != null && branchId.trim().isNotEmpty)
          'branch_id': branchId.trim(),
      },
    );
    return RecordingStatsResult.fromJson(res.data as Map<String, dynamic>);
  }

  /// `GET /v1/calls/storage-summary` — this tenant's call-recording storage use (T3).
  /// super_admin/admin only.
  Future<StorageSummary> fetchStorageSummary() async {
    final res = await _client.dio.get('/v1/calls/storage-summary');
    return StorageSummary.fromJson(res.data as Map<String, dynamic>);
  }

  /// Canonical call + movement native pipeline health. The server applies
  /// tenant/branch/self scope; [userId] can only narrow that authorized scope.
  Future<MobilePipelineHealthResult> fetchMobilePipelineHealth({
    String? userId,
  }) async {
    final res = await _client.dio.get(
      '/v1/mobile/devices/health',
      queryParameters: {
        if (userId != null && userId.trim().isNotEmpty)
          'user_id': userId.trim(),
      },
    );
    final data = res.data as Map<String, dynamic>;
    final items = ((data['items'] as List?) ?? const <Object?>[])
        .whereType<Map>()
        .map(MobilePipelineHealth.fromJson)
        .toList(growable: false);
    return MobilePipelineHealthResult(items);
  }
}
