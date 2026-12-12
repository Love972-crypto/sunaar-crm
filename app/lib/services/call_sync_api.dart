import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart' show DioException, Options;
import 'package:file_selector/file_selector.dart' show XFile;
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/device_call_log.dart';
import '../models/tenant_settings.dart';
import 'api_client.dart';
import 'call_log_bridge.dart';

/// Day 96 — recordings at or under this size take the proven single-PUT handshake;
/// above it they upload via resumable multipart (bounded part reads, no whole-file
/// buffer in RAM). MUST stay in sync with r2.js MULTIPART_THRESHOLD_BYTES on the server,
/// which re-validates and rejects an under-threshold file sent to the multipart endpoint.
const int _kMultipartThresholdBytes = 10 * 1024 * 1024;
const Duration _kRecordingUploadTimeout = Duration(seconds: 90);
const Duration _kRecordingStableAge = Duration(seconds: 10);
const Duration _kRecordingSizeRecheckDelay = Duration(milliseconds: 350);
Future<String?>? _appVersionFuture;

enum NativeCallSyncReconcileStatus { success, supportedFailure, unsupported }

/// Typed native bridge outcome used to keep the native outbox as the sole
/// writer whenever the installed Android build supports it. A bridge that is
/// present but rejects/fails must never be confused with an older build that
/// has no bridge and is eligible for the temporary Dart compatibility path.
class NativeCallSyncReconcileResult {
  const NativeCallSyncReconcileResult._(this.status);

  static const success = NativeCallSyncReconcileResult._(
    NativeCallSyncReconcileStatus.success,
  );
  static const supportedFailure = NativeCallSyncReconcileResult._(
    NativeCallSyncReconcileStatus.supportedFailure,
  );
  static const unsupported = NativeCallSyncReconcileResult._(
    NativeCallSyncReconcileStatus.unsupported,
  );

  final NativeCallSyncReconcileStatus status;

  bool get succeeded => status == NativeCallSyncReconcileStatus.success;
  bool get canUseLegacyFallback =>
      status == NativeCallSyncReconcileStatus.unsupported;
}

Future<String?> _loadAppVersion() => _appVersionFuture ??= (() async {
  try {
    final info = await PackageInfo.fromPlatform();
    final version = info.version.trim();
    final build = info.buildNumber.trim();
    final value = build.isEmpty ? version : '$version+$build';
    return value.isEmpty ? null : value.substring(0, min(value.length, 40));
  } catch (_) {
    return null;
  }
})();

/// A call the server synced whose matched recording is safe to upload (passed every gate).
/// `callId` is the server call_log id (used in the upload-url route); `deviceCallId` maps back
/// to the on-device [DeviceCallLog] that holds the local recording file path + metadata.
class PendingRecording {
  const PendingRecording({required this.callId, required this.deviceCallId});

  final String callId;
  final String deviceCallId;

  static PendingRecording? fromJsonOrNull(Object? raw) {
    if (raw is! Map) return null;
    final callId = (raw['call_id']?.toString() ?? '').trim();
    final deviceCallId = (raw['device_call_id']?.toString() ?? '').trim();
    if (callId.isEmpty || deviceCallId.isEmpty) return null;
    return PendingRecording(callId: callId, deviceCallId: deviceCallId);
  }
}

/// Outcome of an upload pass over the pending recordings.
class RecordingUploadSummary {
  const RecordingUploadSummary({
    required this.uploaded,
    required this.skipped,
    required this.failed,
  });

  final int uploaded;
  final int skipped;
  final int failed;

  static const zero = RecordingUploadSummary(
    uploaded: 0,
    skipped: 0,
    failed: 0,
  );
}

class CallSyncResult {
  const CallSyncResult({
    required this.received,
    required this.inserted,
    required this.deduped,
    required this.matchedCustomers,
    required this.createdLeads,
    required this.skippedInvalidNumbers,
    required this.skippedPrivateNumbers,
    required this.skippedLeadLimit,
    required this.skippedDisclosureShort,
    required this.skippedDisclosureMetadata,
    this.pendingRecordings = const [],
  });

  final int received;
  final int inserted;
  final int deduped;
  final int matchedCustomers;
  final int createdLeads;
  final int skippedInvalidNumbers;
  final int skippedPrivateNumbers;
  final int skippedLeadLimit;
  final int skippedDisclosureShort;
  final int skippedDisclosureMetadata;

  /// Server-synced calls whose recording is ready to upload. NOT persisted in the snapshot —
  /// it is a transient, per-response field driving the upload pass.
  final List<PendingRecording> pendingRecordings;

  factory CallSyncResult.fromJson(Map<dynamic, dynamic> json) {
    int read(String key) {
      final value = json[key];
      if (value is int) return value;
      return int.tryParse('${value ?? 0}') ?? 0;
    }

    final pending = json['pending_recordings'];
    return CallSyncResult(
      received: read('received'),
      inserted: read('inserted'),
      deduped: read('deduped'),
      matchedCustomers: read('matched_customers'),
      createdLeads: read('created_leads'),
      skippedInvalidNumbers: read('skipped_invalid_numbers'),
      skippedPrivateNumbers: read('skipped_private_numbers'),
      skippedLeadLimit: read('skipped_lead_limit'),
      skippedDisclosureShort: read('skipped_disclosure_short'),
      skippedDisclosureMetadata: read('skipped_disclosure_metadata'),
      pendingRecordings: pending is List
          ? pending
                .map(PendingRecording.fromJsonOrNull)
                .whereType<PendingRecording>()
                .toList(growable: false)
          : const [],
    );
  }

  Map<String, Object> toJson() => {
    'received': received,
    'inserted': inserted,
    'deduped': deduped,
    'matched_customers': matchedCustomers,
    'created_leads': createdLeads,
    'skipped_invalid_numbers': skippedInvalidNumbers,
    'skipped_private_numbers': skippedPrivateNumbers,
    'skipped_lead_limit': skippedLeadLimit,
    'skipped_disclosure_short': skippedDisclosureShort,
    'skipped_disclosure_metadata': skippedDisclosureMetadata,
  };

  int get skipped =>
      skippedInvalidNumbers +
      skippedPrivateNumbers +
      skippedLeadLimit +
      skippedDisclosureShort +
      skippedDisclosureMetadata;

  CallSyncResult merge(CallSyncResult other) => CallSyncResult(
    received: received + other.received,
    inserted: inserted + other.inserted,
    deduped: deduped + other.deduped,
    matchedCustomers: matchedCustomers + other.matchedCustomers,
    createdLeads: createdLeads + other.createdLeads,
    skippedInvalidNumbers: skippedInvalidNumbers + other.skippedInvalidNumbers,
    skippedPrivateNumbers: skippedPrivateNumbers + other.skippedPrivateNumbers,
    skippedLeadLimit: skippedLeadLimit + other.skippedLeadLimit,
    skippedDisclosureShort:
        skippedDisclosureShort + other.skippedDisclosureShort,
    skippedDisclosureMetadata:
        skippedDisclosureMetadata + other.skippedDisclosureMetadata,
    pendingRecordings: [...pendingRecordings, ...other.pendingRecordings],
  );

  static const zero = CallSyncResult(
    received: 0,
    inserted: 0,
    deduped: 0,
    matchedCustomers: 0,
    createdLeads: 0,
    skippedInvalidNumbers: 0,
    skippedPrivateNumbers: 0,
    skippedLeadLimit: 0,
    skippedDisclosureShort: 0,
    skippedDisclosureMetadata: 0,
  );
}

class CallSyncSnapshot {
  const CallSyncSnapshot({
    this.lastAttemptAt,
    this.lastSuccessAt,
    this.nextRetryAt,
    this.highWaterDateMs,
    this.failureCount = 0,
    this.lastError,
    this.lastResult,
    this.syncedDeviceCallIds = const [],
    this.uploadedRecordingDeviceIds = const [],
  });

  final DateTime? lastAttemptAt;
  final DateTime? lastSuccessAt;
  final DateTime? nextRetryAt;
  final int? highWaterDateMs;
  final int failureCount;
  final String? lastError;
  final CallSyncResult? lastResult;
  final List<String> syncedDeviceCallIds;

  /// device_call_ids whose recording file has already been uploaded to R2 — so a re-sync
  /// (which re-offers the same recordings) never re-uploads. Capped like syncedDeviceCallIds.
  final List<String> uploadedRecordingDeviceIds;

  bool get hasSucceeded => lastSuccessAt != null;

  bool retryBlocked(DateTime now) {
    final next = nextRetryAt;
    return next != null && next.isAfter(now);
  }

  static const empty = CallSyncSnapshot();

  factory CallSyncSnapshot.fromJson(Map<dynamic, dynamic> json) {
    DateTime? readDate(String key) {
      final raw = json[key];
      if (raw is! String || raw.trim().isEmpty) return null;
      return DateTime.tryParse(raw);
    }

    final result = json['last_result'];
    final failures = json['failure_count'];
    final highWater = json['high_water_date_ms'];
    final syncedIds = json['synced_device_call_ids'];
    final uploadedIds = json['uploaded_recording_device_ids'];
    List<String> stringList(Object? raw) => raw is List
        ? raw
              .map((id) => id?.toString().trim() ?? '')
              .where((id) => id.isNotEmpty)
              .toList(growable: false)
        : const [];
    return CallSyncSnapshot(
      lastAttemptAt: readDate('last_attempt_at'),
      lastSuccessAt: readDate('last_success_at'),
      nextRetryAt: readDate('next_retry_at'),
      highWaterDateMs: highWater is int
          ? highWater
          : int.tryParse('${highWater ?? ''}'),
      failureCount: failures is int
          ? failures
          : int.tryParse('${failures ?? 0}') ?? 0,
      lastError: (json['last_error'] as String?)?.trim(),
      lastResult: result is Map ? CallSyncResult.fromJson(result) : null,
      syncedDeviceCallIds: stringList(syncedIds),
      uploadedRecordingDeviceIds: stringList(uploadedIds),
    );
  }

  Map<String, Object?> toJson() => {
    'last_attempt_at': lastAttemptAt?.toIso8601String(),
    'last_success_at': lastSuccessAt?.toIso8601String(),
    'next_retry_at': nextRetryAt?.toIso8601String(),
    'high_water_date_ms': highWaterDateMs,
    'failure_count': failureCount,
    'last_error': lastError,
    'last_result': lastResult?.toJson(),
    'synced_device_call_ids': syncedDeviceCallIds,
    'uploaded_recording_device_ids': uploadedRecordingDeviceIds,
  };
}

/// Server-confirmed sync diagnostic for the signed-in agent (`GET /v1/calls/sync-status`, Day 93).
/// [syncedCallCount] is "calls Anvatrix has captured" for this agent, sourced from the server so
/// it never disagrees with the admin view or resets on reinstall.
class SyncStatus {
  const SyncStatus({
    required this.syncedCallCount,
    this.recordedDeviceCallIds = const <String>{},
    this.firstCallAt,
    this.lastSeenAt,
    this.lastSuccessAt,
    this.lastStatus,
  });

  final int syncedCallCount;

  /// device_call_ids of the agent's calls that own a SERVER-confirmed active recording
  /// (2026-07-22): the Call-logs Recordings KPI unions these with local scanner matches so
  /// the phone shows what Anvatrix actually HAS, even when the on-device scan degrades.
  final Set<String> recordedDeviceCallIds;

  /// Earliest synced call the server holds for this agent (2026-07-23) — the reinstall
  /// detector: history OLDER than this device's install cutoff proves the cutoff is a
  /// reinstall artefact and must heal back to 0. Null when the agent has never synced.
  final DateTime? firstCallAt;
  final DateTime? lastSeenAt;
  final DateTime? lastSuccessAt;
  final String? lastStatus;

  factory SyncStatus.fromJson(Map<dynamic, dynamic> json) {
    DateTime? readDate(String key) {
      final raw = json[key];
      if (raw is! String || raw.trim().isEmpty) return null;
      return DateTime.tryParse(raw);
    }

    final count = json['synced_call_count'];
    final recorded = json['recorded_device_call_ids'];
    return SyncStatus(
      syncedCallCount: count is int
          ? count
          : int.tryParse('${count ?? 0}') ?? 0,
      recordedDeviceCallIds: recorded is List
          ? {
              for (final id in recorded)
                if (id is String && id.trim().isNotEmpty) id,
            }
          : const <String>{},
      firstCallAt: readDate('first_call_at'),
      lastSeenAt: readDate('last_seen_at'),
      lastSuccessAt: readDate('last_success_at'),
      lastStatus: (json['last_status'] as String?)?.trim(),
    );
  }
}

class CallSyncApi {
  CallSyncApi(
    this._client, [
    this._scopeKeyProvider,
    this._accessTokenProvider,
    CallLogBridge? callLogBridge,
  ]) : _callLogBridge = callLogBridge ?? const CallLogBridge();

  static const int _chunkSize = 500;
  static const String _snapshotPrefix = 'anvatrix.call_sync.snapshot';

  /// Expand-only rollout gate selecting the native V1 or V2 wire protocol.
  /// Native remains the sole writer on current Android builds in either mode.
  static const bool nativeV2Enabled = bool.fromEnvironment(
    'CALL_SYNC_V2_ENABLED',
    defaultValue: false,
  );
  // Install-collection cutoff (epoch ms). A fresh agent starts at the beginning of enrolment day
  // and never uploads older phone history. The authoritative value is tenant:user+device scoped;
  // the unscoped key is only the current-session mirror consumed by the native worker. 0 means an
  // existing agent whose sync history already governs what is due.
  static const String _installCutoffKey =
      'anvatrix.call_sync.install_cutoff_ms';
  static const String _installCutoffPrefix =
      'anvatrix.call_sync.install_cutoff';
  // DPDP §10.4 disclosure attestations, keyed by device_call_id. Stored separately from the sync
  // snapshot (which is reset on success/failure paths) so an attestation is never wiped by a sync
  // outcome. Same scope+device scoping as the snapshot, and capped the same way.
  static const String _attestationPrefix =
      'anvatrix.call_disclosure.attestations';
  static const int _attestationCap = 5000;

  final ApiClient _client;
  final String Function()? _scopeKeyProvider;
  final String? Function()? _accessTokenProvider;
  final CallLogBridge _callLogBridge;

  // SharedPreferences has no atomic read-modify-write primitive. Foreground page, resume
  // scheduler and recording uploader can finish near-simultaneously, so serialize mutations.
  Future<void> _snapshotMutationTail = Future<void>.value();
  Future<void> _attestationMutationTail = Future<void>.value();
  Future<String>? _deviceInstallIdInFlight;

  Future<
    ({
      String snapshotKey,
      String attestationKey,
      String cutoffKey,
      String safeScope,
    })
  >
  _captureLocalKeys() async {
    // Capture synchronously before the first await. A logout/login during the device-id lookup
    // must not redirect the rest of this operation into the next employee's local namespace.
    final rawScope = _scopeKeyProvider?.call().trim();
    final safeScope =
        (rawScope == null || rawScope.isEmpty ? 'anonymous' : rawScope)
            .replaceAll(RegExp(r'[^a-zA-Z0-9_.:-]+'), '_');
    final deviceId = (await _deviceInstallId()).replaceAll(
      RegExp(r'[^a-zA-Z0-9_.:-]+'),
      '_',
    );
    return (
      snapshotKey: '$_snapshotPrefix.$safeScope.$deviceId',
      attestationKey: '$_attestationPrefix.$safeScope.$deviceId',
      cutoffKey: '$_installCutoffPrefix.$safeScope.$deviceId',
      safeScope: safeScope,
    );
  }

  String? _captureAccessToken() {
    final token = _accessTokenProvider?.call()?.trim();
    return token == null || token.isEmpty ? null : token;
  }

  bool _operationStillCurrent(String safeScope, String? authToken) {
    if (_scopeKeyProvider != null) {
      final raw = _scopeKeyProvider.call().trim();
      final currentScope = (raw.isEmpty ? 'anonymous' : raw).replaceAll(
        RegExp(r'[^a-zA-Z0-9_.:-]+'),
        '_',
      );
      if (currentScope != safeScope) return false;
    }
    if (_accessTokenProvider != null) {
      return authToken != null && _captureAccessToken() == authToken;
    }
    return true;
  }

  Options? _pinnedAuth(String? token) => token == null
      ? null
      : Options(
          headers: {'authorization': 'Bearer $token'},
          extra: const {'__pinned_auth': true},
        );

  Future<T> _serializeSnapshotMutation<T>(Future<T> Function() mutate) {
    final completer = Completer<T>();
    _snapshotMutationTail = _snapshotMutationTail.then((_) async {
      try {
        completer.complete(await mutate());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<T> _serializeAttestationMutation<T>(Future<T> Function() mutate) {
    final completer = Completer<T>();
    _attestationMutationTail = _attestationMutationTail.then((_) async {
      try {
        completer.complete(await mutate());
      } catch (error, stack) {
        completer.completeError(error, stack);
      }
    });
    return completer.future;
  }

  Future<CallSyncResult> syncCalls(
    List<DeviceCallLog> calls, {
    bool recordingDisclosureRequired = false,
    CallDisclosureProof? autoAttestProof,
  }) async {
    final authToken = _captureAccessToken();
    final localKeys = await _captureLocalKeys();
    final deviceInstallId = await _deviceInstallId();
    // Only a disclosure-required tenant gates on the proof; skip the read otherwise.
    final attestations = recordingDisclosureRequired
        ? await _loadAttestationsAt(localKeys.attestationKey)
        : const <String, CallDisclosureProof>{};
    var aggregate = CallSyncResult.zero;
    for (var start = 0; start < calls.length; start += _chunkSize) {
      if (!_operationStillCurrent(localKeys.safeScope, authToken)) break;
      final end = min(start + _chunkSize, calls.length);
      final part = await _syncChunk(
        deviceInstallId,
        calls.sublist(start, end),
        recordingDisclosureRequired: recordingDisclosureRequired,
        attestations: attestations,
        autoAttestProof: autoAttestProof,
        authToken: authToken,
      );
      aggregate = aggregate.merge(part);
    }
    return aggregate;
  }

  /// Day 93 — best-effort liveness ping. Resolves the device install id and POSTs a coarse,
  /// PII-free [status] to `/v1/calls/heartbeat` so the backend can stamp `last_seen_at` from its
  /// OWN clock (a wrong device clock must never clear/trip the 24h "not syncing" flag). NEVER
  /// throws: a heartbeat failure (offline / 503 before migration) must not block or abort a sync.
  Future<void> sendHeartbeat({String status = 'ok', String? platform}) async {
    final authToken = _captureAccessToken();
    try {
      final localKeys = await _captureLocalKeys();
      final deviceInstallId = await _deviceInstallId();
      final appVersion = await _loadAppVersion();
      if (!_operationStillCurrent(localKeys.safeScope, authToken)) return;
      await _client.dio.post(
        '/v1/calls/heartbeat',
        data: {
          'device_install_id': deviceInstallId,
          'status': status,
          'app_version': ?appVersion,
          if (platform != null && platform.isNotEmpty) 'platform': platform,
        },
        options: _pinnedAuth(authToken),
      );
    } catch (_) {
      // Best-effort — the next foreground entry retries.
    }
  }

  /// Device enrollment and purpose tokens are persisted as one direct Android-Keystore AES-GCM
  /// envelope (SecureTokenStore), never in plaintext SharedPreferences. This [MethodChannel]
  /// (handled in MainActivity) is the write/clear bridge; the headless native worker reads the same
  /// store directly. The channel name must match MainActivity.SECURE_STORE_CHANNEL.
  static const MethodChannel _secureStore = MethodChannel(
    'anvatrix/secure_store',
  );

  /// Wipe the encrypted device-sync token (logout / dead session). No-op off Android — the
  /// background worker, and therefore this store, exist only there. Best-effort.
  static Future<void> clearSecureDeviceSyncToken() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _secureStore.invokeMethod('clearDeviceSyncToken');
    } catch (_) {
      // Best-effort — the next login overwrites it anyway.
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('anvatrix.bg_token_scope');
      await prefs.remove('anvatrix.movement_enrolled_scope');
    } catch (_) {
      // Native token absence remains the authoritative logout gate.
    }
  }

  /// Reuse an already-enrolled credential only when native storage confirms it
  /// belongs to this exact tenant/user scope. This keeps a healthy worker alive
  /// when the app is opened offline, without ever reusing User A's bearer for
  /// User B on a shared phone. Older Android builds return false/notImplemented
  /// and simply fall back to the normal foreground mint.
  Future<bool> hasCurrentSecureDeviceSyncToken() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    final authToken = _captureAccessToken();
    try {
      final localKeys = await _captureLocalKeys();
      if (!_operationStillCurrent(localKeys.safeScope, authToken)) return false;
      final deviceInstallId = await _deviceInstallId();
      final present = await _secureStore.invokeMethod<bool>(
        'hasDeviceSyncToken',
        {'scope': localKeys.safeScope, 'deviceInstallId': deviceInstallId},
      );
      if (present != true ||
          !_operationStillCurrent(localKeys.safeScope, authToken)) {
        return false;
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('anvatrix.bg_token_scope', localKeys.safeScope);
      return _operationStillCurrent(localKeys.safeScope, authToken);
    } catch (_) {
      return false;
    }
  }

  /// Day 101 — mint + cache the LONG-LIVED device-sync token the native background worker uses
  /// (`POST /v1/calls/device-token`). Day 107: stored in the Keystore-encrypted SecureTokenStore via
  /// [_secureStore] (the native worker reads the same store), instead of plaintext SharedPreferences.
  /// Best-effort + idempotent: a 403 (owner_not_tracked) or offline error is swallowed — the owner
  /// has no worker, and the next foreground attach retries. The token never rotates, so the worker
  /// presents it directly and never refreshes the session credential (→ no reuse-detection logout).
  Future<bool> ensureDeviceSyncToken() async {
    final authToken = _captureAccessToken();
    try {
      final localKeys = await _captureLocalKeys();
      if (!_operationStillCurrent(localKeys.safeScope, authToken)) return false;
      final modern = await _tryMobileDeviceEnrollment(
        localKeys.safeScope,
        authToken,
        capabilities: const ['call_metadata', 'recording_upload'],
        requireCallPurposeToken: true,
      );
      if (modern != null) return modern;
      final res = await _client.dio.post(
        '/v1/calls/device-token',
        options: _pinnedAuth(authToken),
      );
      if (!_operationStillCurrent(localKeys.safeScope, authToken)) return false;
      final token = res.data is Map
          ? (res.data as Map)['device_sync_token']?.toString()
          : null;
      if (token == null || token.isEmpty) return false;
      // Persist into the encrypted native store (Android only — the worker lives there).
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final stored = await _secureStore.invokeMethod<bool>(
          'writeDeviceSyncToken',
          {'token': token, 'scope': localKeys.safeScope},
        );
        if (stored != true) return false;
        if (!_operationStillCurrent(localKeys.safeScope, authToken)) {
          await clearSecureDeviceSyncToken();
          return false;
        }
      }
      // Migration: drop any plaintext copy a pre-Day-107 build wrote (the worker also self-migrates).
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('anvatrix.device_sync_token');
      await prefs.setString('anvatrix.bg_token_scope', localKeys.safeScope);
      return true;
    } catch (_) {
      // Best-effort — false keeps the scheduler latch open so the next resume retries.
      return false;
    }
  }

  /// Enroll the installation for movement collection before asking the server
  /// to bind a movement token to it. `null` means a pre-reliability backend and
  /// permits the legacy unbound rollout path; `false` is a real failure and
  /// callers must not request a bound token that native Android cannot use.
  Future<bool?> ensureMovementDeviceEnrollment() async {
    final authToken = _captureAccessToken();
    try {
      final localKeys = await _captureLocalKeys();
      if (!_operationStillCurrent(localKeys.safeScope, authToken)) return false;
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString('anvatrix.movement_enrolled_scope') ==
              localKeys.safeScope &&
          await _hasCurrentMovementDeviceEnrollment(
            localKeys.safeScope,
            authToken,
          )) {
        return true;
      }
      final enrolled = await _tryMobileDeviceEnrollment(
        localKeys.safeScope,
        authToken,
        capabilities: const ['movement_collection', 'movement_upload'],
        requireCallPurposeToken: false,
      );
      if (enrolled == true &&
          _operationStillCurrent(localKeys.safeScope, authToken)) {
        await prefs.setString(
          'anvatrix.movement_enrolled_scope',
          localKeys.safeScope,
        );
      }
      return enrolled;
    } on StateError {
      // Auth-class enrollment failure (revoked token) — surface the honest
      // sign-in-again message instead of degrading to "check the network".
      rethrow;
    } catch (_) {
      return false;
    }
  }

  /// Forgets the cached movement enrollment so the next
  /// [ensureMovementDeviceEnrollment] performs a full server enrollment instead
  /// of trusting the local shortcut. Called when the server rejects the cached
  /// credential (409 movement_device_not_enrolled — token rotation on
  /// re-login/password change, credential expiry, or revocation).
  Future<void> invalidateMovementDeviceEnrollment() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('anvatrix.movement_enrolled_scope');
    } catch (_) {
      // Best-effort: ensureMovementDeviceEnrollment still re-verifies server-side.
    }
  }

  /// Movement-only employees legitimately have no call-sync purpose token.
  /// Reuse their still-valid install credential without weakening
  /// [hasCurrentSecureDeviceSyncToken], whose call worker gate remains strict.
  Future<bool> _hasCurrentMovementDeviceEnrollment(
    String safeScope,
    String? authToken,
  ) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      final deviceInstallId = await _deviceInstallId();
      if (!_operationStillCurrent(safeScope, authToken)) return false;
      final raw = await _secureStore.invokeMethod<Object?>(
        'getDeviceEnrollmentStatus',
        {'scope': safeScope, 'deviceInstallId': deviceInstallId},
      );
      if (raw is! Map ||
          raw['scopeMatches'] != true ||
          raw['deviceInstallMatches'] != true ||
          raw['deviceCredentialPresent'] != true) {
        return false;
      }
      final expiryRaw = raw['credentialExpiresAtMs'];
      final expiresAtMs = expiryRaw is num
          ? expiryRaw.toInt()
          : int.tryParse('${expiryRaw ?? ''}');
      if (expiresAtMs == null ||
          expiresAtMs <= DateTime.now().millisecondsSinceEpoch) {
        return false;
      }
      return _operationStillCurrent(safeScope, authToken);
    } catch (_) {
      return false;
    }
  }

  /// Returns null only when an older backend/native build requires the legacy
  /// rollout path. All other failures remain failures so auth/policy errors can
  /// never silently downgrade to a broader credential.
  Future<bool?> _tryMobileDeviceEnrollment(
    String safeScope,
    String? authToken, {
    required List<String> capabilities,
    required bool requireCallPurposeToken,
  }) async {
    try {
      final deviceInstallId = await _deviceInstallId();
      final appVersion = await _loadAppVersion();
      if (!_operationStillCurrent(safeScope, authToken)) return false;
      final response = await _client.dio.post(
        '/v1/mobile/devices/enroll',
        data: {
          'device_install_id': deviceInstallId,
          'platform': 'android',
          'app_version': ?appVersion,
          'capabilities': capabilities,
        },
        options: _pinnedAuth(authToken),
      );
      if (!_operationStillCurrent(safeScope, authToken)) return false;
      final data = response.data;
      final purposes = data is Map ? data['purpose_tokens'] : null;
      final credential = data is Map
          ? data['device_credential']?.toString()
          : null;
      final purposeToken = purposes is Map
          ? purposes['call_sync']?.toString()
          : null;
      final hasCallPurposeToken =
          purposeToken != null && purposeToken.isNotEmpty;
      if (credential == null ||
          credential.isEmpty ||
          (requireCallPurposeToken && !hasCallPurposeToken)) {
        return false;
      }
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        final expirySecondsRaw =
            (data['purpose_token_expiry_seconds'] is Map
                ? (data['purpose_token_expiry_seconds'] as Map)['call_sync']
                : null) ??
            data['purpose_token_expires_in_seconds'];
        final expirySeconds = expirySecondsRaw is num
            ? expirySecondsRaw.toInt()
            : int.tryParse('${expirySecondsRaw ?? ''}');
        final credentialExpiresAtMs = DateTime.tryParse(
          '${data['credential_expires_at'] ?? ''}',
        )?.millisecondsSinceEpoch;
        final purposeTokenExpiresAtMs =
            !hasCallPurposeToken || expirySeconds == null
            ? null
            : DateTime.now()
                  .toUtc()
                  .add(Duration(seconds: expirySeconds.clamp(1, 604800)))
                  .millisecondsSinceEpoch;
        final stored = await _secureStore
            .invokeMethod<bool>('writeDeviceEnrollment', {
              'scope': safeScope,
              'deviceInstallId': deviceInstallId,
              'deviceCredential': credential,
              'credentialExpiresAtMs': credentialExpiresAtMs,
              if (hasCallPurposeToken) 'token': purposeToken,
              'purposeTokenExpiresAtMs': ?purposeTokenExpiresAtMs,
              'preserveCallTokenWhenAbsent': !requireCallPurposeToken,
            });
        // Old native builds do not understand the rotating credential bundle;
        // use their proven legacy token until the app itself is updated.
        if (stored != true) return null;
      }
      if (!_operationStillCurrent(safeScope, authToken)) {
        await clearSecureDeviceSyncToken();
        return false;
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove('anvatrix.device_sync_token');
      await prefs.setString('anvatrix.bg_token_scope', safeScope);
      return true;
    } on DioException catch (error) {
      final status = error.response?.statusCode;
      final code = error.response?.data is Map
          ? (error.response!.data as Map)['error']?.toString()
          : null;
      if (status == 404 ||
          (status == 503 && (code == null || code == 'not_migrated'))) {
        return null;
      }
      // A revoked token (password change / logout-all elsewhere) is not a
      // network problem — the honest remedy is signing in again. Movement
      // callers rethrow this; best-effort call-sync callers swallow it.
      if (status == 401 && code == 'token_revoked') {
        throw StateError(
          'Your sign-in is no longer valid on this phone. Sign out, sign in '
          'again, then try again.',
        );
      }
      return false;
    } on MissingPluginException {
      return null;
    } catch (_) {
      return false;
    }
  }

  /// Ask the native coordinator to capture/reconcile now. This does not upload
  /// from Dart; the encrypted native outboxes remain the single durable writer.
  Future<NativeCallSyncReconcileResult> reconcileNativeCallSync() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return NativeCallSyncReconcileResult.unsupported;
    }
    try {
      final requested = await _secureStore.invokeMethod<bool>(
        'reconcileCallSync',
      );
      return requested == true
          ? NativeCallSyncReconcileResult.success
          : NativeCallSyncReconcileResult.supportedFailure;
    } on MissingPluginException {
      return NativeCallSyncReconcileResult.unsupported;
    } on UnimplementedError {
      return NativeCallSyncReconcileResult.unsupported;
    } on PlatformException catch (error) {
      final code = error.code.trim().toLowerCase().replaceAll('-', '_');
      return code == 'not_implemented' ||
              code == 'notimplemented' ||
              code == 'unimplemented'
          ? NativeCallSyncReconcileResult.unsupported
          : NativeCallSyncReconcileResult.supportedFailure;
    } catch (_) {
      return NativeCallSyncReconcileResult.supportedFailure;
    }
  }

  /// PII-free local diagnostics for setup/recovery surfaces. Coordinates,
  /// numbers, recording paths and credentials are never exposed by native code.
  Future<Map<String, dynamic>?> nativeCallSyncDiagnostics() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    try {
      final raw = await _secureStore.invokeMethod<Object?>(
        'getCallSyncDiagnostics',
      );
      if (raw is! Map) return null;
      return raw.map((key, value) => MapEntry(key.toString(), value));
    } catch (_) {
      return null;
    }
  }

  /// Best-effort explicit installation revoke used before logout/account
  /// switch. `/auth/logout` also revokes all user credentials; this narrower
  /// call makes the intent immediate on dual-stack servers. Local Keystore
  /// clearing remains mandatory even when the phone is offline.
  Future<bool> revokeCurrentDevice() async {
    final authToken = _captureAccessToken();
    try {
      final keys = await _captureLocalKeys();
      final deviceInstallId = await _deviceInstallId();
      if (!_operationStillCurrent(keys.safeScope, authToken)) return false;
      await _client.dio.delete(
        '/v1/mobile/devices/$deviceInstallId',
        options: _pinnedAuth(authToken),
      );
      return _operationStillCurrent(keys.safeScope, authToken);
    } catch (_) {
      return false;
    }
  }

  /// Stable installation identifier shared with movement token binding and
  /// native call outboxes. It contains no user or hardware identifier.
  Future<String> deviceInstallId() => _deviceInstallId();

  /// Day 93 — the signed-in agent's server-confirmed sync diagnostic (`GET /v1/calls/sync-status`).
  /// Returns null on any failure (offline / 503 before migration) so the page falls back to the
  /// local snapshot. The server count is authoritative for "calls Anvatrix has captured", so a
  /// reinstalled / new-phone agent (whose local snapshot reset) still sees their history is safe.
  Future<SyncStatus?> fetchSyncStatus({int? sinceMs}) async {
    final authToken = _captureAccessToken();
    try {
      final res = await _client.dio.get(
        '/v1/calls/sync-status',
        queryParameters: {'since_ms': ?sinceMs},
        options: _pinnedAuth(authToken),
      );
      final data = res.data;
      if (data is! Map) return null;
      return SyncStatus.fromJson(data);
    } catch (_) {
      return null;
    }
  }

  Future<CallSyncSnapshot> loadSnapshot() async {
    final keys = await _captureLocalKeys();
    return _loadSnapshotAt(keys.snapshotKey);
  }

  Future<CallSyncSnapshot> _loadSnapshotAt(String key) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.trim().isEmpty) return CallSyncSnapshot.empty;
    try {
      return CallSyncSnapshot.fromJson(jsonDecode(raw) as Map);
    } catch (_) {
      return CallSyncSnapshot.empty;
    }
  }

  /// The install-collection cutoff (epoch ms): calls older than this are pre-install history and
  /// are NEVER uploaded. 0 = no cutoff. Read by the sync delta and mirrored to the native worker.
  Future<int> loadInstallCutoffMs() async {
    final keys = await _captureLocalKeys();
    final prefs = await SharedPreferences.getInstance();
    return prefs.getInt(keys.cutoffKey) ??
        (keys.safeScope == 'anonymous'
            ? prefs.getInt(_installCutoffKey)
            : null) ??
        0;
  }

  /// Resolve (and persist, exactly once) the install cutoff. Call right before computing the
  /// due-calls delta:
  ///  • a FRESH install ([hasHistory] == false) → the start of TODAY, so only calls from the
  ///    install day forward ever sync; the phone's pre-install months are left untouched.
  ///  • an EXISTING agent ([hasHistory] == true — has prior sync history, e.g. an app update or a
  ///    reinstall the server still knows) → 0 (no cutoff) so their recent un-synced calls aren't
  ///    dropped.
  /// Idempotent: set once, then returned verbatim forever — a later launch never moves it.
  Future<int> ensureInstallCutoffMs({required bool hasHistory}) async {
    final keys = await _captureLocalKeys();
    final prefs = await SharedPreferences.getInstance();
    // Anonymous is retained only as a test/backward-compatible local namespace. An authenticated
    // user never inherits the unscoped mirror that may belong to a previous employee.
    final existing =
        prefs.getInt(keys.cutoffKey) ??
        (keys.safeScope == 'anonymous'
            ? prefs.getInt(_installCutoffKey)
            : null);
    if (existing != null) {
      await prefs.setInt(keys.cutoffKey, existing);
      await prefs.setInt(
        _installCutoffKey,
        existing,
      ); // native worker mirror for active session
      return existing;
    }
    final now = DateTime.now();
    final cutoff = hasHistory
        ? 0
        : DateTime(now.year, now.month, now.day).millisecondsSinceEpoch;
    await prefs.setInt(keys.cutoffKey, cutoff);
    // Native background worker has one active credential/config at a time and reads this mirror.
    await prefs.setInt(_installCutoffKey, cutoff);
    return cutoff;
  }

  /// Reinstall self-heal (23-Jul-2026, hardened per same-day review). The set-once cutoff
  /// derives `hasHistory` from LOCAL state, which an uninstall wipes — so a reinstalling
  /// EXISTING agent was locked to start-of-today forever: pre-install calls vanished from the
  /// list AND from sync (calls made during the uninstall gap could never upload — real data
  /// loss). Healing requires BOTH witnesses:
  ///  • the SERVER holds a call OLDER than the stored cutoff ([serverFirstCallAt] < cutoff:
  ///    this agent's history predates the install), AND
  ///  • THIS DEVICE proves it produced part of that history ([sameDeviceWitness]: a local
  ///    pre-cutoff call whose device_call_id the server already knows). Without it, an existing
  ///    agent enrolling a DIFFERENT phone would wrongly lift that new phone's privacy cutoff
  ///    and expose its pre-install personal history (BYOD case).
  /// The healed cutoff is start-of-day([serverFirstCallAt]) — NEVER 0 — so the ORIGINAL
  /// install's consent boundary survives: calls older than the agent's first-ever synced call
  /// stay excluded exactly as the first install decided. A genuinely NEW agent can never trip
  /// this (their earliest synced call is on/after their own install day).
  /// Returns the new cutoff ms when a heal happened (callers refresh their cached cutoff and
  /// kick a reconcile so the native worker republishes promptly), or null when nothing changed.
  Future<int?> healInstallCutoffMs({
    required DateTime? serverFirstCallAt,
    required bool sameDeviceWitness,
  }) async {
    if (serverFirstCallAt == null || !sameDeviceWitness) return null;
    final keys = await _captureLocalKeys();
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getInt(keys.cutoffKey);
    if (existing == null || existing <= 0) return null;
    if (serverFirstCallAt.millisecondsSinceEpoch >= existing) return null;
    final first = serverFirstCallAt.toLocal();
    final healed = DateTime(
      first.year,
      first.month,
      first.day,
    ).millisecondsSinceEpoch;
    await prefs.setInt(keys.cutoffKey, healed);
    await prefs.setInt(_installCutoffKey, healed); // native worker mirror
    return healed;
  }

  // ── DPDP §10.4 disclosure attestations ──────────────────────────────────────
  // A regulated tenant's recordings only pass the backend gate when each carries proof that the
  // agent read the disclosure. The OEM makes the audio, so the app cannot inject the preamble —
  // instead the agent attests (per call) and we persist that proof locally, keyed by the stable
  // device_call_id. The proof is then merged into the recording's /sync + upload payload.

  /// A stable, short version tag for the active preamble TEXT. A change to the preamble in Settings
  /// produces a new version, so a proof captured under an older wording is distinguishable. Empty
  /// string when there is no preamble (attestation must not be offered in that case).
  static String preambleVersionFor(String? preamble) {
    final text = (preamble ?? '').trim();
    if (text.isEmpty) return '';
    final digest = sha256.convert(utf8.encode(text)).toString();
    return 'p-${digest.substring(0, 16)}';
  }

  /// The STANDING disclosure proof to stamp on every recording when the admin has turned on
  /// "auto-attest disclosure for all calls" — used in place of a per-call attestation so recordings
  /// upload with zero agent action. Returns null (→ fall back to per-call attestation) when
  /// auto-attest is off, disclosure isn't required, or no preamble is configured to version.
  static CallDisclosureProof? autoAttestProofFor(TenantSettings? settings) {
    if (settings == null) return null;
    if (!settings.recordingDisclosureRequired ||
        !settings.recordingDisclosureAutoAttest) {
      return null;
    }
    final version = preambleVersionFor(settings.recordingDisclosurePreamble);
    if (version.isEmpty) return null;
    return CallDisclosureProof(
      preambleVersion: version,
      acceptedAt: DateTime.now(),
      language: 'hi',
    );
  }

  /// All locally-stored attestations, keyed by device_call_id. Empty on first run / parse error.
  Future<Map<String, CallDisclosureProof>> loadAttestations() async {
    final keys = await _captureLocalKeys();
    return _loadAttestationsAt(keys.attestationKey);
  }

  Future<Map<String, CallDisclosureProof>> _loadAttestationsAt(
    String key,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(key);
    if (raw == null || raw.trim().isEmpty) return const {};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return const {};
      final out = <String, CallDisclosureProof>{};
      decoded.forEach((key, value) {
        final id = key?.toString().trim() ?? '';
        final proof = CallDisclosureProof.fromJsonOrNull(value);
        if (id.isNotEmpty && proof != null) out[id] = proof;
      });
      return out;
    } catch (_) {
      return const {};
    }
  }

  /// Persist (or overwrite) the attestation for one call. Newest entries win; the map is capped to
  /// the most-recently-written [_attestationCap] so the store can't grow without bound.
  Future<void> recordAttestation(
    String deviceCallId,
    CallDisclosureProof proof,
  ) async {
    final id = deviceCallId.trim();
    if (id.isEmpty) return;
    final keys = await _captureLocalKeys();
    await _serializeAttestationMutation(() async {
      final current = Map<String, CallDisclosureProof>.from(
        await _loadAttestationsAt(keys.attestationKey),
      );
      // Re-insert last so a re-attestation moves to the newest position under the cap.
      current.remove(id);
      current[id] = proof;
      final capped = current.length <= _attestationCap
          ? current
          : Map<String, CallDisclosureProof>.fromEntries(
              current.entries.skip(current.length - _attestationCap),
            );
      await _saveAttestationsAt(keys.attestationKey, capped);
    });
  }

  Future<void> _saveAttestationsAt(
    String key,
    Map<String, CallDisclosureProof> attestations,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final encoded = jsonEncode(
      attestations.map((key, value) => MapEntry(key, value.toStoreJson())),
    );
    await prefs.setString(key, encoded);
  }

  Future<CallSyncSnapshot> recordSuccess(
    CallSyncResult result, {
    int? highWaterDateMs,
    Iterable<String> syncedDeviceCallIds = const [],
  }) async {
    final keys = await _captureLocalKeys();
    return _serializeSnapshotMutation(() async {
      final current = await _loadSnapshotAt(keys.snapshotKey);
      final now = DateTime.now();
      final mergedIds = <String>{
        ...current.syncedDeviceCallIds,
        ...syncedDeviceCallIds
            .map((id) => id.trim())
            .where((id) => id.isNotEmpty),
      };
      final cappedIds = mergedIds.length <= 5000
          ? mergedIds.toList(growable: false)
          : mergedIds.skip(mergedIds.length - 5000).toList(growable: false);
      final snapshot = CallSyncSnapshot(
        lastAttemptAt: now,
        lastSuccessAt: now,
        // Monotonic: an out-of-order / smaller incoming high-water must never regress the
        // stored one (else already-synced calls re-appear as "due" → a re-send storm).
        highWaterDateMs: _mergeHighWater(
          highWaterDateMs,
          current.highWaterDateMs,
        ),
        failureCount: 0,
        lastResult: result,
        syncedDeviceCallIds: cappedIds,
        uploadedRecordingDeviceIds: current.uploadedRecordingDeviceIds,
      );
      await _saveSnapshotAt(keys.snapshotKey, snapshot);
      return snapshot;
    });
  }

  Future<CallSyncSnapshot> recordFailure(String message) async {
    final keys = await _captureLocalKeys();
    return _serializeSnapshotMutation(() async {
      final current = await _loadSnapshotAt(keys.snapshotKey);
      final now = DateTime.now();
      final failures = current.failureCount + 1;
      final snapshot = CallSyncSnapshot(
        lastAttemptAt: now,
        lastSuccessAt: current.lastSuccessAt,
        nextRetryAt: now.add(_backoffFor(failures)),
        highWaterDateMs: current.highWaterDateMs,
        failureCount: failures,
        lastError: message,
        lastResult: current.lastResult,
        syncedDeviceCallIds: current.syncedDeviceCallIds,
        uploadedRecordingDeviceIds: current.uploadedRecordingDeviceIds,
      );
      await _saveSnapshotAt(keys.snapshotKey, snapshot);
      return snapshot;
    });
  }

  Future<CallSyncSnapshot> recordSkippedLowBattery({
    required int batteryPercent,
    required int thresholdPercent,
  }) async {
    final keys = await _captureLocalKeys();
    return _serializeSnapshotMutation(() async {
      final current = await _loadSnapshotAt(keys.snapshotKey);
      final now = DateTime.now();
      // A skip is NOT a failure: leave lastSuccessAt + failureCount untouched and do NOT arm
      // the retry backoff. But write a recognizable marker so the UI can show "paused for low
      // battery" instead of an indistinguishable idle state.
      final snapshot = CallSyncSnapshot(
        lastAttemptAt: now,
        lastSuccessAt: current.lastSuccessAt,
        highWaterDateMs: current.highWaterDateMs,
        failureCount: current.failureCount,
        lastError:
            'Skipped: battery $batteryPercent% (below $thresholdPercent%)',
        lastResult: current.lastResult,
        syncedDeviceCallIds: current.syncedDeviceCallIds,
        uploadedRecordingDeviceIds: current.uploadedRecordingDeviceIds,
      );
      await _saveSnapshotAt(keys.snapshotKey, snapshot);
      return snapshot;
    });
  }

  static int? _mergeHighWater(int? incoming, int? current) {
    if (incoming == null) return current;
    if (current == null) return incoming;
    return incoming > current ? incoming : current;
  }

  /// Upload the recording files for the calls the server just flagged in [result.pendingRecordings].
  /// Three legs per recording (mirrors UploadApi): ask the backend for a presigned PUT URL, PUT the
  /// bytes STRAIGHT to R2 (the presigned URL carries its own auth — bare http client, no bearer),
  /// then confirm. Idempotent: already-uploaded device_call_ids are skipped via the snapshot, and a
  /// per-recording failure never aborts the pass. [calls] is the list just synced (holds the local
  /// file paths). Best-effort — call AFTER recordSuccess so the snapshot already exists.
  Future<RecordingUploadSummary> uploadPendingRecordings(
    List<DeviceCallLog> calls,
    CallSyncResult result, {
    CallDisclosureProof? autoAttestProof,
  }) async {
    if (result.pendingRecordings.isEmpty) return RecordingUploadSummary.zero;
    final authToken = _captureAccessToken();
    final localKeys = await _captureLocalKeys();
    if (!_operationStillCurrent(localKeys.safeScope, authToken)) {
      return RecordingUploadSummary.zero;
    }
    final snapshot = await _loadSnapshotAt(localKeys.snapshotKey);
    final alreadyUploaded = snapshot.uploadedRecordingDeviceIds.toSet();
    // The same per-call proof we sent at /sync time must also ride the presign — the upload-url /
    // multipart-init routes re-run the disclosure gate. The backend only OFFERED these recordings
    // because the proof passed at /sync, so a disclosure-required tenant's pending recording has
    // one; a non-regulated tenant's proof is simply null (its gate doesn't require it).
    final attestations = await _loadAttestationsAt(localKeys.attestationKey);
    final byDeviceId = <String, DeviceCallLog>{
      for (final c in calls)
        if (c.isRecordableCall && c.recording != null) c.deviceCallId: c,
    };

    var uploaded = 0;
    var skipped = 0;
    var failed = 0;
    final justUploaded = <String>[];

    for (final pending in result.pendingRecordings) {
      if (!_operationStillCurrent(localKeys.safeScope, authToken)) {
        break;
      }
      if (alreadyUploaded.contains(pending.deviceCallId)) {
        skipped += 1;
        continue;
      }
      final rec = byDeviceId[pending.deviceCallId]?.recording;
      if (rec == null) {
        skipped += 1;
        continue;
      }
      String? materializedPath;
      try {
        // Measure the file WITHOUT reading it all into memory (the old readAsBytes()
        // OOM-crashed on long recordings) — the size also picks the upload path.
        // A MediaStore URI is materialized natively first: Android 10 often denies Dart access to
        // the synthetic raw path, and manual disclosure proof exists only in this foreground leg.
        materializedPath = await _callLogBridge.materializeRecording(rec);
        final file = XFile(materializedPath ?? rec.path);
        final stable = await _stableRecordingSnapshot(file);
        if (stable == null) {
          // Empty, deleted-between-scan-and-upload, or an OEM still finalising the
          // file: skip (retry next pass), never count as a hard failure.
          skipped += 1;
          continue;
        }
        final size = stable.size;
        final proof = attestations[pending.deviceCallId] ?? autoAttestProof;
        final ok = size > _kMultipartThresholdBytes
            ? await _uploadMultipart(
                pending.callId,
                rec,
                file,
                size,
                stable.modifiedAt,
                proof,
                authToken,
                localKeys.safeScope,
              )
            : await _uploadSinglePut(
                pending.callId,
                rec,
                file,
                size,
                stable.modifiedAt,
                proof,
                authToken,
                localKeys.safeScope,
              );
        if (ok) {
          uploaded += 1;
          justUploaded.add(pending.deviceCallId);
        } else {
          failed += 1;
        }
      } catch (_) {
        // Network drop, missing file, 4xx from the backend gate — retry on the next sync pass.
        failed += 1;
      } finally {
        final path = materializedPath;
        if (path != null) {
          try {
            await _callLogBridge.releaseMaterializedRecording(path);
          } catch (_) {
            // Native cache TTL cleanup is the final safety net after process/plugin interruption.
          }
        }
      }
    }

    if (justUploaded.isNotEmpty &&
        _operationStillCurrent(localKeys.safeScope, authToken)) {
      await _markRecordingsUploaded(localKeys.snapshotKey, justUploaded);
    }
    return RecordingUploadSummary(
      uploaded: uploaded,
      skipped: skipped,
      failed: failed,
    );
  }

  Future<({int size, DateTime modifiedAt})?> _stableRecordingSnapshot(
    XFile file,
  ) async {
    final modifiedAt = await file.lastModified();
    final age = DateTime.now().difference(modifiedAt);
    if (age.isNegative || age < _kRecordingStableAge) return null;
    final first = await file.length();
    if (first <= 0) return null;
    await Future<void>.delayed(_kRecordingSizeRecheckDelay);
    final second = await file.length();
    final modifiedAgain = await file.lastModified();
    return first == second && modifiedAt == modifiedAgain
        ? (size: second, modifiedAt: modifiedAgain)
        : null;
  }

  Future<bool> _recordingUnchanged(
    XFile file,
    int expectedSize,
    DateTime expectedModifiedAt,
  ) async =>
      await file.length() == expectedSize &&
      await file.lastModified() == expectedModifiedAt;

  /// Single-PUT path (≤ threshold): the proven 3-leg handshake (presign → PUT → confirm).
  /// Reads the whole file into memory — bounded and safe at this size; large files take
  /// the multipart path. Returns true on success. Confirm is idempotent server-side, so a
  /// retried confirm of an already-stored recording replays 200 rather than re-uploading.
  /// Disclosure fields for a recording presign body. `disclosure_language` is always sent (the
  /// backend schema defaults it to 'en' anyway); the proof pair is added only when this call has
  /// an attestation — matching what was sent at /sync so the upload-time gate sees the same proof.
  Map<String, Object?> _disclosurePresignFields(CallDisclosureProof? proof) => {
    'disclosure_language': proof?.language ?? 'en',
    if (proof != null) ...{
      'disclosure_preamble_version': proof.preambleVersion,
      'disclosure_accepted_at': proof.acceptedAt.toUtc().toIso8601String(),
    },
  };

  Future<bool> _uploadSinglePut(
    String callId,
    DeviceRecordingMatch rec,
    XFile file,
    int expectedSize,
    DateTime expectedModifiedAt,
    CallDisclosureProof? proof,
    String? authToken,
    String safeScope,
  ) async {
    final bytes = await file.readAsBytes();
    if (bytes.length != expectedSize ||
        !_operationStillCurrent(safeScope, authToken) ||
        !await _recordingUnchanged(file, expectedSize, expectedModifiedAt)) {
      return false;
    }
    final presign = await _client.dio.post(
      '/v1/calls/$callId/recording/upload-url',
      data: {
        'file_name': rec.fileName,
        'content_type': rec.mimeType,
        'size_bytes': bytes.length,
        if (rec.durationMs != null) 'duration_ms': rec.durationMs,
        ..._disclosurePresignFields(proof),
      },
      options: _pinnedAuth(authToken),
    );
    final pdata = presign.data as Map<dynamic, dynamic>;
    final uploadUrl = (pdata['upload_url'] as String?)?.trim() ?? '';
    if (uploadUrl.isEmpty) return false;
    final put = await http
        .put(
          Uri.parse(uploadUrl),
          headers: {'Content-Type': rec.mimeType},
          body: bytes,
        )
        .timeout(_kRecordingUploadTimeout);
    if (put.statusCode < 200 || put.statusCode >= 300) return false;
    if (!_operationStillCurrent(safeScope, authToken) ||
        !await _recordingUnchanged(file, expectedSize, expectedModifiedAt)) {
      return false;
    }
    await _client.dio.post(
      '/v1/calls/$callId/recording/confirm',
      options: _pinnedAuth(authToken),
    );
    return true;
  }

  /// Multipart path (> threshold): init → presign+PUT each part → complete. Each part is
  /// read as a BOUNDED slice (never the whole file in RAM), PUT straight to R2, and its
  /// `ETag` response header is captured for the final assembly. Crash-safe retry-from-
  /// scratch: a re-init on a later sync pass aborts the prior R2 session server-side and
  /// starts fresh. Returns true only when complete succeeds.
  Future<bool> _uploadMultipart(
    String callId,
    DeviceRecordingMatch rec,
    XFile file,
    int size,
    DateTime expectedModifiedAt,
    CallDisclosureProof? proof,
    String? authToken,
    String safeScope,
  ) async {
    if (!_operationStillCurrent(safeScope, authToken) ||
        !await _recordingUnchanged(file, size, expectedModifiedAt)) {
      return false;
    }
    final init = await _client.dio.post(
      '/v1/calls/$callId/recording/multipart/init',
      data: {
        'file_name': rec.fileName,
        'content_type': rec.mimeType,
        'size_bytes': size,
        if (rec.durationMs != null) 'duration_ms': rec.durationMs,
        ..._disclosurePresignFields(proof),
      },
      options: _pinnedAuth(authToken),
    );
    final idata = init.data as Map<dynamic, dynamic>;
    final partSize = (idata['part_size_bytes'] as num?)?.toInt() ?? 0;
    final partCount = (idata['part_count'] as num?)?.toInt() ?? 0;
    if (partSize <= 0 || partCount <= 0) return false;

    final parts = <Map<String, Object>>[];
    for (var partNumber = 1; partNumber <= partCount; partNumber++) {
      if (!_operationStillCurrent(safeScope, authToken)) return false;
      // Presign FIRST so a server rejection (404/expired session) fails fast without
      // first allocating a part-sized (up to 10 MB) buffer that would just be discarded.
      final purl = await _client.dio.post(
        '/v1/calls/$callId/recording/multipart/part-url',
        data: {'part_number': partNumber},
        options: _pinnedAuth(authToken),
      );
      final uploadUrl =
          ((purl.data as Map)['upload_url'] as String?)?.trim() ?? '';
      if (uploadUrl.isEmpty) return false;
      final start = (partNumber - 1) * partSize;
      final end = (start + partSize) < size ? (start + partSize) : size;
      final chunk = await _readSlice(file, start, end);
      // A short/empty slice means the file shrank under us (OEM truncation): bail and
      // retry next pass rather than completing a corrupt assembly.
      if (chunk.length != end - start) return false;
      final put = await http
          .put(
            Uri.parse(uploadUrl),
            headers: {'Content-Type': rec.mimeType},
            body: chunk,
          )
          .timeout(_kRecordingUploadTimeout);
      if (put.statusCode < 200 || put.statusCode >= 300) return false;
      // CompleteMultipartUpload cannot assemble without every part's ETag. R2 returns it
      // in the PUT response header (CORS is irrelevant for the native http client). If it
      // is missing we cannot complete this session — bail so the retry starts clean.
      final etag = put.headers['etag'];
      if (etag == null || etag.isEmpty) return false;
      parts.add({'part_number': partNumber, 'etag': etag});
    }

    if (!_operationStillCurrent(safeScope, authToken) ||
        !await _recordingUnchanged(file, size, expectedModifiedAt)) {
      return false;
    }

    final complete = await _client.dio.post(
      '/v1/calls/$callId/recording/multipart/complete',
      data: {'parts': parts},
      options: _pinnedAuth(authToken),
    );
    // Only mark uploaded when the server confirms the assembly went active — consistent
    // with the per-part statusCode/etag checks above (don't trust a 2xx body blindly).
    return (complete.data as Map?)?['status'] == 'active';
  }

  /// Read the half-open byte range [start, end) of [file] into one bounded buffer
  /// (≤ one part size). Uses XFile.openRead so only the slice is pulled off disk.
  Future<Uint8List> _readSlice(XFile file, int start, int end) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in file.openRead(start, end)) {
      builder.add(chunk);
    }
    return builder.toBytes();
  }

  Future<void> _markRecordingsUploaded(
    String snapshotKey,
    Iterable<String> deviceCallIds,
  ) async {
    await _serializeSnapshotMutation(() async {
      final current = await _loadSnapshotAt(snapshotKey);
      final merged = <String>{
        ...current.uploadedRecordingDeviceIds,
        ...deviceCallIds.map((id) => id.trim()).where((id) => id.isNotEmpty),
      };
      final capped = merged.length <= 5000
          ? merged.toList(growable: false)
          : merged.skip(merged.length - 5000).toList(growable: false);
      await _saveSnapshotAt(
        snapshotKey,
        CallSyncSnapshot(
          lastAttemptAt: current.lastAttemptAt,
          lastSuccessAt: current.lastSuccessAt,
          nextRetryAt: current.nextRetryAt,
          highWaterDateMs: current.highWaterDateMs,
          failureCount: current.failureCount,
          lastError: current.lastError,
          lastResult: current.lastResult,
          syncedDeviceCallIds: current.syncedDeviceCallIds,
          uploadedRecordingDeviceIds: capped,
        ),
      );
    });
  }

  Future<CallSyncResult> _syncChunk(
    String deviceInstallId,
    List<DeviceCallLog> calls, {
    bool recordingDisclosureRequired = false,
    Map<String, CallDisclosureProof> attestations = const {},
    CallDisclosureProof? autoAttestProof,
    String? authToken,
  }) async {
    final res = await _client.dio.post(
      '/v1/calls/sync',
      data: {
        'device_install_id': deviceInstallId,
        'calls': calls
            .map(
              (c) => c.toSyncJson(
                recordingDisclosureRequired: recordingDisclosureRequired,
                // A per-call attestation wins; otherwise the standing auto-attest proof (null
                // unless the admin enabled it) lets the recording pass the gate with no action.
                disclosureProof:
                    attestations[c.deviceCallId] ?? autoAttestProof,
              ),
            )
            .toList(),
      },
      options: _pinnedAuth(authToken),
    );
    return CallSyncResult.fromJson(res.data as Map);
  }

  Future<String> _deviceInstallId() {
    final existing = _deviceInstallIdInFlight;
    if (existing != null) return existing;
    final future = _loadOrCreateDeviceInstallId();
    _deviceInstallIdInFlight = future;
    return future.whenComplete(() {
      if (identical(_deviceInstallIdInFlight, future)) {
        _deviceInstallIdInFlight = null;
      }
    });
  }

  Future<String> _loadOrCreateDeviceInstallId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('anvatrix.device_id');
    if (id == null || id.isEmpty) {
      id = 'flutter-${DateTime.now().microsecondsSinceEpoch}-${_randomHex()}';
      await prefs.setString('anvatrix.device_id', id);
    }
    return id;
  }

  String _randomHex() {
    final random = Random.secure();
    final chunks = List.generate(
      4,
      (_) => random.nextInt(0x10000).toRadixString(16).padLeft(4, '0'),
    );
    return chunks.join();
  }

  Future<void> _saveSnapshotAt(String key, CallSyncSnapshot snapshot) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, jsonEncode(snapshot.toJson()));
  }

  Duration _backoffFor(int failureCount) {
    if (failureCount <= 1) return const Duration(seconds: 5);
    if (failureCount == 2) return const Duration(seconds: 30);
    if (failureCount == 3) return const Duration(minutes: 5);
    return const Duration(minutes: 30);
  }
}
