import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/env.dart';
import '../models/device_call_log.dart';
import '../models/tenant_settings.dart';
import '../state/app_state.dart';
import 'call_log_bridge.dart';
import 'call_sync_api.dart';
import 'office_sim_pref.dart';
import 'settings_api.dart';

/// Foreground lifecycle coordinator for the native durable call-sync pipeline.
///
/// The Android worker owns capture and upload while Flutter is absent. On login/resume this class
/// enrolls the installation, republishes the scope/SIM/policy snapshot, requests native
/// reconciliation and reports liveness. It never gives a background isolate the rotating login
/// refresh token; native uses an installation-bound credential and short-lived purpose token.
///
/// The legacy Dart upload path remains only for an older Android binary without the native
/// reconciliation bridge during the expand rollout. Current Android builds always return through
/// the native path, so there is one writer. This coordinator never requests permissions and no-ops
/// off Android.
class CallSyncScheduler with WidgetsBindingObserver {
  CallSyncScheduler(
    this._syncApi,
    this._bridge,
    this._appState,
    this._settingsApi,
    this._officeSimPref,
  );

  final CallSyncApi _syncApi;
  final CallLogBridge _bridge;
  final AppState _appState;
  final SettingsApi _settingsApi;
  final OfficeSimPref _officeSimPref;

  // Office-SIM gate — the shared decision + filtering core (see office_sim_pref.dart),
  // identical to the manual "Sync calls" path so the two never diverge.
  late final OfficeSimGate _officeGate = OfficeSimGate(_bridge, _officeSimPref);

  /// Don't re-sync more often than this even if the app is resumed repeatedly.
  static const Duration _minInterval = Duration(minutes: 10);

  /// Look-back window when falling back to the high-water mark (mirrors the page's value).
  static const Duration _syncOverlapWindow = Duration(days: 7);

  /// Large audio may wait below this battery %, while metadata continues. Never advance the
  /// high-water past a call dated more than this far in the future (a wrong device clock would otherwise
  /// inflate the high-water and silently exclude legitimate later calls from every sync).
  static const int _lowBatterySyncThreshold = 15;
  static const Duration _maxDeviceClockSkew = Duration(minutes: 5);

  /// Day 93 (T4) — auto-retry on app open: bypass the 10-min resume throttle for ONE attempt when
  /// the last SUCCESSFUL sync is older than this, so a repeatedly-foregrounded device whose sync
  /// keeps failing (or never ran) still recovers without waiting out the throttle.
  static const Duration _staleResyncThreshold = Duration(hours: 2);

  bool _attached = false;
  bool _disposed = false;
  bool _running = false;
  String? _sessionKey;
  int _sessionEpoch = 0;
  Future<void> _sessionTransition = Future<void>.value();
  bool _rerunRequested = false;
  bool _deviceTokenEnsured =
      false; // mint the bg device-sync token once per app session
  DateTime? _lastRunAt;
  TenantSettings?
  _tenant; // disclosure + office-SIM filter switch; fetched once, cached
  // Last office-SIM status/label mirrored to the backend — only re-PATCH on a change.
  String? _lastOfficeStatusPushed;
  String? _lastOfficeLabelPushed;

  /// Idempotent — safe to call on every build (mirrors `_wireFcm`). Registers the lifecycle
  /// observer once and kicks an initial opportunistic sync. No-op off Android.
  void attach() {
    if (_attached || !_bridge.isAndroid) return;
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    _appState.addListener(_onSessionChanged);
    _officeSimPref.addListener(_onOfficeSimChanged);
    _onSessionChanged();
  }

  void dispose() {
    if (_attached) {
      WidgetsBinding.instance.removeObserver(this);
      _appState.removeListener(_onSessionChanged);
      _officeSimPref.removeListener(_onOfficeSimChanged);
      _attached = false;
    }
    _disposed = true;
  }

  String? _currentSessionKey() {
    if (!_appState.isAuthenticated) return null;
    final user = _appState.currentUser;
    return user == null ? '__authenticated__' : '${user.tenantId}:${user.id}';
  }

  void _onSessionChanged() {
    final next = _currentSessionKey();
    if (next == _sessionKey) return;
    final previous = _sessionKey;
    _sessionKey = next;
    final transitionEpoch = ++_sessionEpoch;
    _deviceTokenEnsured = false;
    _tenant = null;
    _lastOfficeStatusPushed = null;
    _lastOfficeLabelPushed = null;
    _lastRunAt = null;

    // Teardown and bootstrap are one ordered transaction. Previously these were
    // independent unawaited futures, allowing an old-session clear/cancel to land
    // after the new employee had already minted a token and enabled WorkManager.
    // A cold restored session deliberately preserves its scope-bound native state;
    // direct A -> B switches and logout still fail closed before any new bootstrap.
    _sessionTransition = _sessionTransition.catchError((_) {}).then((_) async {
      if (previous != null || next == null) {
        await _disableBgSync();
      }
      if (previous != null) {
        await CallSyncApi.clearSecureDeviceSyncToken();
      }
    });
    final transition = _sessionTransition;
    unawaited(
      transition.then((_) {
        if (_disposed ||
            transitionEpoch != _sessionEpoch ||
            next == null ||
            next != _sessionKey) {
          return;
        }
        _requestSync(force: true);
      }),
    );
  }

  void _onOfficeSimChanged() {
    if (_disposed || !_attached || _sessionKey == null) return;
    // Bypass the resume throttle: a newly selected/replaced SIM must republish
    // native fail-closed configuration immediately, even if the page is closed.
    _requestSync(force: true);
  }

  void _requestSync({bool force = false}) {
    if (force) _lastRunAt = null;
    if (_running) {
      _rerunRequested = true;
      return;
    }
    unawaited(_maybeSync());
  }

  bool _sessionIsCurrent(int epoch) =>
      !_disposed &&
      epoch == _sessionEpoch &&
      _sessionKey != null &&
      _appState.isAuthenticated;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_maybeSync());
    }
  }

  Future<void> _maybeSync() async {
    await _sessionTransition;
    if (_disposed) return;
    if (_running || !_appState.isAuthenticated) return;
    // The super_admin is the OWNER — never call-tracked (mirrors attendance, 2026-06-11). Skip the
    // auto-sync entirely so the owner's personal phone is never read, and we don't burn a round-trip
    // on a backend that would just 403 (owner_not_tracked) anyway.
    if ((_appState.currentUser?.role ?? '') == 'super_admin') return;
    _running = true;
    final runEpoch = _sessionEpoch;
    try {
      // Mint the long-lived worker credential inside the in-flight guard. A failed native write
      // leaves the latch open, so the next resume retries instead of silently disabling background
      // call/recording sync for the rest of the session.
      if (!_deviceTokenEnsured) {
        final alreadyEnrolled = await _syncApi
            .hasCurrentSecureDeviceSyncToken();
        if (!_sessionIsCurrent(runEpoch)) {
          return;
        }
        if (alreadyEnrolled) {
          _deviceTokenEnsured = true;
        } else {
          final ensured = await _syncApi.ensureDeviceSyncToken();
          if (!_sessionIsCurrent(runEpoch)) {
            // A mint that completed after logout/session-switch may just have written the old
            // employee's token. Clear it again after the await; the queued new-session run starts
            // only after this run leaves the single-flight guard.
            await CallSyncApi.clearSecureDeviceSyncToken();
            await _disableBgSync();
            return;
          }
          if (!ensured) {
            // Never combine a missing/unscoped worker credential with the current
            // employee's config. A valid scope-bound token took the reuse path above,
            // so a temporary offline launch no longer disables healthy background work.
            await _disableBgSync();
            return;
          }
          _deviceTokenEnsured = true;
        }
      }
      final now = DateTime.now();
      final last = _lastRunAt;
      final throttled = last != null && now.difference(last) < _minInterval;
      // Load the shared snapshot up-front: it drives BOTH the T4 stale-resync throttle-bypass
      // and the due-calls delta below.
      final snapshot = await _syncApi.loadSnapshot();
      if (!_sessionIsCurrent(runEpoch)) return;

      if (throttled) {
        // T4 — normally resume-syncs are throttled to once / 10 min. Bypass that for ONE attempt
        // only when the last SUCCESSFUL sync is badly stale (>2h), and never while a failure
        // backoff is armed (retryBlocked) so a hard-failing sync isn't hammered every resume.
        final lastSuccess = snapshot.lastSuccessAt;
        final stale =
            lastSuccess == null ||
            now.difference(lastSuccess) > _staleResyncThreshold;
        if (!stale || snapshot.retryBlocked(now)) return;
      }
      _lastRunAt = now;

      // Cheap native gate first — bail before any network if calls can't be read. Still fire a
      // heartbeat so the admin sees an actionable "permission denied", not a silent stale row.
      final status = await _bridge.permissionStatus();
      if (!_sessionIsCurrent(runEpoch)) return;
      if (!status.canReadCalls) {
        // Surface 'no_permission' as the office-SIM status too — without READ_PHONE_STATE
        // a call can't be attributed to a SIM — so the admin sees the actual reason.
        await _pushOfficeStatus(
          const OfficeSimResolution(OfficeSimState.noPermission),
          runEpoch,
        );
        await _sendHeartbeat('permission_denied');
        return;
      }
      final battery = status.batteryLevelPercent;
      final lowBattery = battery != null && battery < _lowBatterySyncThreshold;

      // ── Office-SIM-only call tracking ────────────────────────────────────────
      // Resolve the agent's office-SIM state BEFORE reading any calls, so a personal-SIM
      // call is never read or synced. Tenant settings (the filter master switch +
      // disclosure flag) are fetched once and cached.
      final tenant = await _resolveTenant(runEpoch);
      if (!_sessionIsCurrent(runEpoch)) return;
      final filteringEnabled = tenant?.officeSimFilteringEnabled ?? true;
      final hasHistory =
          snapshot.lastSuccessAt != null ||
          snapshot.highWaterDateMs != null ||
          snapshot.syncedDeviceCallIds.isNotEmpty;
      // Install-date cutoff: a fresh install (no history) collects from the start of today
      // onward and never backfills the phone's pre-install call history. Set once, then stable.
      final installCutoffMs = await _syncApi.ensureInstallCutoffMs(
        hasHistory: hasHistory,
      );
      if (!_sessionIsCurrent(runEpoch)) return;
      final office = await _officeGate.resolve(
        filteringEnabled: filteringEnabled,
        phoneStateGranted: status.phoneStateGranted,
        hasSyncHistory: hasHistory,
      );
      if (!_sessionIsCurrent(runEpoch)) return;
      await _pushOfficeStatus(office, runEpoch);
      // Day 101 — persist what the native background worker needs (API root, office-SIM gate
      // decision). Written on every resolve so the worker always reads the current state — and so
      // a "paused" office state (canSync == false) immediately stops the worker too.
      final nativeReconcile = await _persistBgConfig(office, tenant, runEpoch);
      if (!_sessionIsCurrent(runEpoch)) return;
      if (!office.state.canSync) {
        // Paused: the office SIM was removed (selectedAbsent), or the agent has never
        // picked one (unsetNew / unsetLegacy). NEVER fall back to syncing every SIM — that
        // would leak personal calls.
        //
        // Audit 26-Aug-2026 (P0-2): this used to report 'ok'. Collection is fully paused here
        // — bg_sync_allowed=false, zero calls captured — so 'ok' made an agent who had never
        // completed setup show as a healthy device that simply had no calls, and the alert
        // ladder never fired. Report the actual reason instead; the mirrored office status and
        // the UI prompt remain the agent-facing fix.
        await _sendHeartbeat(office.state.heartbeatStatus);
        return;
      }

      if (nativeReconcile.succeeded) {
        // V1/V2 selects only the native wire protocol. Once this build's
        // coordinator accepts reconciliation, Dart never competes as a second
        // metadata/recording writer. An older missing bridge falls through to
        // the legacy foreground path for backward-compatible recovery.
        await _sendHeartbeat('native_reconcile_requested');
        return;
      }
      if (!nativeReconcile.canUseLegacyFallback) {
        // The bridge exists, so a false/error response is a native pipeline
        // failure rather than permission to launch a competing Dart writer.
        await _sendHeartbeat('error');
        return;
      }

      // selectedPresent → read ONLY the office SIM (native drops the rest before any
      // recording is even scanned). disabled → officeSubscriptionId is null = read all SIMs
      // (tenant filtering off). filterToOffice is a defensive 2nd pass.
      final calls = _officeGate.filterToOffice(
        await _bridge.getRecentCalls(
          officeSubscriptionId: office.officeSubscriptionId,
        ),
        office.officeSubscriptionId,
      );
      if (!_sessionIsCurrent(runEpoch)) return;
      // Delta against the shared snapshot — EXACTLY mirrors call_logs_page._callsDueForSync.
      final due = calls.isEmpty
          ? const <DeviceCallLog>[]
          : _dueForSync(calls, snapshot, installCutoffMs);
      if (due.isEmpty) {
        // Zero-delta: the device is healthy and reached the backend — there is just nothing new
        // to sync. Fire the heartbeat ANYWAY (the key Day-93 fix) so a steady-state agent with no
        // new calls is NOT mislabelled "not syncing". (A successful /sync below also stamps the
        // heartbeat server-side, incl. last_success_at.)
        await _sendHeartbeat('ok');
        return;
      }

      final disclosure = tenant?.recordingDisclosureRequired ?? false;
      // Standing auto-attest proof (null unless the admin enabled it) so background syncs upload
      // recordings without any agent action — same behaviour as the foreground Call-logs page.
      final autoProof = CallSyncApi.autoAttestProofFor(tenant);
      try {
        final result = await _syncApi.syncCalls(
          due,
          recordingDisclosureRequired: disclosure,
          autoAttestProof: autoProof,
        );
        if (!_sessionIsCurrent(runEpoch)) return;

        // Mirror call_logs_page._syncCalls EXACTLY: exclude future-dated calls (device-clock
        // skew) from BOTH the high-water and the synced-id set — otherwise a bad clock inflates
        // the high-water and the dedup gate silently drops later legitimate calls forever.
        // (Call sync no longer creates leads, so there is no lead-cap retry to gate on.)
        final acceptedThrough = DateTime.now()
            .add(_maxDeviceClockSkew)
            .millisecondsSinceEpoch;
        final validDates = due
            .map((c) => c.dateMs)
            .where((d) => d <= acceptedThrough);
        final highWater = validDates.isEmpty
            ? snapshot.highWaterDateMs
            : validDates.reduce((a, b) => a > b ? a : b);
        await _syncApi.recordSuccess(
          result,
          highWaterDateMs: highWater,
          syncedDeviceCallIds: due
              .where((c) => c.dateMs <= acceptedThrough)
              .map((c) => c.deviceCallId),
        );
        if (!_sessionIsCurrent(runEpoch)) return;

        // Metadata is tiny and must not stop at the low-battery gate. Defer only
        // the potentially large audio transfer; the native recording outbox will
        // retry it later under its own constraints.
        if (lowBattery) {
          await _sendHeartbeat('low_battery_skip');
        } else {
          await _syncApi.uploadPendingRecordings(
            due,
            result,
            autoAttestProof: autoProof,
          );
        }
      } catch (_) {
        // The sync cleared the gates but the network call failed — record a heartbeat so the
        // admin sees "last seen recent, sync failing" instead of a silent stale row, then let the
        // outer silent catch own the rest of the error UX.
        if (_sessionIsCurrent(runEpoch)) await _sendHeartbeat('error');
        rethrow;
      }
    } catch (_) {
      // Silent — the manual "Sync calls" button + its retry/backoff own the error UX.
    } finally {
      _running = false;
      if (_rerunRequested) {
        _rerunRequested = false;
        if (_sessionKey != null) unawaited(_maybeSync());
      }
    }
  }

  /// Day 101 — mirror the worker's run inputs to SharedPreferences (the native [CallSyncWorker]
  /// reads them under the `flutter.` prefix): the API root and the office-SIM gate decision.
  /// `bg_office_sub_id` = -1 means "no office filter" (read all SIMs); `bg_sync_allowed` gates the
  /// worker entirely so a paused/owner state never uploads. Best-effort.
  Future<NativeCallSyncReconcileResult> _persistBgConfig(
    OfficeSimResolution office,
    TenantSettings? tenant,
    int runEpoch,
  ) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      // Commit protocol for the native reader: disable first, write every dependent field, stamp
      // a generation, then enable LAST. A worker can therefore see either the complete old config
      // or the complete new config, never a token/SIM/disclosure mixture.
      await prefs.setBool('anvatrix.bg_sync_allowed', false);
      if (!_sessionIsCurrent(runEpoch)) {
        return NativeCallSyncReconcileResult.supportedFailure;
      }
      await prefs.setString('anvatrix.api_base_url', Env.apiBaseUrl);
      await prefs.setInt(
        'anvatrix.bg_office_sub_id',
        office.officeSubscriptionId ?? -1,
      );
      final selectedSim = switch (office.state) {
        OfficeSimState.selectedPresent ||
        OfficeSimState.selectedAbsent => await _officeSimPref.load(),
        _ => null,
      };
      await prefs.setString(
        'anvatrix.bg_office_sim_fingerprint',
        selectedSim?.nativeHashedFingerprint ?? '',
      );
      await prefs.setBool(
        'anvatrix.call_sync_v2_enabled',
        CallSyncApi.nativeV2Enabled,
      );
      // Day 107 — the native worker uploads recordings in the background, so mirror the disclosure
      // policy it must honour. A regulated tenant's recording is offered ONLY with a STANDING
      // auto-attest proof (preamble version present); a required-but-not-auto-attest tenant has an
      // empty version → the worker omits the recording and defers it to the foreground per-call
      // attestation flow. A non-regulated tenant is required=false → recordings upload freely.
      final autoProof = CallSyncApi.autoAttestProofFor(tenant);
      await prefs.setBool(
        'anvatrix.bg_disclosure_required',
        tenant?.recordingDisclosureRequired ?? false,
      );
      await prefs.setString(
        'anvatrix.bg_disclosure_preamble_version',
        autoProof?.preambleVersion ?? '',
      );
      await prefs.setString(
        'anvatrix.bg_disclosure_language',
        autoProof?.language ?? 'en',
      );
      if (!_sessionIsCurrent(runEpoch)) {
        return NativeCallSyncReconcileResult.supportedFailure;
      }
      final previousGeneration =
          prefs.getInt('anvatrix.bg_config_generation') ?? 0;
      // Keep the rollover sentinel exactly representable by dart2js. The prior
      // signed-int64 ceiling made every web release build fail before emit;
      // 2^53-2 still allows ~9 quadrillion configuration generations.
      final nextGeneration = previousGeneration >= 0x1FFFFFFFFFFFFE
          ? 1
          : previousGeneration + 1;
      await prefs.setInt('anvatrix.bg_config_generation', nextGeneration);
      if (!_sessionIsCurrent(runEpoch)) {
        return NativeCallSyncReconcileResult.supportedFailure;
      }
      await prefs.setBool('anvatrix.bg_sync_allowed', office.state.canSync);
      if (!_sessionIsCurrent(runEpoch)) {
        return NativeCallSyncReconcileResult.supportedFailure;
      }
      // `await` matters: without it the Future escapes this try, so a throw from the reconcile
      // would propagate to the caller instead of degrading to supportedFailure the way the catch
      // below documents. Dart 3.13's unawaited_return_in_try_block lint surfaced it.
      return await _syncApi.reconcileNativeCallSync();
    } catch (_) {
      // A config/publication failure in a current build must remain native-only;
      // the previous native envelope or worker may still be live.
      return NativeCallSyncReconcileResult.supportedFailure;
    }
  }

  Future<void> _disableBgSync() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('anvatrix.bg_sync_allowed', false);
    } catch (_) {
      // best-effort; native also requires a current secure token
    }
  }

  /// Best-effort liveness ping for this resume attempt. The scheduler self-gates to Android, so
  /// we always report platform 'android'. Never throws (the API swallows transport errors).
  Future<void> _sendHeartbeat(String status) =>
      _syncApi.sendHeartbeat(status: status, platform: 'android');

  /// Exactly mirrors `call_logs_page._callsDueForSync`: a call is due unless it is in the
  /// synced-id set OR at/below the high-water minus a 7-day overlap. Combining BOTH gates
  /// matters because the synced set is capped at 5000 — once it overflows the oldest ids drop,
  /// and the set-alone logic would re-send those dropped-old calls on every resume (the server
  /// dedups them, but it is wasteful).
  List<DeviceCallLog> _dueForSync(
    List<DeviceCallLog> calls,
    CallSyncSnapshot snapshot,
    int installCutoffMs,
  ) {
    final synced = snapshot.syncedDeviceCallIds.toSet();
    final uploadedRecordings = snapshot.uploadedRecordingDeviceIds.toSet();
    final highWater = snapshot.highWaterDateMs;
    final floor = highWater == null
        ? null
        : highWater - _syncOverlapWindow.inMilliseconds;
    return calls
        .where((c) {
          // Pre-install history is NEVER uploaded (checked FIRST so it overrides even the recording
          // re-offer below — a pre-install recording must not sync either).
          if (installCutoffMs > 0 && c.dateMs < installCutoffMs) return false;
          // Mirror call_logs_page._callsDueForSync EXACTLY: always (re-)offer a call whose matched
          // recording hasn't uploaded yet, even if the metadata already synced. OEM recorders finalise
          // the file AFTER the call ends, so a call commonly enters the synced-id set BEFORE its
          // recording is matched; without this bypass that recording is never re-sent → never offered
          // → never uploaded. The server dedupes the metadata and skips already-active recordings.
          final hasPendingRecording =
              c.recording != null &&
              !uploadedRecordings.contains(c.deviceCallId);
          if (hasPendingRecording) return true;
          if (synced.contains(c.deviceCallId)) return false;
          if (floor != null && c.dateMs <= floor) return false;
          return true;
        })
        .toList(growable: false);
  }

  /// Tenant settings (recording disclosure + the office-SIM filter master switch),
  /// fetched once then cached. null on failure → callers fall back to safe defaults
  /// (disclosure off — the server still gates uploads; office filtering treated as ON).
  Future<TenantSettings?> _resolveTenant(int runEpoch) async {
    final cached = _tenant;
    if (cached != null) return cached;
    try {
      final tenant = await _settingsApi.getTenant();
      if (!_sessionIsCurrent(runEpoch)) return null;
      _tenant = tenant;
      return tenant;
    } catch (_) {
      return null;
    }
  }

  /// Mirror the office-SIM state to the backend (admin / Sync-Health), but only when it
  /// CHANGES — avoids a PATCH /auth/me on every sync. Best-effort; the in-memory cache is
  /// advanced only on success, so a failed push is retried on the next attempt. The owner
  /// (super_admin) never reaches here — _maybeSync returns early for that role.
  Future<void> _pushOfficeStatus(
    OfficeSimResolution office,
    int runEpoch,
  ) async {
    if (!_sessionIsCurrent(runEpoch)) return;
    final status = office.state.backendStatus;
    final label = office.label;
    if (status == _lastOfficeStatusPushed && label == _lastOfficeLabelPushed) {
      return;
    }
    try {
      await _settingsApi.updateOfficeSim(label: label, status: status);
      if (!_sessionIsCurrent(runEpoch)) return;
      _lastOfficeStatusPushed = status;
      _lastOfficeLabelPushed = label;
    } catch (_) {
      // best-effort; retried next attempt (cache not advanced on failure)
    }
  }
}
