import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/models/device_call_log.dart';
import 'package:anvatrix_crm/models/tenant_settings.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/call_sync_api.dart';
import 'package:anvatrix_crm/services/call_sync_scheduler.dart';
import 'package:anvatrix_crm/services/office_sim_pref.dart';
import 'package:anvatrix_crm/services/settings_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

// Day 93 — CallSyncScheduler heartbeat + auto-retry behaviour. These verify the RUNNING result
// (per the standing test rule), not just analysis: the scheduler must fire a heartbeat even on a
// zero-delta resume (nothing new to sync), and the T4 throttle-bypass must fire a fresh attempt
// only when the last SUCCESSFUL sync is badly stale.

class _FakeAppState extends AppState {
  @override
  bool get isAuthenticated => true;
}

class _FakeBridge extends CallLogBridge {
  _FakeBridge({
    required this.status,
    this.calls = const [],
    this.sims = const [],
  });
  final CallLogPermissionStatus status;
  final List<DeviceCallLog> calls;
  final List<SimInfo> sims;
  int? lastOfficeSubscriptionId;
  bool readCalls = false;

  @override
  bool get isAndroid => true;
  @override
  Future<CallLogPermissionStatus> permissionStatus() async => status;
  @override
  Future<List<SimInfo>> listSims() async => sims;
  @override
  Future<List<DeviceCallLog>> getRecentCalls({
    int? officeSubscriptionId,
  }) async {
    readCalls = true;
    lastOfficeSubscriptionId = officeSubscriptionId;
    return calls;
  }
}

class _FakeSyncApi extends CallSyncApi {
  _FakeSyncApi({
    this.snapshot = CallSyncSnapshot.empty,
    this.deviceTokenResults = const [true],
    this.nativeReconcileResult = NativeCallSyncReconcileResult.unsupported,
  }) : super(ApiClient(AppState()));

  final CallSyncSnapshot snapshot;
  final List<bool> deviceTokenResults;
  final NativeCallSyncReconcileResult nativeReconcileResult;
  final List<String> heartbeats = [];
  int syncs = 0;
  int nativeReconciles = 0;
  int deviceTokenAttempts = 0;
  List<DeviceCallLog> lastSyncedCalls = const [];

  @override
  Future<bool> hasCurrentSecureDeviceSyncToken() async => false;

  @override
  Future<bool> ensureDeviceSyncToken() async {
    deviceTokenAttempts++;
    final index = deviceTokenAttempts - 1;
    return deviceTokenResults[index < deviceTokenResults.length
        ? index
        : deviceTokenResults.length - 1];
  }

  @override
  Future<CallSyncSnapshot> loadSnapshot() async => snapshot;

  @override
  Future<NativeCallSyncReconcileResult> reconcileNativeCallSync() async {
    nativeReconciles++;
    return nativeReconcileResult;
  }

  @override
  Future<void> sendHeartbeat({String status = 'ok', String? platform}) async {
    heartbeats.add(status);
  }

  @override
  Future<CallSyncResult> syncCalls(
    List<DeviceCallLog> calls, {
    bool recordingDisclosureRequired = false,
    CallDisclosureProof? autoAttestProof,
  }) async {
    syncs++;
    lastSyncedCalls = calls;
    return CallSyncResult.zero;
  }
}

class _DelayedTokenSyncApi extends _FakeSyncApi {
  _DelayedTokenSyncApi() : super(deviceTokenResults: const [false]);

  final firstToken = Completer<bool>();

  @override
  Future<bool> ensureDeviceSyncToken() async {
    deviceTokenAttempts++;
    if (deviceTokenAttempts == 1) return firstToken.future;
    return false;
  }
}

class _FakeSettingsApi extends SettingsApi {
  _FakeSettingsApi({this.filteringEnabled = true})
    : super(ApiClient(AppState()));
  final bool filteringEnabled;
  final List<String> officeStatuses = [];
  final List<String?> officeLabels = [];

  @override
  Future<TenantSettings> getTenant() async => TenantSettings(
    name: 'X',
    industry: 'real_estate',
    recordingDisclosureRequired: false,
    recordingDisclosureConfigured: false,
    recordingDisclosureDefaultText: '',
    officeSimFilteringEnabled: filteringEnabled,
  );

  @override
  Future<AppUser> updateOfficeSim({
    String? label,
    required String status,
  }) async {
    officeLabels.add(label);
    officeStatuses.add(status);
    return const AppUser(id: 'u', tenantId: 't', role: 'user', name: 'U');
  }
}

const _granted = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Pixel',
  batteryLevelPercent: 80,
);

const _denied = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: false,
  phoneStateGranted: false,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Pixel',
  batteryLevelPercent: 80,
);

const _lowBattery = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Samsung',
  batteryLevelPercent: 9,
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

// Audit 26-Aug-2026 (P0-2). These tests assert a HEALTHY heartbeat, so the device must actually
// clear the office-SIM gate. With no SIM the gate resolves to unsetNew and the scheduler pauses
// before reading a single call — it used to report 'ok' from that paused branch, which is exactly
// the defect P0-2 fixed, and it is why these tests passed while exercising the wrong code path.
// One SIM lets OfficeSimGate auto-select it, so the healthy path is genuinely covered.
const _officeSim = SimInfo(
  subscriptionId: 11,
  slotIndex: 0,
  carrierName: 'Airtel',
  displayName: 'Airtel',
);

/// A pref that ALREADY holds the office-SIM pick. Letting OfficeSimGate auto-select it instead
/// would fire its save-notify -> republish -> one extra scheduler run, so these liveness/throttle
/// tests would see a duplicated heartbeat that has nothing to do with what they assert.
Future<OfficeSimPref> _seededOfficeSimPref() async {
  final pref = OfficeSimPref();
  await pref.save(OfficeSimSelection.fromSim(_officeSim));
  return pref;
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets(
    'fires a heartbeat on a zero-delta resume (nothing new to sync)',
    (tester) async {
      final api = _FakeSyncApi();
      final sched = CallSyncScheduler(
        api,
        _FakeBridge(
          status: _granted,
          calls: const [],
          sims: const [_officeSim],
        ),
        _FakeAppState(),
        _FakeSettingsApi(),
        await _seededOfficeSimPref(),
      );
      sched.attach();
      await _settle(tester);

      expect(api.syncs, 0, reason: 'nothing new → no /sync call');
      expect(api.heartbeats, [
        'ok',
      ], reason: 'a healthy zero-delta open still proves liveness');
      sched.dispose();
    },
  );

  testWidgets('native reconciliation is the only writer on current Android', (
    tester,
  ) async {
    final api = _FakeSyncApi(
      nativeReconcileResult: NativeCallSyncReconcileResult.success,
    );
    final bridge = _FakeBridge(
      status: _granted,
      calls: [
        DeviceCallLog(
          number: '+919800000001',
          type: DeviceCallType.outgoing,
          durationSeconds: 30,
          date: DateTime.now(),
        ),
      ],
    );
    final sched = CallSyncScheduler(
      api,
      bridge,
      _FakeAppState(),
      _FakeSettingsApi(filteringEnabled: false),
      OfficeSimPref(),
    );
    sched.attach();
    await _settle(tester);

    expect(api.nativeReconciles, 1);
    expect(
      api.syncs,
      0,
      reason: 'Dart must not compete with the native writer',
    );
    expect(
      bridge.readCalls,
      isFalse,
      reason: 'native capture owns the call-provider read on current builds',
    );
    sched.dispose();
  });

  testWidgets(
    'supported native reconciliation failure never starts the Dart writer',
    (tester) async {
      final api = _FakeSyncApi(
        nativeReconcileResult: NativeCallSyncReconcileResult.supportedFailure,
      );
      final bridge = _FakeBridge(
        status: _granted,
        calls: [
          DeviceCallLog(
            number: '+919800000001',
            type: DeviceCallType.outgoing,
            durationSeconds: 30,
            date: DateTime.now(),
          ),
        ],
      );
      final sched = CallSyncScheduler(
        api,
        bridge,
        _FakeAppState(),
        _FakeSettingsApi(filteringEnabled: false),
        OfficeSimPref(),
      );

      sched.attach();
      await _settle(tester);

      expect(api.nativeReconciles, 1);
      expect(api.syncs, 0);
      expect(
        bridge.readCalls,
        isFalse,
        reason: 'a present-but-failing bridge must remain the only writer',
      );
      expect(api.heartbeats, ['error']);
      sched.dispose();
    },
  );

  testWidgets(
    'failed device-token mint retries automatically on the next resume',
    (tester) async {
      final api = _FakeSyncApi(deviceTokenResults: const [false, true]);
      final sched = CallSyncScheduler(
        api,
        _FakeBridge(status: _granted, calls: const []),
        _FakeAppState(),
        _FakeSettingsApi(),
        OfficeSimPref(),
      );
      sched.attach();
      await _settle(tester);
      expect(api.deviceTokenAttempts, 1);

      sched.didChangeAppLifecycleState(AppLifecycleState.resumed);
      await _settle(tester);
      expect(
        api.deviceTokenAttempts,
        2,
        reason:
            'a failed background credential must never latch the session as ready',
      );
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getBool('anvatrix.bg_sync_allowed'),
        isFalse,
        reason: 'native work must remain disabled until a secure token exists',
      );
      sched.dispose();
    },
  );

  testWidgets(
    'a token minted after A→B session switch can never re-enable native sync',
    (tester) async {
      // The widget-test process has no Android secure-store plugin handler. Keep that clear on
      // its intended off-Android no-op path; the injected call-log bridge remains Android.
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final state = AppState()
        ..setSession(
          user: const AppUser(
            id: 'user-a',
            tenantId: 'tenant-a',
            role: 'user',
            name: 'A',
          ),
          accessToken: 'access-a',
          refreshToken: 'refresh-a',
        );
      final api = _DelayedTokenSyncApi();
      final sched = CallSyncScheduler(
        api,
        _FakeBridge(status: _granted, calls: const []),
        state,
        _FakeSettingsApi(),
        OfficeSimPref(),
      );
      sched.attach();
      await tester.pump();
      expect(api.deviceTokenAttempts, 1);

      state
        ..clear()
        ..setSession(
          user: const AppUser(
            id: 'user-b',
            tenantId: 'tenant-a',
            role: 'user',
            name: 'B',
          ),
          accessToken: 'access-b',
          refreshToken: 'refresh-b',
        );
      api.firstToken.complete(
        true,
      ); // stale A mint lands only after B is current
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await _settle(tester);
      debugDefaultTargetPlatformOverride = null;

      final prefs = await SharedPreferences.getInstance();
      expect(
        api.deviceTokenAttempts,
        2,
        reason: 'B gets its own fresh mint attempt',
      );
      expect(prefs.getBool('anvatrix.bg_sync_allowed'), isFalse);
      sched.dispose();
    },
  );

  testWidgets('every native config publication advances its generation', (
    tester,
  ) async {
    final api = _FakeSyncApi();
    final sched = CallSyncScheduler(
      api,
      _FakeBridge(status: _granted, calls: const []),
      _FakeAppState(),
      _FakeSettingsApi(),
      OfficeSimPref(),
    );
    sched.attach();
    await _settle(tester);
    final prefs = await SharedPreferences.getInstance();
    final first = prefs.getInt('anvatrix.bg_config_generation');
    expect(first, isNotNull);

    sched.didChangeAppLifecycleState(AppLifecycleState.resumed);
    await _settle(tester);
    final second = prefs.getInt('anvatrix.bg_config_generation');
    expect(second, greaterThan(first!));
    sched.dispose();
  });

  testWidgets('fires permission_denied heartbeat when calls cannot be read', (
    tester,
  ) async {
    final api = _FakeSyncApi();
    final sched = CallSyncScheduler(
      api,
      _FakeBridge(status: _denied),
      _FakeAppState(),
      _FakeSettingsApi(),
      OfficeSimPref(),
    );
    sched.attach();
    await _settle(tester);

    expect(api.syncs, 0);
    expect(api.heartbeats, ['permission_denied']);
    sched.dispose();
  });

  testWidgets(
    'low battery still syncs metadata and defers only recording upload',
    (tester) async {
      final api = _FakeSyncApi();
      final sched = CallSyncScheduler(
        api,
        _FakeBridge(
          status: _lowBattery,
          calls: [
            DeviceCallLog(
              number: '+919800000001',
              type: DeviceCallType.outgoing,
              durationSeconds: 30,
              date: DateTime.now(),
            ),
          ],
        ),
        _FakeAppState(),
        _FakeSettingsApi(filteringEnabled: false),
        OfficeSimPref(),
      );
      sched.attach();
      await _settle(tester);

      expect(api.syncs, 1, reason: 'small call metadata must never be paused');
      expect(api.heartbeats, ['low_battery_skip']);
      sched.dispose();
    },
  );

  testWidgets(
    'T4: a never-succeeded (>2h-stale) state bypasses the 10-min resume throttle',
    (tester) async {
      // Empty snapshot → lastSuccessAt is null → counts as stale → the second resume bypasses.
      final api = _FakeSyncApi();
      final sched = CallSyncScheduler(
        api,
        _FakeBridge(
          status: _granted,
          calls: const [],
          sims: const [_officeSim],
        ),
        _FakeAppState(),
        _FakeSettingsApi(),
        await _seededOfficeSimPref(),
      );
      sched.attach(); // run #1
      await _settle(tester);
      sched.didChangeAppLifecycleState(
        AppLifecycleState.resumed,
      ); // within throttle, but stale → run #2
      await _settle(tester);

      expect(api.heartbeats, [
        'ok',
        'ok',
      ], reason: 'stale success bypasses the throttle');
      sched.dispose();
    },
  );

  testWidgets(
    'a fresh successful sync holds the 10-min throttle (no second run)',
    (tester) async {
      final fresh = CallSyncSnapshot(
        lastAttemptAt: DateTime.now(),
        lastSuccessAt: DateTime.now(),
      );
      final api = _FakeSyncApi(snapshot: fresh);
      final sched = CallSyncScheduler(
        api,
        _FakeBridge(
          status: _granted,
          calls: const [],
          sims: const [_officeSim],
        ),
        _FakeAppState(),
        _FakeSettingsApi(),
        await _seededOfficeSimPref(),
      );
      sched.attach(); // run #1
      await _settle(tester);
      sched.didChangeAppLifecycleState(
        AppLifecycleState.resumed,
      ); // throttled + fresh → no run
      await _settle(tester);

      expect(api.heartbeats, [
        'ok',
      ], reason: 'a recent success must not bypass the throttle');
      sched.dispose();
    },
  );

  testWidgets('T4: a stale state does NOT bypass while a failure backoff is armed', (
    tester,
  ) async {
    // lastSuccessAt null → stale (bypass would normally fire), but nextRetryAt in the future →
    // retryBlocked → the bypass MUST be suppressed so a hard-failing sync is not hammered.
    final blocked = CallSyncSnapshot(
      lastAttemptAt: DateTime.now().subtract(const Duration(hours: 3)),
      nextRetryAt: DateTime.now().add(const Duration(minutes: 5)),
    );
    final api = _FakeSyncApi(snapshot: blocked);
    final sched = CallSyncScheduler(
      api,
      _FakeBridge(status: _granted, calls: const [], sims: const [_officeSim]),
      _FakeAppState(),
      _FakeSettingsApi(),
      await _seededOfficeSimPref(),
    );
    sched.attach(); // run #1
    await _settle(tester);
    sched.didChangeAppLifecycleState(
      AppLifecycleState.resumed,
    ); // throttled + stale + retryBlocked → no run
    await _settle(tester);

    expect(
      api.heartbeats,
      ['ok'],
      reason:
          'retryBlocked must suppress the stale-success bypass (no hammering a failing sync)',
    );
    sched.dispose();
  });

  // ── Office-SIM-only call tracking ────────────────────────────────────────────
  const airtelSim = SimInfo(
    subscriptionId: 2,
    slotIndex: 0,
    carrierName: 'Airtel',
    displayName: 'Airtel',
  );
  const jioSim = SimInfo(
    subscriptionId: 5,
    slotIndex: 1,
    carrierName: 'Jio',
    displayName: 'Jio',
  );
  // Dated NOW so these office-SIM cases exercise SIM filtering in isolation — a fresh install's
  // install-day cutoff (start of today) would otherwise exclude an old fixed date.
  DeviceCallLog mkCall(String number, int subId) => DeviceCallLog(
    number: number,
    type: DeviceCallType.outgoing,
    durationSeconds: 30,
    date: DateTime.now(),
    subscriptionId: subId,
  );

  testWidgets(
    'office SIM present: tells native to keep only the office SIM + drops strays',
    (tester) async {
      await OfficeSimPref().save(OfficeSimSelection.fromSim(airtelSim));
      final api = _FakeSyncApi();
      // The native layer returns BOTH (simulating a layer that did not filter) — the
      // scheduler's defensive pass must still drop the personal-SIM row.
      final bridge = _FakeBridge(
        status: _granted,
        calls: [mkCall('+919800000001', 2), mkCall('+919700000002', 5)],
        sims: const [airtelSim, jioSim],
      );
      final sched = CallSyncScheduler(
        api,
        bridge,
        _FakeAppState(),
        _FakeSettingsApi(),
        OfficeSimPref(),
      );
      sched.attach();
      await _settle(tester);

      expect(
        bridge.lastOfficeSubscriptionId,
        2,
        reason: 'native layer is told to keep only the office SIM',
      );
      expect(api.lastSyncedCalls.map((c) => c.number), [
        '+919800000001',
      ], reason: 'the stray personal-SIM row is dropped before sync');
      sched.dispose();
    },
  );

  testWidgets(
    'office SIM absent: pauses (never reads/syncs) and flags selected_absent',
    (tester) async {
      await OfficeSimPref().save(OfficeSimSelection.fromSim(airtelSim));
      final api = _FakeSyncApi();
      final settings = _FakeSettingsApi();
      // Active list has only a different (personal) SIM — the office SIM was removed.
      final bridge = _FakeBridge(
        status: _granted,
        calls: [mkCall('+919700000002', 5)],
        sims: const [jioSim],
      );
      final sched = CallSyncScheduler(
        api,
        bridge,
        _FakeAppState(),
        settings,
        OfficeSimPref(),
      );
      sched.attach();
      await _settle(tester);

      expect(
        api.syncs,
        0,
        reason: 'office SIM gone → never sync (no personal leak)',
      );
      expect(
        bridge.readCalls,
        isFalse,
        reason: 'calls are not even read when paused',
      );
      expect(settings.officeStatuses, contains('selected_absent'));
      sched.dispose();
    },
  );

  testWidgets('tenant filtering disabled: reads ALL SIMs (no office filter)', (
    tester,
  ) async {
    final api = _FakeSyncApi();
    final settings = _FakeSettingsApi(filteringEnabled: false);
    final bridge = _FakeBridge(
      status: _granted,
      calls: [mkCall('+919800000001', 2), mkCall('+919700000002', 5)],
      sims: const [],
    );
    final sched = CallSyncScheduler(
      api,
      bridge,
      _FakeAppState(),
      settings,
      OfficeSimPref(),
    );
    sched.attach();
    await _settle(tester);

    expect(
      bridge.lastOfficeSubscriptionId,
      isNull,
      reason: 'disabled → no SIM filter passed to native',
    );
    expect(
      api.lastSyncedCalls.length,
      2,
      reason: 'all SIMs sync when filtering is off',
    );
    expect(settings.officeStatuses, contains('disabled'));
    sched.dispose();
  });

  testWidgets(
    'single-SIM device: auto-selects the only SIM (no prompt) and persists it',
    (tester) async {
      const onlySim = SimInfo(
        subscriptionId: 7,
        slotIndex: 0,
        carrierName: 'Vi',
        displayName: 'Vi',
      );
      final api = _FakeSyncApi();
      final settings = _FakeSettingsApi();
      final bridge = _FakeBridge(
        status: _granted,
        calls: [mkCall('+919800000001', 7)],
        sims: const [onlySim],
      );
      final sched = CallSyncScheduler(
        api,
        bridge,
        _FakeAppState(),
        settings,
        OfficeSimPref(),
      );
      sched.attach();
      await _settle(tester);

      expect(
        bridge.lastOfficeSubscriptionId,
        7,
        reason: 'lone SIM auto-selected as office',
      );
      expect(settings.officeStatuses, contains('selected_present'));
      final saved = await OfficeSimPref().load();
      expect(
        saved?.subscriptionIdHint,
        7,
        reason: 'persisted so the next launch does not prompt',
      );
      sched.dispose();
    },
  );

  // ── Recording-retry: a recording finalised AFTER the call first synced ───────────
  testWidgets('re-offers an already-synced call whose recording has not uploaded yet', (
    tester,
  ) async {
    // OEM call-recorders finalise the audio file seconds-to-minutes after a call ends, so a call
    // routinely enters the synced-id set BEFORE its recording is matched. The synced call with a
    // pending (matched, not-yet-uploaded) recording MUST be re-sent so /sync can re-offer it and
    // the upload pass can run; a synced call with NO recording must stay excluded.
    final withRec = DeviceCallLog(
      number: '+919800000001',
      type: DeviceCallType.outgoing,
      durationSeconds: 42,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      recording: DeviceRecordingMatch(
        path: '/sdcard/rec/a.m4a',
        fileName: 'a.m4a',
        sourceRoot: '/sdcard/rec',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1700000001000),
        counterpartNumber: '+919800000001',
        sizeBytes: 1024,
        mimeType: 'audio/mp4',
        matchedDeltaMs: 1000,
        durationMs: 42000,
      ),
    );
    final noRec = mkCall('+919700000002', 5);
    // Both already synced; neither recording uploaded.
    final snapshot = CallSyncSnapshot(
      lastAttemptAt: DateTime.now(),
      lastSuccessAt: DateTime.now(),
      syncedDeviceCallIds: [withRec.deviceCallId, noRec.deviceCallId],
    );
    final api = _FakeSyncApi(snapshot: snapshot);
    final bridge = _FakeBridge(status: _granted, calls: [withRec, noRec]);
    final sched = CallSyncScheduler(
      api,
      bridge,
      _FakeAppState(),
      _FakeSettingsApi(filteringEnabled: false),
      OfficeSimPref(),
    );
    sched.attach();
    await _settle(tester);

    expect(
      api.lastSyncedCalls.map((c) => c.number),
      ['+919800000001'],
      reason:
          'only the synced call with a pending recording is re-offered for upload',
    );
    sched.dispose();
  });

  // ── Install-date cutoff: a fresh install never backfills pre-install history ──────
  testWidgets('fresh install: never backfills the phones pre-install call history', (
    tester,
  ) async {
    // Empty snapshot → fresh install → cutoff = start of today. A 40-day-old (pre-install) call
    // must stay on the device and never reach the CRM; an install-day call still syncs.
    final now = DateTime.now();
    final todayCall = DeviceCallLog(
      number: '+919800000001',
      type: DeviceCallType.outgoing,
      durationSeconds: 30,
      date: now,
    );
    final preInstallCall = DeviceCallLog(
      number: '+919700000002',
      type: DeviceCallType.outgoing,
      durationSeconds: 30,
      date: now.subtract(const Duration(days: 40)),
    );
    final api = _FakeSyncApi(); // empty snapshot → treated as a fresh install
    final bridge = _FakeBridge(
      status: _granted,
      calls: [todayCall, preInstallCall],
    );
    final sched = CallSyncScheduler(
      api,
      bridge,
      _FakeAppState(),
      _FakeSettingsApi(filteringEnabled: false),
      OfficeSimPref(),
    );
    sched.attach();
    await _settle(tester);

    expect(
      api.lastSyncedCalls.map((c) => c.number),
      ['+919800000001'],
      reason:
          'only the install-day call syncs; the 40-day-old pre-install call is never backfilled',
    );
    sched.dispose();
  });
}
