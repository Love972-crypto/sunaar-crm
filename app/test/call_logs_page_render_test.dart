import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/date_format.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/call_log_entry.dart';
import 'package:anvatrix_crm/models/device_call_log.dart';
import 'package:anvatrix_crm/models/tenant_settings.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/call_logs_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/call_audio_player.dart';
import 'package:anvatrix_crm/services/call_log_api.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/call_sync_api.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/office_sim_pref.dart';
import 'package:anvatrix_crm/services/settings_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/stat_grid.dart';

/// Minimal in-memory audio handle so play taps never touch the real just_audio plugin.
class _FakeAudioHandle implements CallAudioHandle {
  final _state = StreamController<CallPlayerState>.broadcast();
  final _pos = StreamController<Duration>.broadcast();
  final _dur = StreamController<Duration?>.broadcast();

  @override
  Stream<CallPlayerState> get stateStream => _state.stream;
  @override
  Stream<Duration> get positionStream => _pos.stream;
  @override
  Stream<Duration?> get durationStream => _dur.stream;

  @override
  Future<void> setUrl(String url) async =>
      _dur.add(const Duration(seconds: 60));
  @override
  Future<void> setFilePath(String path) async =>
      _dur.add(const Duration(seconds: 60));
  @override
  Future<void> play() async => _state.add(CallPlayerState.playing);
  @override
  Future<void> pause() async => _state.add(CallPlayerState.paused);
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> stop() async {}
  @override
  Future<void> dispose() async {
    await _state.close();
    await _pos.close();
    await _dur.close();
  }
}

/// Serves the agent's own server call history for the day-merge feature (23-Jul-2026).
class _FakeReportApi extends CallLogApi {
  _FakeReportApi(this.entries) : super(ApiClient(AppState()));

  final List<CoachingQueueEntry> entries;
  int recordingUrlCalls = 0;

  @override
  Future<CoachingQueuePage> fetchReport({
    String? agentId,
    String? branchId,
    String? from,
    String? to,
    String? q,
    String? callType,
    String? durationBucket,
    String? leadState,
    String? recordingState,
    String? before,
    String? beforeId,
    int? limit,
  }) async => CoachingQueuePage(entries: entries, hasMore: false);

  @override
  Future<String> fetchRecordingUrl(
    String callId, {
    bool download = false,
  }) async {
    recordingUrlCalls += 1;
    return 'https://example.test/rec-$callId.mp3';
  }
}

class _FakeCallLogBridge extends CallLogBridge {
  _FakeCallLogBridge({
    required this.status,
    this.calls = const [],
    this.callsError,
    this.sims = const [],
  });

  CallLogPermissionStatus status;
  List<DeviceCallLog> calls;
  Object? callsError;
  List<SimInfo> sims;
  int permissionRequests = 0;
  int permissionStatusReads = 0;
  int recentCallReads = 0;

  @override
  Future<CallLogPermissionStatus> permissionStatus() async {
    permissionStatusReads++;
    return status;
  }

  @override
  Future<CallLogPermissionStatus> requestPermissions() async {
    permissionRequests++;
    return status;
  }

  @override
  Future<List<SimInfo>> listSims() async => sims;

  @override
  Future<List<DeviceCallLog>> getRecentCalls({
    int? officeSubscriptionId,
  }) async {
    recentCallReads++;
    final error = callsError;
    if (error != null) throw error;
    return calls;
  }
}

class _FakeCallSyncApi extends CallSyncApi {
  _FakeCallSyncApi({
    CallSyncResult? result,
    this.uploadSummary = RecordingUploadSummary.zero,
    this.syncCompleter,
    this.nativeReconcileResult = NativeCallSyncReconcileResult.unsupported,
  }) : result =
           result ??
           const CallSyncResult(
             received: 3,
             inserted: 2,
             deduped: 1,
             matchedCustomers: 1,
             createdLeads: 1,
             skippedInvalidNumbers: 0,
             skippedPrivateNumbers: 1,
             skippedLeadLimit: 0,
             skippedDisclosureShort: 0,
             skippedDisclosureMetadata: 0,
           ),
       super(ApiClient(AppState()));

  final CallSyncResult result;
  final RecordingUploadSummary uploadSummary;
  final Completer<CallSyncResult>? syncCompleter;
  final NativeCallSyncReconcileResult nativeReconcileResult;
  int syncs = 0;
  int recordSuccessCalls = 0;
  int recordingUploadCalls = 0;
  List<DeviceCallLog> lastCalls = const [];
  bool? lastRecordingDisclosureRequired;
  CallDisclosureProof? lastAutoAttestProof;

  @override
  Future<NativeCallSyncReconcileResult> reconcileNativeCallSync() async =>
      nativeReconcileResult;

  @override
  Future<CallSyncResult> syncCalls(
    List<DeviceCallLog> calls, {
    bool recordingDisclosureRequired = false,
    CallDisclosureProof? autoAttestProof,
  }) async {
    syncs++;
    lastCalls = calls;
    lastRecordingDisclosureRequired = recordingDisclosureRequired;
    lastAutoAttestProof = autoAttestProof;
    if (syncCompleter != null) return syncCompleter!.future;
    return result;
  }

  @override
  Future<CallSyncSnapshot> recordSuccess(
    CallSyncResult result, {
    int? highWaterDateMs,
    Iterable<String> syncedDeviceCallIds = const [],
  }) {
    recordSuccessCalls++;
    return super.recordSuccess(
      result,
      highWaterDateMs: highWaterDateMs,
      syncedDeviceCallIds: syncedDeviceCallIds,
    );
  }

  @override
  Future<RecordingUploadSummary> uploadPendingRecordings(
    List<DeviceCallLog> calls,
    CallSyncResult result, {
    CallDisclosureProof? autoAttestProof,
  }) async {
    recordingUploadCalls++;
    return uploadSummary;
  }
}

class _FakeSettingsApi extends SettingsApi {
  _FakeSettingsApi({this.tenant = _tenantSettings})
    : super(ApiClient(AppState()));

  final TenantSettings tenant;
  String? lastOfficeSimStatus;
  String? lastOfficeSimLabel;

  @override
  Future<TenantSettings> getTenant() async => tenant;

  // Office-SIM mirror is best-effort UX telemetry — record the call, no network.
  @override
  Future<AppUser> updateOfficeSim({
    String? label,
    required String status,
  }) async {
    lastOfficeSimLabel = label;
    lastOfficeSimStatus = status;
    return _user;
  }
}

class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(this.matches) : super(ApiClient(AppState()));

  final Map<String, LeadPhoneMatch> matches;

  @override
  Future<Map<String, LeadPhoneMatch>> lookupPhones(
    Iterable<String> phones,
  ) async => {for (final phone in phones) phone: ?matches[phone]};
}

const _tenantSettings = TenantSettings(
  name: 'Anvatrix',
  industry: 'real_estate',
  recordingDisclosureRequired: false,
  recordingDisclosureConfigured: false,
  recordingDisclosureDefaultText:
      'This call may be recorded for quality, training and record keeping.',
  // These render tests exercise the call-list UI, not office-SIM filtering (which is
  // covered by office_sim_test.dart + call_sync_scheduler_test.dart). Keep filtering OFF
  // so every device call renders exactly as before.
  officeSimFilteringEnabled: false,
);

const _regulatedTenantMissingPreamble = TenantSettings(
  name: 'Anvatrix Finance',
  industry: 'loan_dsa',
  recordingDisclosureRequired: true,
  recordingDisclosureConfigured: false,
  recordingDisclosureDefaultText:
      'This call may be recorded for quality, training and record keeping.',
  officeSimFilteringEnabled: false,
);

const _regulatedTenantConfigured = TenantSettings(
  name: 'Anvatrix Finance',
  industry: 'loan_dsa',
  recordingDisclosureRequired: true,
  recordingDisclosureConfigured: true,
  recordingDisclosurePreamble:
      'This call may be recorded for quality and compliance. By continuing you consent.',
  recordingDisclosureDefaultText:
      'This call may be recorded for quality, training and record keeping.',
  officeSimFilteringEnabled: false,
);

const _regulatedTenantAutoAttest = TenantSettings(
  name: 'Anvatrix Finance',
  industry: 'loan_dsa',
  recordingDisclosureRequired: true,
  recordingDisclosureConfigured: true,
  recordingDisclosureAutoAttest: true,
  recordingDisclosurePreamble:
      'This call may be recorded for quality and compliance. By continuing you consent.',
  recordingDisclosureDefaultText:
      'This call may be recorded for quality, training and record keeping.',
  officeSimFilteringEnabled: false,
);

// Office-SIM filtering ON (most tenants are this; the picker prompt only matters here).
const _officeFilterTenant = TenantSettings(
  name: 'Anvatrix',
  industry: 'real_estate',
  recordingDisclosureRequired: false,
  recordingDisclosureConfigured: false,
  officeSimFilteringEnabled: true,
);

const _airtelSim = SimInfo(
  subscriptionId: 2,
  slotIndex: 0,
  carrierName: 'Airtel',
  displayName: 'Airtel',
  number: '+919812343344',
);
const _jioSim = SimInfo(
  subscriptionId: 5,
  slotIndex: 1,
  carrierName: 'Jio',
  displayName: 'Jio',
);

const _user = AppUser(
  id: 'u1',
  tenantId: 't1',
  role: 'admin',
  name: 'Ada Admin',
  isCrmUser: true,
);

const _otherUser = AppUser(
  id: 'u2',
  tenantId: 't2',
  role: 'admin',
  name: 'Grace Admin',
  isCrmUser: true,
);

const _granted = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: true,
  mediaAudioGranted: true,
  manageStorageRequired: true,
  manageStorageGranted: false,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: false,
  oemAutostartRequired: true,
  manufacturer: 'Xiaomi',
  batteryLevelPercent: 72,
  recordingSearchRoots: [
    '/storage/emulated/0/MIUI/sound_recorder/call_rec',
    '/storage/emulated/0/Recordings/Call',
  ],
);

const _denied = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: false,
  phoneStateGranted: false,
  mediaAudioRequired: true,
  mediaAudioGranted: false,
  manageStorageRequired: true,
  manageStorageGranted: false,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: false,
  oemAutostartRequired: true,
  manufacturer: 'Xiaomi',
  batteryLevelPercent: 72,
  recordingSearchRoots: [
    '/storage/emulated/0/MIUI/sound_recorder/call_rec',
    '/storage/emulated/0/Recordings/Call',
  ],
);

const _lowBattery = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Samsung',
  batteryLevelPercent: 9,
);

const _halfGranted = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: false,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Nothing',
  batteryLevelPercent: 64,
);

const _unknownBattery = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Pixel',
);

Widget _host(
  _FakeCallLogBridge bridge, {
  _FakeCallSyncApi? sync,
  _FakeSettingsApi? settings,
  CustomerApi? customerApi,
  OfficeSimPref? officeSimPref,
  CallLogApi? reportApi,
  CallAudioHandle Function()? audioFactory,
  AppState? state,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final appState = state ?? (AppState()..updateCurrentUser(_user));
  final api = ApiClient(appState);
  final syncApi = sync ?? _FakeCallSyncApi();
  final settingsApi = settings ?? _FakeSettingsApi();
  final notificationApi = NotificationApi(api);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      Provider<CallLogBridge>.value(value: bridge),
      Provider<CallSyncApi>.value(value: syncApi),
      Provider<SettingsApi>.value(value: settingsApi),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: CallLogsPage(
        service: bridge,
        syncApi: syncApi,
        settingsApi: settingsApi,
        customerApi: customerApi,
        officeSimPref: officeSimPref ?? OfficeSimPref(),
        reportApi: reportApi,
        audioFactory: audioFactory,
      ),
    ),
  );
}

Future<void> _pumpPage(
  WidgetTester tester,
  _FakeCallLogBridge bridge, {
  _FakeCallSyncApi? sync,
  _FakeSettingsApi? settings,
  CustomerApi? customerApi,
  OfficeSimPref? officeSimPref,
  CallLogApi? reportApi,
  CallAudioHandle Function()? audioFactory,
  AppState? state,
}) async {
  await tester.pumpWidget(
    _host(
      bridge,
      sync: sync,
      settings: settings,
      customerApi: customerApi,
      officeSimPref: officeSimPref,
      reportApi: reportApi,
      audioFactory: audioFactory,
      state: state,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _scrollTo(WidgetTester tester, Finder finder) async {
  await tester.scrollUntilVisible(
    finder,
    260,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pump();
}

List<DeviceCallLog> _calls() => [
  DeviceCallLog(
    number: '+919811122233',
    cachedName: 'Rina Buyer',
    type: DeviceCallType.incoming,
    durationSeconds: 142,
    date: DateTime.now().subtract(const Duration(minutes: 12)),
    recording: DeviceRecordingMatch(
      path:
          '/storage/emulated/0/MIUI/sound_recorder/call_rec/CallRec_20260618_153012_9811122233.m4a',
      fileName: 'CallRec_20260618_153012_9811122233.m4a',
      sourceRoot: '/storage/emulated/0/MIUI/sound_recorder/call_rec',
      timestamp: DateTime.now().subtract(const Duration(minutes: 12)),
      counterpartNumber: '+919811122233',
      durationMs: 142000,
      sizeBytes: 512000,
      mimeType: 'audio/mp4',
      matchedDeltaMs: 1200,
    ),
  ),
  // All fixture calls sit within the last ~90 minutes: the page is DAY-scoped to today
  // (23-Jul-2026), so a yesterday-dated fixture would silently vanish from every list/KPI
  // assertion (and minutes-based offsets stay midnight-safe on late test runs).
  DeviceCallLog(
    number: '+919822233344',
    cachedName: 'Karan Lead',
    type: DeviceCallType.outgoing,
    durationSeconds: 65,
    date: DateTime.now().subtract(const Duration(minutes: 90)),
  ),
  DeviceCallLog(
    number: '',
    type: DeviceCallType.missed,
    durationSeconds: 0,
    date: DateTime.now().subtract(const Duration(minutes: 45)),
  ),
];

List<DeviceCallLog> _windowCalls() => List.generate(
  51,
  (index) => DeviceCallLog(
    number: '+9199000${(index + 1).toString().padLeft(5, '0')}',
    cachedName: 'Window call ${index + 1}',
    type: DeviceCallType.incoming,
    durationSeconds: 30 + index,
    date: DateTime.now().subtract(Duration(minutes: index + 1)),
  ),
);

void main() {
  setUp(() {
    // Default the render tests to an EXISTING agent (install cutoff 0 → full device history is
    // shown) so the 1-day-old fixture call isn't dropped by the install-date gate. A fresh
    // install's "data starts on install day" cutoff is covered by call_sync_scheduler_test.
    SharedPreferences.setMockInitialValues({
      'flutter.anvatrix.call_sync.install_cutoff_ms': 0,
    });
  });

  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [1023.0, 1024.0]) {
      testWidgets(
        'local calls use ${width >= 1024 ? 'an atomic paged table' : 'cards'} '
        'at ${width.toInt()} in ${mode.name} mode',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 2000);
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.pumpWidget(
            _host(
              _FakeCallLogBridge(status: _granted, calls: _calls()),
              themeMode: mode,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 400));

          expect(
            find.byType(DataTable),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          expect(find.text('Rina Buyer'), findsWidgets);
          expect(
            find.text('Total pages: 1 | Records: 3'),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          // The day scope owns dates via the header pill (23-Jul-2026) — no Date filter.
          expect(
            find.byKey(const ValueKey('call-logs-day-pill')),
            findsOneWidget,
          );
          expect(
            find.byKey(const ValueKey('call-logs-settings-button')),
            findsOneWidget,
          );
          if (width >= 1024) {
            expect(find.byType(FilterFab), findsNothing);
            for (final label in const [
              'Call type',
              'Duration',
              'Recording',
              'Lead',
            ]) {
              expect(find.byTooltip('$label filter'), findsOneWidget);
            }
            expect(find.byTooltip('Add lead'), findsWidgets);
            expect(find.byTooltip('Play recording'), findsOneWidget);
            expect(find.byTooltip('Recording details'), findsOneWidget);
          } else {
            final fab = tester.widget<FilterFab>(find.byType(FilterFab));
            expect(fab.filters.map((filter) => filter.label), [
              'Call type',
              'Duration',
              'Recording',
              'Lead',
            ]);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('compact local calls reveal the loaded device set 50 at a time', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 1400);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      _host(_FakeCallLogBridge(status: _granted, calls: _windowCalls())),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Window call 51'), findsNothing);
    final scrollable = find.ancestor(
      of: find.byKey(const ValueKey('in-memory-window-sliver-list')),
      matching: find.byType(Scrollable),
    );
    expect(scrollable, findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('in-memory-window-load-more')),
      2200,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const ValueKey('in-memory-window-load-more')));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Window call 51'),
      800,
      scrollable: scrollable,
    );

    expect(find.text('Window call 51'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test(
    'same-day connected callback resolves a normalized local missed call',
    () {
      final missed = DeviceCallLog(
        number: '09358402382',
        type: DeviceCallType.missed,
        durationSeconds: 0,
        date: DateTime.utc(2026, 7, 10, 2),
      );
      final callback = DeviceCallLog(
        number: '+91 93584-02382',
        type: DeviceCallType.outgoing,
        durationSeconds: 45,
        date: DateTime.utc(2026, 7, 10, 8),
      );

      expect(
        unresolvedLocalMissedDeviceIds([missed, callback]),
        isNot(contains(missed.deviceCallId)),
      );
    },
  );

  test(
    'zero-duration, next-IST-day, and private calls do not resolve misses',
    () {
      final missed = DeviceCallLog(
        number: '+919358402382',
        type: DeviceCallType.missed,
        durationSeconds: 0,
        date: DateTime.utc(2026, 7, 10, 2),
      );
      final zeroDuration = DeviceCallLog(
        number: '9358402382',
        type: DeviceCallType.outgoing,
        durationSeconds: 0,
        date: DateTime.utc(2026, 7, 10, 8),
      );
      final nextIstDay = DeviceCallLog(
        number: '9358402382',
        type: DeviceCallType.outgoing,
        durationSeconds: 30,
        date: DateTime.utc(2026, 7, 10, 20),
      );
      final rejected = DeviceCallLog(
        number: '9358402382',
        type: DeviceCallType.rejected,
        durationSeconds: 30,
        date: DateTime.utc(2026, 7, 10, 9),
      );
      final privateMiss = DeviceCallLog(
        number: '',
        type: DeviceCallType.missed,
        durationSeconds: 0,
        date: DateTime.utc(2026, 7, 10, 3),
      );
      final privateConnected = DeviceCallLog(
        number: '',
        type: DeviceCallType.incoming,
        durationSeconds: 20,
        date: DateTime.utc(2026, 7, 10, 4),
      );

      final unresolved = unresolvedLocalMissedDeviceIds([
        missed,
        zeroDuration,
        nextIstDay,
        rejected,
        privateMiss,
        privateConnected,
      ]);
      expect(
        unresolved,
        containsAll([missed.deviceCallId, privateMiss.deviceCallId]),
      );
    },
  );

  test('rejected behaves like missed; blocked never does (2026-07-22)', () {
    final resolvedRejected = DeviceCallLog(
      number: '+919876500011',
      type: DeviceCallType.rejected,
      durationSeconds: 0,
      date: DateTime.utc(2026, 7, 10, 2),
    );
    final callback = DeviceCallLog(
      number: '9876500011',
      type: DeviceCallType.outgoing,
      durationSeconds: 40,
      date: DateTime.utc(2026, 7, 10, 8),
    );
    final openRejected = DeviceCallLog(
      number: '+919876500022',
      type: DeviceCallType.rejected,
      durationSeconds: 0,
      date: DateTime.utc(2026, 7, 10, 3),
    );
    final blocked = DeviceCallLog(
      number: '+919876500033',
      type: DeviceCallType.blocked,
      durationSeconds: 0,
      date: DateTime.utc(2026, 7, 10, 4),
    );

    final unresolved = unresolvedLocalMissedDeviceIds([
      resolvedRejected,
      callback,
      openRejected,
      blocked,
    ]);
    expect(unresolved, isNot(contains(resolvedRejected.deviceCallId)));
    expect(unresolved, contains(openRejected.deviceCallId));
    expect(unresolved, isNot(contains(blocked.deviceCallId)));
  });

  testWidgets('Missed KPI excludes a connected same-day callback', (
    tester,
  ) async {
    final missed = DeviceCallLog(
      number: '09358402382',
      type: DeviceCallType.missed,
      durationSeconds: 0,
      date: DateTime.utc(2026, 7, 10, 2),
    );
    final callback = DeviceCallLog(
      number: '+91 93584-02382',
      type: DeviceCallType.outgoing,
      durationSeconds: 45,
      date: DateTime.utc(2026, 7, 10, 8),
    );
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: [callback, missed]),
    );

    await _scrollTo(tester, find.text('Missed'));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is StatTile &&
            widget.label == 'Missed' &&
            widget.value == '0',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    // Owner rule 2026-07-22: unresolved rejected/voicemail are missed-LIKE and DO
    // count in the Missed KPI; blocked/unknown never do. Labels stay exact.
    'non-direction types keep exact labels; only missed-like inflate Missed',
    (tester) async {
      final at = DateTime.now().subtract(const Duration(minutes: 5));
      final calls = [
        DeviceCallLog(
          number: '+919300000001',
          type: DeviceCallType.rejected,
          durationSeconds: 0,
          date: at,
        ),
        DeviceCallLog(
          number: '+919300000002',
          type: DeviceCallType.blocked,
          durationSeconds: 0,
          date: at.subtract(const Duration(minutes: 1)),
        ),
        DeviceCallLog(
          number: '+919300000003',
          type: DeviceCallType.voicemail,
          durationSeconds: 12,
          date: at.subtract(const Duration(minutes: 2)),
        ),
        DeviceCallLog(
          number: '+919300000004',
          type: DeviceCallType.unknown,
          durationSeconds: 0,
          date: at.subtract(const Duration(minutes: 3)),
        ),
      ];
      await _pumpPage(
        tester,
        _FakeCallLogBridge(status: _granted, calls: calls),
      );

      await _scrollTo(tester, find.text('Missed'));
      // Unresolved rejected + voicemail count (2); blocked + unknown never do.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is StatTile &&
              widget.label == 'Missed' &&
              widget.value == '2',
        ),
        findsOneWidget,
      );
      for (final label in const [
        'Rejected',
        'Blocked',
        'Voicemail',
        'Unknown',
      ]) {
        await _scrollTo(tester, find.text(label));
        expect(find.text(label), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unsupported platforms show a clear Android-only state', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: CallLogPermissionStatus.unsupported()),
    );

    expect(find.text('Call logs'), findsOneWidget);
    // No descriptive header subtitle anywhere (product direction) — the Android-only state is
    // carried by the body empty-state, not a tagline under the title.
    expect(find.text('Android device required'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('denied call-log permission shows a grant CTA and no sample data', (
    tester,
  ) async {
    final bridge = _FakeCallLogBridge(status: _denied);
    await _pumpPage(tester, bridge);

    // Approved W3 copy (Call log · OS PERMISSION DENIED): the card names the
    // state and then says what it costs, rather than only asking for the grant.
    expect(find.text('Call log access is off'), findsOneWidget);
    expect(find.text('Until this is on:'), findsOneWidget);
    expect(find.text('Allow access'), findsWidgets);
    expect(find.text('Phone sync setup'), findsOneWidget);
    expect(find.text('Battery unrestricted'), findsOneWidget);
    expect(find.text('Recording files'), findsOneWidget);
    // The OEM guide text is gone (Issue 3) — the recording-folder picker is the affordance now.
    expect(find.text('Choose recording folder'), findsOneWidget);
    expect(find.textContaining('Team'), findsNothing);
    expect(find.text('Rina Buyer'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('partial phone permissions do not show sync-ready controls', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _halfGranted, calls: _calls()),
    );

    expect(find.text('Phone sync setup'), findsOneWidget);
    expect(find.text('Phone state'), findsOneWidget);
    expect(find.text('Ready to sync'), findsNothing);
    expect(find.text('Rina Buyer'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('call read failures keep permission context and show retry', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _FakeCallLogBridge(
        status: _granted,
        callsError: Exception('native read failed'),
      ),
    );

    await _scrollTo(tester, find.text('Could not load calls'));
    expect(find.text('Could not load calls'), findsOneWidget);
    expect(find.text('Retry'), findsWidgets);
    expect(find.text('Could not check call-log access'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('populated local calls render stats, search, and type dropdown', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
    );

    expect(find.byKey(const ValueKey('call-logs-sync-button')), findsOneWidget);

    await _scrollTo(tester, find.text('Total calls'));
    expect(find.text('Total calls'), findsOneWidget);
    expect(find.text('3'), findsWidgets);
    expect(find.text('Recordings'), findsOneWidget);
    expect(find.text('1'), findsWidgets);
    expect(find.text('Search calls or recordings'), findsOneWidget);
    // On this compact width the Call-type filter collapses into the FilterToolbar's inline
    // "Filters" button (no floating FAB) — mirrors the Users list page.
    expect(find.byType(FilterFab), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, 'Rina');
    await tester.pump();
    expect(find.text('Visible calls'), findsOneWidget);
    expect(
      find.text('Stats reflect the active search and filters.'),
      findsOneWidget,
    );
    await _scrollTo(tester, find.text('Rina Buyer'));
    expect(find.text('Rina Buyer'), findsOneWidget);
    expect(find.text('Recording 2m 22s'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('regulated tenants see disclosure setup state and sync flag', (
    tester,
  ) async {
    final sync = _FakeCallSyncApi();
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
      sync: sync,
      settings: _FakeSettingsApi(tenant: _regulatedTenantMissingPreamble),
    );

    expect(find.text('Recording disclosure needs a preamble'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(sync.lastRecordingDisclosureRequired, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'regulated configured tenant surfaces attest affordances and opens the sheet',
    (tester) async {
      final sync = _FakeCallSyncApi();
      await _pumpPage(
        tester,
        _FakeCallLogBridge(status: _granted, calls: _calls()),
        sync: sync,
        settings: _FakeSettingsApi(tenant: _regulatedTenantConfigured),
      );

      // The E1 paused banner now invites attestation (with a bulk shortcut), not "coming soon".
      // Only Rina's call has a long-enough recording, so the visible count is exactly 1.
      expect(find.text('Recording disclosure required'), findsOneWidget);
      expect(find.text('Attest all visible (1)'), findsOneWidget);

      // Rina's recording row flags "Attestation needed" with an inline action.
      await _scrollTo(tester, find.text('Attest & enable upload'));
      expect(find.text('Attestation needed'), findsWidgets);

      // Tapping it opens the sheet showing the exact preamble + a gated confirm.
      await tester.tap(find.text('Attest & enable upload').first);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.textContaining('By continuing you consent'), findsOneWidget);
      expect(find.text('Confirm & attest'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recording disclosure reminder stays slim — preamble is collapsed until expanded',
    (tester) async {
      await _pumpPage(
        tester,
        _FakeCallLogBridge(status: _granted, calls: _calls()),
        settings: _FakeSettingsApi(tenant: _regulatedTenantConfigured),
      );

      // The reminder is a slim strip: title + a "Read the disclosure preamble" toggle, with the
      // full preamble wording NOT rendered inline (it used to eat a third of a phone screen).
      expect(find.text('Recording disclosure required'), findsOneWidget);
      expect(find.text('Read the disclosure preamble'), findsOneWidget);
      expect(find.textContaining('By continuing you consent'), findsNothing);

      // Expanding reveals the exact wording (still one tap away for the agent to read on a call).
      await tester.tap(find.text('Read the disclosure preamble'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 240));
      expect(find.textContaining('By continuing you consent'), findsOneWidget);
      expect(find.text('Hide preamble'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'recording disclosure reminder is a slim, overflow-free strip on a phone',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 1600);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await _pumpPage(
        tester,
        _FakeCallLogBridge(status: _granted, calls: _calls()),
        settings: _FakeSettingsApi(tenant: _regulatedTenantConfigured),
      );

      // The mobile strip: title + the actionable Attest CTA + a collapsed preamble toggle, with
      // NO inline preamble wall eating the screen — and zero RenderFlex overflow at 390px.
      expect(find.text('Recording disclosure required'), findsOneWidget);
      expect(find.text('Attest all visible (1)'), findsOneWidget);
      expect(find.text('Read the disclosure preamble'), findsOneWidget);
      expect(find.textContaining('By continuing you consent'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('auto-attest tenant uploads recordings with no per-call action', (
    tester,
  ) async {
    final sync = _FakeCallSyncApi();
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
      sync: sync,
      settings: _FakeSettingsApi(tenant: _regulatedTenantAutoAttest),
    );

    // Auto-attest is an admin-set workspace policy needing no agent action, so the Call-logs page
    // stays quiet — no "auto-attest ON" reassurance banner (it lived in Settings) and no bulk
    // attest shortcut (nothing to attest by hand).
    expect(find.text('Recording disclosure: auto-attest ON'), findsNothing);
    expect(find.text('Attest all visible (1)'), findsNothing);

    // A sync stamps the standing auto-attest proof automatically (no user action). Tap while the
    // sync button is still on-screen, BEFORE scrolling down to the recording rows.
    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(sync.lastAutoAttestProof, isNotNull);

    // Rina's recording shows the auto state with no inline attest button.
    await _scrollTo(tester, find.text('Disclosure auto'));
    expect(find.text('Disclosure auto'), findsWidgets);
    expect(find.text('Attest & enable upload'), findsNothing);
    expect(find.text('Attestation needed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sync posts local calls and renders backend result', (
    tester,
  ) async {
    final sync = _FakeCallSyncApi();
    // Existing agent (prior sync history) → install cutoff is 0, so all 3 local calls are due
    // (incl. the 1-day-old one). A genuine fresh install's "no pre-install backfill" is covered by
    // call_sync_scheduler_test.dart.
    SharedPreferences.setMockInitialValues({
      'flutter.anvatrix.call_sync.install_cutoff_ms': 0,
    });
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
      sync: sync,
    );

    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(sync.syncs, 1);
    expect(sync.lastCalls, hasLength(3));
    // The persistent result card is gone; the logged/deduped/matched breakdown rides the
    // post-sync snackbar now.
    expect(find.textContaining('2 calls logged'), findsWidgets);
    expect(find.textContaining('1 already synced'), findsWidgets);
    expect(find.textContaining('1 matched'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'manual sync never falls back when the native bridge reports failure',
    (tester) async {
      final bridge = _FakeCallLogBridge(status: _granted, calls: _calls());
      final sync = _FakeCallSyncApi(
        nativeReconcileResult: NativeCallSyncReconcileResult.supportedFailure,
      );
      await _pumpPage(tester, bridge, sync: sync);
      final readsBeforeTap = bridge.recentCallReads;

      await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(sync.syncs, 0);
      expect(bridge.recentCallReads, readsBeforeTap);
      expect(find.text('Phone sync needs attention'), findsOneWidget);
      expect(find.textContaining('tap Sync again'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('resume performs one local call scan', (tester) async {
    final bridge = _FakeCallLogBridge(status: _granted, calls: _calls());
    await _pumpPage(tester, bridge);
    final readsBeforeResume = bridge.permissionStatusReads;

    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(bridge.permissionStatusReads, readsBeforeResume + 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('foreground upload failures and skips stay actionable', (
    tester,
  ) async {
    final calls = _calls();
    final sync = _FakeCallSyncApi(
      result: CallSyncResult(
        received: calls.length,
        inserted: calls.length,
        deduped: 0,
        matchedCustomers: 0,
        createdLeads: 0,
        skippedInvalidNumbers: 0,
        skippedPrivateNumbers: 0,
        skippedLeadLimit: 0,
        skippedDisclosureShort: 0,
        skippedDisclosureMetadata: 0,
        pendingRecordings: [
          PendingRecording(
            callId: 'call-1',
            deviceCallId: calls.first.deviceCallId,
          ),
        ],
      ),
      uploadSummary: const RecordingUploadSummary(
        uploaded: 0,
        skipped: 1,
        failed: 1,
      ),
    );
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: calls),
      sync: sync,
    );

    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));

    expect(sync.recordingUploadCalls, 1);
    expect(find.text('Recording upload needs attention'), findsOneWidget);
    expect(find.textContaining('1 failed / 1 skipped'), findsOneWidget);
    expect(
      find.textContaining('retry pending files automatically'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('delayed sync cannot write after logout and account switch', (
    tester,
  ) async {
    final state = AppState()..updateCurrentUser(_user);
    final completer = Completer<CallSyncResult>();
    final calls = _calls();
    final sync = _FakeCallSyncApi(
      syncCompleter: completer,
      result: CallSyncResult(
        received: calls.length,
        inserted: calls.length,
        deduped: 0,
        matchedCustomers: 0,
        createdLeads: 0,
        skippedInvalidNumbers: 0,
        skippedPrivateNumbers: 0,
        skippedLeadLimit: 0,
        skippedDisclosureShort: 0,
        skippedDisclosureMetadata: 0,
        pendingRecordings: [
          PendingRecording(
            callId: 'old-account-call',
            deviceCallId: calls.first.deviceCallId,
          ),
        ],
      ),
    );
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: calls),
      sync: sync,
      state: state,
    );

    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    expect(sync.syncs, 1);

    state.clear();
    state.updateCurrentUser(_otherUser);
    await tester.pump();
    completer.complete(sync.result);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(sync.recordSuccessCalls, 0);
    expect(sync.recordingUploadCalls, 0);
    expect(find.text('Call sync complete'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sync result shows disclosure skip reasons', (tester) async {
    final sync = _FakeCallSyncApi(
      result: const CallSyncResult(
        received: 3,
        inserted: 1,
        deduped: 0,
        matchedCustomers: 0,
        createdLeads: 1,
        skippedInvalidNumbers: 0,
        skippedPrivateNumbers: 0,
        skippedLeadLimit: 0,
        skippedDisclosureShort: 1,
        skippedDisclosureMetadata: 1,
      ),
    );
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
      sync: sync,
    );

    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // Disclosure skips now surface in the post-sync snackbar (the result card was removed).
    expect(find.textContaining('1 too short for disclosure'), findsWidgets);
    expect(find.textContaining('1 missing disclosure proof'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('future-dated skipped rows do not advance sync high-water', (
    tester,
  ) async {
    final now = DateTime.now();
    final valid = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 30,
      date: now.subtract(const Duration(minutes: 5)),
    );
    final future = DeviceCallLog(
      number: '+919822233344',
      type: DeviceCallType.outgoing,
      durationSeconds: 40,
      date: now.add(const Duration(minutes: 20)),
    );
    final sync = _FakeCallSyncApi(
      result: const CallSyncResult(
        received: 2,
        inserted: 1,
        deduped: 0,
        matchedCustomers: 0,
        createdLeads: 1,
        skippedInvalidNumbers: 1,
        skippedPrivateNumbers: 0,
        skippedLeadLimit: 0,
        skippedDisclosureShort: 0,
        skippedDisclosureMetadata: 0,
      ),
    );
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: [future, valid]),
      sync: sync,
    );

    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    final snapshot = await sync.loadSnapshot();
    expect(sync.syncs, 1);
    expect(snapshot.highWaterDateMs, valid.dateMs);
    expect(snapshot.highWaterDateMs, isNot(future.dateMs));
    expect(snapshot.syncedDeviceCallIds, contains(valid.deviceCallId));
    expect(snapshot.syncedDeviceCallIds, isNot(contains(future.deviceCallId)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('low battery keeps metadata live and defers only recordings', (
    tester,
  ) async {
    final sync = _FakeCallSyncApi();
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _lowBattery, calls: _calls()),
      sync: sync,
    );

    await tester.tap(find.byKey(const ValueKey('call-logs-sync-button')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(sync.syncs, 1);
    expect(sync.recordingUploadCalls, 0);
    await _scrollTo(tester, find.text('Recording uploads may wait'));

    expect(find.text('Recording uploads may wait'), findsOneWidget);
    expect(find.textContaining('Battery is 9%'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('unknown battery alone keeps the page quiet (no false warning)', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _unknownBattery, calls: _calls()),
    );

    // Unknown battery is non-blocking, so with nothing else actionable the page stays quiet —
    // no amber "needs attention" card and no readiness chips. The battery diagnostic itself now
    // lives in Settings → Device sync (see device_sync_setup_render_test.dart).
    expect(find.text('Device sync needs attention'), findsNothing);
    expect(find.text('Device sync ready'), findsNothing);
    await _scrollTo(tester, find.text('Rina Buyer'));
    expect(find.text('Rina Buyer'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search filters by caller name without leaving stale rows', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
    );

    await _scrollTo(tester, find.text('Search calls or recordings'));
    await tester.enterText(find.byType(TextField).first, 'Rina');
    await tester.pump();
    await _scrollTo(tester, find.text('Rina Buyer'));

    expect(find.text('Rina Buyer'), findsOneWidget);
    expect(find.text('Karan Lead'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile filter FAB opens the call-type filter sheet', (
    tester,
  ) async {
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
    );

    // Compact → the FilterToolbar collapses the Call-type dropdown into an inline "Filters"
    // button; tapping it opens the shared filter sheet.
    await tester.tap(find.byType(FilterFab));
    await tester.pumpAndSettle();
    for (final label in const ['Call type', 'Duration', 'Recording', 'Lead']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('All call types'), findsOneWidget);
    await tester.tap(find.text('All call types'));
    await tester.pumpAndSettle();
    for (final label in const [
      'Incoming',
      'Outgoing',
      'Missed',
      'Rejected',
      'Blocked',
    ]) {
      expect(find.text(label), findsWidgets);
    }
    await tester.drag(find.byType(Scrollable).last, const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(find.text('Voicemail'), findsOneWidget);
    expect(find.text('Unknown'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'compact FAB exposes all local filters and filters the complete call set before paging',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 1200);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final recording = _calls().first.recording;
      final calls = [
        DeviceCallLog(
          number: '+919811122233',
          cachedName: 'Rina Buyer',
          type: DeviceCallType.incoming,
          durationSeconds: 142,
          date: today.add(const Duration(hours: 12)),
          recording: recording,
        ),
        DeviceCallLog(
          number: '+919822233344',
          cachedName: 'Karan Lead',
          type: DeviceCallType.outgoing,
          durationSeconds: 65,
          date: today.add(const Duration(hours: 10)),
        ),
        DeviceCallLog(
          number: '',
          type: DeviceCallType.missed,
          durationSeconds: 0,
          date: today.add(const Duration(hours: 8)),
        ),
        // Yesterday-dated: the page's day scope (default today) must hide it everywhere.
        DeviceCallLog(
          number: '+919833344455',
          type: DeviceCallType.outgoing,
          durationSeconds: 30,
          date: today.subtract(const Duration(hours: 12)),
        ),
      ];
      final customerApi = _FakeCustomerApi({
        '+919811122233': const LeadPhoneMatch(
          id: 'lead-1',
          name: 'Rina Buyer',
          lifecycleStage: 'lead',
        ),
      });
      await _pumpPage(
        tester,
        _FakeCallLogBridge(status: _granted, calls: calls),
        customerApi: customerApi,
      );
      await tester.pump();

      FilterSpec filter(String label) => tester
          .widget<FilterFab>(find.byType(FilterFab))
          .filters
          .singleWhere((filter) => filter.label == label);
      void expectVisible(String count) => expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is StatTile &&
              widget.label == 'Visible calls' &&
              widget.value == count,
        ),
        findsOneWidget,
      );

      // The day scope owns dates via the header pill (23-Jul-2026) — no Date spec in the FAB.
      expect(
        tester
            .widget<FilterFab>(find.byType(FilterFab))
            .filters
            .map((filter) => filter.label),
        ['Call type', 'Duration', 'Recording', 'Lead'],
      );
      // Day scope (default today) already hides the yesterday-dated call: 3 of 4 count.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is StatTile &&
              widget.label == 'Total calls' &&
              widget.value == '3',
        ),
        findsOneWidget,
      );
      expect(find.byKey(const ValueKey('call-logs-day-pill')), findsOneWidget);

      filter('Duration').onChanged('twoMinutesPlus');
      await tester.pump();
      expectVisible('1');
      filter('Duration').onChanged(null);
      await tester.pump();

      filter('Recording').onChanged('none');
      await tester.pump();
      expectVisible('2');
      filter('Recording').onChanged(null);
      await tester.pump();

      filter('Lead').onChanged('unavailable');
      await tester.pump();
      expectVisible('1');
      filter('Lead').onChanged('linked');
      await tester.pump();
      expectVisible('1');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('call type column-header filter updates visible stats', (
    tester,
  ) async {
    // The inline Call-type dropdown + Reset are the DESKTOP treatment (>900); on a phone the
    // dropdown lives behind the Filters FAB. Drive the inline path here at a desktop width.
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1280, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
    );

    // Desktop owns the Call-type filter in the matching TYPE column header.
    await tester.tap(find.byTooltip('Call type filter'));
    await tester.pumpAndSettle();
    expect(find.text('All call types'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('call-filter-missed')));
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is StatTile &&
            widget.label == 'Visible calls' &&
            widget.value == '1',
      ),
      findsOneWidget,
    );
    expect(find.text('Rina Buyer'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty granted state is explicit', (tester) async {
    await _pumpPage(tester, _FakeCallLogBridge(status: _granted));

    // Header first — scrolling to the empty state culls the header sliver out of the tree.
    expect(find.text('Refresh'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('call-logs-settings-button')),
      findsOneWidget,
    );
    // Day-scoped empty copy (23-Jul-2026): an empty day offers the date picker.
    await _scrollTo(tester, find.text('No calls on this day'));
    expect(find.text('No calls on this day'), findsOneWidget);
    expect(find.text('Choose date'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'server history merges read-only rows: Synced chip, play, KPI, exact dedupe',
    (tester) async {
      final localCalls = _calls();
      final serverOnly = CoachingQueueEntry(
        id: 'srv-1',
        callType: CallType.incoming,
        occurredAt: DateTime.now().subtract(const Duration(minutes: 20)),
        durationSeconds: 60,
        agentName: 'Shivam',
        noteCount: 0,
        feedbackCount: 0,
        phone: '+919111222333',
        recordingStatus: 'active',
        deviceCallId: 'dc_server_only_row',
      );
      // Same device_call_id as a device row → the merge must SKIP it (never a duplicate).
      final serverDuplicate = CoachingQueueEntry(
        id: 'srv-2',
        callType: CallType.incoming,
        occurredAt: localCalls.first.date,
        durationSeconds: localCalls.first.durationSeconds,
        agentName: 'Shivam',
        noteCount: 0,
        feedbackCount: 0,
        phone: localCalls.first.number,
        recordingStatus: 'active',
        deviceCallId: localCalls.first.deviceCallId,
      );
      final reportApi = _FakeReportApi([serverOnly, serverDuplicate]);
      await _pumpPage(
        tester,
        _FakeCallLogBridge(status: _granted, calls: localCalls),
        reportApi: reportApi,
        audioFactory: _FakeAudioHandle.new,
      );
      await tester.pump(const Duration(milliseconds: 200));

      // 3 device rows + 1 server-only row; the duplicate is deduped by device_call_id.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is StatTile &&
              widget.label == 'Total calls' &&
              widget.value == '4',
        ),
        findsOneWidget,
      );
      // Recordings KPI = local match (Rina) + the server-history active recording.
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is StatTile &&
              widget.label == 'Recordings' &&
              widget.value == '2',
        ),
        findsOneWidget,
      );
      await _scrollTo(tester, find.text('Synced'));
      expect(find.text('Synced'), findsOneWidget);
      expect(find.text('+919111222333'), findsWidgets);
      // The server row streams its uploaded recording through the shared player.
      await _scrollTo(
        tester,
        find.byKey(const ValueKey('call-rec-play-dc_server_only_row')),
      );
      await tester.tap(
        find.byKey(const ValueKey('call-rec-play-dc_server_only_row')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(reportApi.recordingUrlCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('DATE cell uses hangup-clock start/end, not Android DATE alone', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 2000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final now = DateTime.now();
    final hangup = DateTime(now.year, now.month, now.day, 16, 5);
    final start = DateTime(now.year, now.month, now.day, 15, 53);
    await _pumpPage(
      tester,
      _FakeCallLogBridge(
        status: _granted,
        calls: [
          DeviceCallLog(
            number: '+919811122233',
            cachedName: 'Timed Lead',
            type: DeviceCallType.outgoing,
            durationSeconds: 720,
            date: hangup,
            startedAt: start,
            endedAt: hangup,
            timingSource: 'phone_state',
          ),
        ],
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('Timed Lead'), findsWidgets);
    expect(find.textContaining(formatTime(start)), findsOneWidget);
    expect(find.textContaining(formatTime(hangup)), findsOneWidget);
    expect(find.textContaining('12m 0s'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('server history DATE keeps /report started_at and ended_at', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1280, 2000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final now = DateTime.now();
    final hangup = DateTime(now.year, now.month, now.day, 11, 20);
    final start = DateTime(now.year, now.month, now.day, 11, 5);
    final reportApi = _FakeReportApi([
      CoachingQueueEntry(
        id: 'srv-timed',
        callType: CallType.incoming,
        occurredAt: hangup,
        durationSeconds: 900,
        agentName: 'Shivam',
        noteCount: 0,
        feedbackCount: 0,
        phone: '+919111222333',
        recordingStatus: 'none',
        deviceCallId: 'dc_server_timed_row',
        startedAt: start,
        endedAt: hangup,
      ),
    ]);
    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: const []),
      reportApi: reportApi,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('+919111222333'), findsWidgets);
    expect(find.textContaining(formatTime(start)), findsOneWidget);
    expect(find.textContaining(formatTime(hangup)), findsOneWidget);
    expect(find.textContaining('15m 0s'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'CONTACT uses the CRM lead name when Android cached name is empty',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 2000);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await _pumpPage(
        tester,
        _FakeCallLogBridge(
          status: _granted,
          calls: [
            DeviceCallLog(
              number: '+919811122233',
              type: DeviceCallType.outgoing,
              durationSeconds: 40,
              date: DateTime.now().subtract(const Duration(minutes: 5)),
            ),
          ],
        ),
        customerApi: _FakeCustomerApi({
          '+919811122233': const LeadPhoneMatch(
            id: 'lead-priya',
            name: 'Priya Sharma',
            lifecycleStage: 'lead',
          ),
        }),
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Priya Sharma'), findsWidgets);
      expect(find.text('Unknown number'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'server history CONTACT prefers the CRM name over a device cached name',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1280, 2000);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final now = DateTime.now();
      final reportApi = _FakeReportApi([
        CoachingQueueEntry(
          id: 'srv-named',
          callType: CallType.incoming,
          occurredAt: DateTime(now.year, now.month, now.day, 10, 15),
          durationSeconds: 30,
          agentName: 'Shivam',
          noteCount: 0,
          feedbackCount: 0,
          phone: '+919111222333',
          recordingStatus: 'none',
          deviceCallId: 'dc_server_named_row',
          cachedName: 'CNAP Junk',
          customerName: 'Priya CRM',
        ),
      ]);
      await _pumpPage(
        tester,
        _FakeCallLogBridge(status: _granted, calls: const []),
        reportApi: reportApi,
      );
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Priya CRM'), findsWidgets);
      expect(find.text('CNAP Junk'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('mobile width renders without overflow', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1200);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await _pumpPage(
      tester,
      _FakeCallLogBridge(status: _granted, calls: _calls()),
    );

    expect(find.text('Call logs'), findsOneWidget);
    await _scrollTo(tester, find.text('Rina Buyer'));
    expect(find.text('Rina Buyer'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'dual-SIM agent (filtering on, never picked) is prompted to pick an office SIM',
    (tester) async {
      final pref = OfficeSimPref();
      final settings = _FakeSettingsApi(tenant: _officeFilterTenant);
      final bridge = _FakeCallLogBridge(
        status: _granted,
        calls: _calls(),
        sims: const [_airtelSim, _jioSim],
      );
      await _pumpPage(tester, bridge, settings: settings, officeSimPref: pref);
      // The picker auto-opens (post-frame) so the agent is actually asked which SIM to track —
      // the missing "which SIM?" popup was the original bug. The sheet's subtitle is unique to
      // the picker (the banner behind it shares the title), so assert on that + the SIM labels.
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.textContaining('Only this SIM’s calls and recordings are tracked'),
        findsOneWidget,
      );
      expect(find.text('Airtel · SIM 1 · ••3344'), findsOneWidget);
      expect(find.text('Jio · SIM 2'), findsOneWidget);

      // Picking a SIM persists the choice and mirrors it to the backend (un-pausing sync).
      await tester.tap(find.text('Airtel · SIM 1 · ••3344'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      final saved = await pref.load();
      expect(saved?.label, 'Airtel · SIM 1 · ••3344');
      expect(settings.lastOfficeSimStatus, 'selected_present');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dismissing the office-SIM picker reopens once after one resume scan',
    (tester) async {
      final pref = OfficeSimPref();
      final bridge = _FakeCallLogBridge(
        status: _granted,
        calls: _calls(),
        sims: const [_airtelSim, _jioSim],
      );
      await _pumpPage(
        tester,
        bridge,
        settings: _FakeSettingsApi(tenant: _officeFilterTenant),
        officeSimPref: pref,
      );
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.textContaining('Only this SIM’s calls and recordings are tracked'),
        findsOneWidget,
      );

      // Dismiss without picking (tap the scrim above the sheet) — nothing is saved.
      await tester.tapAt(const Offset(10, 10));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        find.textContaining('Only this SIM’s calls and recordings are tracked'),
        findsNothing,
      );
      expect(await pref.load(), isNull);

      // Resume performs one scan, then re-opens one prompt. The page must not launch a duplicate
      // scan or stack duplicate sheets while the user is returning to the app.
      final readsBeforeResume = bridge.permissionStatusReads;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 900));
      await tester.pump();
      expect(
        find.textContaining('Only this SIM’s calls and recordings are tracked'),
        findsOneWidget,
      );
      expect(bridge.permissionStatusReads, readsBeforeResume + 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('single-SIM device auto-selects with no picker prompt', (
    tester,
  ) async {
    final pref = OfficeSimPref();
    final bridge = _FakeCallLogBridge(
      status: _granted,
      calls: _calls(),
      sims: const [_airtelSim],
    );
    await _pumpPage(
      tester,
      bridge,
      settings: _FakeSettingsApi(tenant: _officeFilterTenant),
      officeSimPref: pref,
    );
    await tester.pump(const Duration(milliseconds: 400));

    // The lone SIM is auto-selected — no popup, no banner.
    expect(
      find.textContaining('Only this SIM’s calls and recordings are tracked'),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('office-sim-banner')), findsNothing);
    final saved = await pref.load();
    expect(saved?.label, 'Airtel · SIM 1 · ••3344');
    expect(tester.takeException(), isNull);
  });

  // ---------------------------------------------------------------------------
  // D-400 banded gutter regression - CallLogsPage Top bar (`context.callHeaderPadding`).
  //
  // `76:237` is the ONLY Figma frame for this screen and it is ANDROID-ONLY at
  // 390 wide, so the MOBILE row below is the one the frame backs directly.
  //
  // The wide rows are still asserted, and that is deliberate. This page is not
  // mobile-only in code: `_body()` branches on `context.useDataTable`
  // (`Responsive.dataTable` = 1024) and renders a desktop call TABLE, so 700px
  // and 1024px are reachable, rendered states. Leaving them unasserted would
  // mean the page has wide-band behaviour that is both undesigned and unguarded
  // — and 600, the band edge one pixel above the asserted 599, would be tested
  // on one side only. The wide numbers come from the house gutter every adopted
  // body uses (`D-389`…`D-395`, `D-399`), named in `callBody` rather than
  // invented here; they are convention-backed, not frame-backed, and `D-400`
  // says so in as many words.
  group('D-400 header gutter follows the call band, not the nav switch', () {
    for (final band in const <({double width, EdgeInsets expected})>[
      (width: 320, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 360, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 390, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 599, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 600, expected: EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (width: 700, expected: EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (width: 834, expected: EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (width: 1000, expected: EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (width: 1023, expected: EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (width: 1024, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1280, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    ]) {
      final double width = band.width;
      final EdgeInsets expectedMobile = band.expected;
      testWidgets('header pads ${band.expected} at ${width.toInt()}w', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(width, 2400);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          _host(_FakeCallLogBridge(status: _granted, calls: _calls())),
        );
        // The page runs an entrance animation; one short pump leaves a pending
        // timer that the binding reports as a teardown failure.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner throws nothing, so assert the
        // LOADED screen is on stage at THIS width before measuring anything.
        expect(
          find.text('Call logs'),
          findsOneWidget,
          reason: 'page did not finish loading at ${width.toInt()}w',
        );
        expect(find.byKey(callLogsHeaderKey), findsOneWidget);
        // Above 1024 the page swaps its tiles for a data table, so look for the
        // caller's name rather than a tile — it is present in both renderings,
        // and its absence means the screen never finished loading.
        expect(
          find.textContaining('Rina'),
          findsWidgets,
          reason: 'no call row rendered at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(callLogsHeaderKey)).padding,
          expectedMobile,
          reason:
              'callHeaderPadding must stay banded at ${width.toInt()}w; the old '
              'pageHeaderPadding / useMobileNav switch turns over at 900, not '
              '600/1024, so a revert shows up here first.',
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a block that passes no padding inherits the 16 gutter at 390w', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 2400);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _host(_FakeCallLogBridge(status: _granted, calls: _calls())),
      );
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      expect(find.text('Call logs'), findsOneWidget);
      expect(find.text('Rina Buyer'), findsWidgets);

      // Call tiles are built as `_pageBlock(_callTile(call))` with NO padding
      // argument, so what they inset by IS the helper's default,
      // `EdgeInsets.symmetric(horizontal: context.callGutterX)`. Measuring one
      // proves the default actually bands - the header key above only proves the
      // blocks that name their padding explicitly do.
      final tile = find
          .descendant(
            of: find.byKey(const ValueKey('in-memory-window-sliver-list')),
            matching: find.byType(Container),
          )
          .first;
      final rect = tester.getRect(tile);
      expect(rect.left, 16, reason: 'default _pageBlock left gutter at 390w');
      expect(
        390 - rect.right,
        16,
        reason: 'default _pageBlock right gutter at 390w',
      );
      expect(tester.takeException(), isNull);
    });
  });
}
