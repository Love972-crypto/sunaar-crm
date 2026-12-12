import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/sync_health_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/sync_health_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';

class _FakeSyncHealthApi extends SyncHealthApi {
  _FakeSyncHealthApi(
    this._result, {
    this.error,
    this.pipelineResult = const MobilePipelineHealthResult([]),
  }) : super(ApiClient(AppState()));

  final SyncHealthResult? _result;
  final Object? error;
  final MobilePipelineHealthResult pipelineResult;

  @override
  Future<SyncHealthResult> fetch({String? branchId}) async {
    final e = error;
    if (e != null) throw e;
    return _result!;
  }

  @override
  Future<MobilePipelineHealthResult> fetchMobilePipelineHealth({
    String? userId,
  }) async => pipelineResult;
}

const _admin = AppUser(
  id: 'u1',
  tenantId: 't1',
  role: 'admin',
  name: 'Ada Admin',
  isCrmUser: true,
);

SyncHealthResult _result() => SyncHealthResult(
  staleHours: 24,
  summary: const SyncHealthSummary(total: 3, ok: 1, stale: 1, never: 1),
  agents: [
    SyncHealthAgent(
      userId: 'u-ok',
      name: 'Asha Active',
      empCode: 'EMP-001',
      syncState: 'ok',
      mobile: '900000001',
      branchId: 'b1',
      branchName: 'Head Office',
      lastSeenAt: DateTime.now().subtract(const Duration(hours: 1)),
      appVersion: '1.2.0',
      platform: 'android',
    ),
    SyncHealthAgent(
      userId: 'u-stale',
      name: 'Bina Quiet',
      empCode: 'EMP-002',
      syncState: 'stale',
      mobile: '900000002',
      branchId: 'b1',
      branchName: 'Head Office',
      lastSeenAt: DateTime.now().subtract(const Duration(hours: 30)),
      appVersion: '1.1.0',
      platform: 'android',
    ),
    const SyncHealthAgent(
      userId: 'u-never',
      name: 'Chetan New',
      empCode: 'EMP-003',
      syncState: 'never',
      mobile: '900000003',
      branchId: 'b2',
      branchName: 'Andheri',
      appVersion: '1.0.0',
      platform: 'android',
    ),
  ],
);

SyncHealthResult _windowResult() => SyncHealthResult(
  staleHours: 24,
  summary: const SyncHealthSummary(total: 51, ok: 51, stale: 0, never: 0),
  agents: List.generate(
    51,
    (index) => SyncHealthAgent(
      userId: 'window-${index + 1}',
      name: 'Sync agent ${index + 1}',
      syncState: 'ok',
      mobile: '90000${(index + 1).toString().padLeft(5, '0')}',
      branchName: 'Head Office',
      lastSeenAt: DateTime.now().subtract(const Duration(minutes: 5)),
    ),
  ),
);

MobilePipelineHealthResult _pipelineResult() {
  final now = DateTime.now();
  return MobilePipelineHealthResult([
    MobilePipelineHealth(
      deviceInstallId: 'install-1',
      userId: 'u-ok',
      userName: 'Asha Active',
      empCode: 'EMP-001',
      pipeline: 'call_metadata',
      heartbeatAt: now,
      lastSuccessAt: now,
      statusCode: 'healthy',
      backlogCount: 0,
      batteryRestricted: false,
      appVersion: '2.0.0',
      apiVersion: 'mobile-health-v1',
      bootGeneration: 42,
      platform: 'android',
    ),
    MobilePipelineHealth(
      deviceInstallId: 'install-1',
      userId: 'u-ok',
      userName: 'Asha Active',
      empCode: 'EMP-001',
      pipeline: 'recording_upload',
      heartbeatAt: now,
      statusCode: 'permission_denied',
      backlogCount: 2,
      backlogAgeSeconds: 3600,
      reasonCode: 'recording_folder_permission_lost',
      permissionState: 'denied',
      // Audit 26-Aug-2026 (P1-9/P1-22): the backend sends all three flags. batteryRestricted is
      // the NORMAL optimised state, the other two are the real blockers that used to be dropped.
      batteryRestricted: true,
      dataSaverBlocked: true,
      backgroundRestricted: true,
      appVersion: '2.0.0-with-a-deliberately-long-version-label',
      apiVersion: 'mobile-health-v1',
      bootGeneration: 42,
      platform: 'android',
    ),
    // Audit 26-Aug-2026 (P1-8): a status that used to fall through to the neutral "?" chip with
    // raw machine copy. It must now read as an outage in plain English.
    MobilePipelineHealth(
      deviceInstallId: 'install-1',
      userId: 'u-ok',
      userName: 'Asha Active',
      empCode: 'EMP-001',
      pipeline: 'movement_upload',
      heartbeatAt: now,
      statusCode: 'token_expired',
      backlogCount: 0,
      batteryRestricted: false,
      appVersion: '2.0.0',
      apiVersion: 'mobile-health-v1',
      bootGeneration: 42,
      platform: 'android',
    ),
  ]);
}

Widget _host(_FakeSyncHealthApi api, {ThemeMode themeMode = ThemeMode.light}) {
  final appState = AppState()..updateCurrentUser(_admin);
  final apiClient = ApiClient(appState);
  final notificationApi = NotificationApi(apiClient);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ApiClient>.value(value: apiClient),
      Provider<AuthApi>.value(value: AuthApi(apiClient)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      Provider<SyncHealthApi>.value(value: api),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: SyncHealthPage(api: api),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester,
  _FakeSyncHealthApi api, {
  Size size = const Size(1000, 1600),
  ThemeMode themeMode = ThemeMode.light,
}) async {
  // A realistically tall surface so the non-scrolling empty/not-migrated states (Center +
  // EmptyState, the app-wide pattern) have room — the default 800x600 test surface is shorter
  // than any real device/desktop window.
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(_host(api, themeMode: themeMode));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  testWidgets('renders agents with neutral, timestamp-first sync states', (
    tester,
  ) async {
    await _pump(tester, _FakeSyncHealthApi(_result()));

    // Existing route, now covering independent call and movement pipelines.
    // The heading is "Call sync health" since sync_health_page.dart:548 was
    // corrected: the nav said "Sync health", the page said "Mobile reliability"
    // and the approved frame said "Call sync health" — three names for one
    // route. This assertion still pinned the middle one, so it has been red
    // since that fix landed.
    expect(find.text('Call sync health'), findsOneWidget);
    expect(find.text('Sync'), findsOneWidget);
    expect(find.text('Recordings'), findsOneWidget);
    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('Device pipelines'), findsOneWidget);
    // T1 — a snapshot success rate (ok 1 / (ok 1 + stale 1) = 50%), excluding never-synced agents.
    expect(find.textContaining('Sync success rate: 50%'), findsOneWidget);
    expect(find.text('Asha Active'), findsOneWidget);
    expect(find.text('Bina Quiet'), findsOneWidget);
    expect(find.text('Chetan New'), findsOneWidget);
    // Neutral state chips — never a red "NOT SYNCING".
    expect(find.text('Active'), findsOneWidget);
    expect(find.text('Quiet'), findsOneWidget);
    expect(find.text('Never synced'), findsWidgets);
    // Summary counts the agents that need attention without alarmist wording.
    expect(find.textContaining('synced in the last 24h'), findsWidgets);
    // A copyable nudge appears only for the agents that need attention (stale + never = 2).
    expect(find.text('Copy reminder'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows independent native pipeline health without conflation', (
    tester,
  ) async {
    await _pump(
      tester,
      _FakeSyncHealthApi(_result(), pipelineResult: _pipelineResult()),
    );

    final pipelinesTab = find.text('Device pipelines');
    await tester.ensureVisible(pipelinesTab);
    await tester.tap(pipelinesTab);
    await tester.pumpAndSettle();

    expect(find.text('1 of 3 pipelines healthy'), findsOneWidget);
    expect(find.text('Call metadata'), findsOneWidget);
    expect(find.text('Recording upload'), findsOneWidget);
    expect(find.text('Healthy · no backlog'), findsOneWidget);
    expect(find.text('Permission denied'), findsOneWidget);
    expect(
      find.textContaining('Recording folder permission lost'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  for (final themeMode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
      testWidgets(
        'device pipelines remain overflow-safe at ${width.toInt()} in ${themeMode.name}',
        (tester) async {
          await _pump(
            tester,
            _FakeSyncHealthApi(_result(), pipelineResult: _pipelineResult()),
            size: Size(width, 1800),
            themeMode: themeMode,
          );

          final pipelinesTab = find.text('Device pipelines');
          await tester.ensureVisible(pipelinesTab);
          await tester.tap(pipelinesTab);
          await tester.pumpAndSettle();

          expect(find.text('Call metadata'), findsOneWidget);
          expect(find.text('Recording upload'), findsOneWidget);
          expect(find.text('API'), findsWidgets);
          expect(find.text('mobile-health-v1'), findsWidgets);
          expect(find.text('Phone boot'), findsWidgets);
          expect(find.text('42'), findsWidgets);
          // P1-8: a real outage must read as an outage, not as a neutral "?" chip, and the copy
          // must be plain English rather than the raw status code.
          expect(find.text('Sign-in expired'), findsOneWidget);
          expect(find.text('Token expired'), findsNothing);
          // P1-22: both blocker flags reach the card instead of being discarded by the model.
          expect(
            find.text('Background use restricted · Data Saver blocking sync'),
            findsOneWidget,
          );
          // P1-9: the optimisation flag is no longer worded as Android's "Restricted" mode.
          expect(find.textContaining('Battery optimised'), findsOneWidget);
          expect(find.textContaining('Battery restricted'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('desktop maps meaningful sync filters to atomic headers', (
    tester,
  ) async {
    await _pump(
      tester,
      _FakeSyncHealthApi(_result()),
      size: const Size(1440, 1600),
    );

    final registry = tester.widget<AppPagedDataTable<SyncHealthAgent>>(
      find.byType(AppPagedDataTable<SyncHealthAgent>),
    );
    expect(registry.columnFilters.keys, [0, 1, 2, 4, 5, 6, 7]);
    expect(registry.columnFilters[0]!.label, 'Emp code');
    expect(registry.columnFilters[1]!.label, 'Agent');
    expect(registry.columnFilters[2]!.label, 'Branch');
    expect(registry.columnFilters[4]!.label, 'Last synced');
    expect(registry.columnFilters[5]!.label, 'App version');
    expect(registry.columnFilters[6]!.label, 'Platform');
    expect(registry.columnFilters[7]!.label, 'Status');
    expect(registry.columnFilters.containsKey(3), isFalse);
    expect(registry.columnFilters.containsKey(8), isFalse);

    final headerLabels = tester
        .widgetList<AppSearchableSelect<String?>>(
          find.byType(AppSearchableSelect<String?>),
        )
        .where((select) => select.tableHeaderTrigger)
        .map((select) => select.tableHeaderLabel)
        .toList();
    expect(
      headerLabels,
      containsAll([
        'EMP CODE',
        'AGENT',
        'BRANCH',
        'LAST SYNCED',
        'APP VERSION',
        'PLATFORM',
        'STATUS',
      ]),
    );

    registry.columnFilters[7]!.onChanged('stale');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.text('Bina Quiet'), findsOneWidget);
    expect(find.text('Asha Active'), findsNothing);
    expect(find.text('Chetan New'), findsNothing);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact FilterFab owns the same sync filter set', (
    tester,
  ) async {
    await _pump(
      tester,
      _FakeSyncHealthApi(_result()),
      size: const Size(390, 1200),
    );

    final fab = tester.widget<FilterFab>(find.byType(FilterFab));
    expect(fab.filters.map((filter) => filter.label), [
      'Emp code',
      'Agent',
      'Branch',
      'Last synced',
      'App version',
      'Platform',
      'Status',
    ]);
    expect(find.byType(DataTable), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shows a clear "not set up" state when the heartbeat table is unmigrated',
    (tester) async {
      final notMigrated = DioException(
        requestOptions: RequestOptions(path: '/v1/calls/sync-health'),
        response: Response(
          requestOptions: RequestOptions(path: '/v1/calls/sync-health'),
          statusCode: 503,
          data: {'error': 'not_migrated'},
        ),
      );
      await _pump(tester, _FakeSyncHealthApi(null, error: notMigrated));

      expect(find.text('Sync monitoring not set up yet'), findsOneWidget);
      expect(find.text('Retry'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows an empty state when no CRM agents exist', (tester) async {
    final empty = SyncHealthResult(
      staleHours: 24,
      summary: SyncHealthSummary.empty,
      agents: const [],
    );
    await _pump(tester, _FakeSyncHealthApi(empty));

    expect(find.text('No call-sync agents yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('compact Sync Health reveals filtered agents 50 at a time', (
    tester,
  ) async {
    await _pump(tester, _FakeSyncHealthApi(_windowResult()));

    expect(find.text('Sync agent 51'), findsNothing);
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('in-memory-window-list-view')),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable &&
            widget.physics is AlwaysScrollableScrollPhysics,
      ),
    );
    expect(scrollable, findsOneWidget);
    await tester.scrollUntilVisible(
      find.byKey(const ValueKey('in-memory-window-load-more')),
      1600,
      scrollable: scrollable,
    );
    await tester.tap(find.byKey(const ValueKey('in-memory-window-load-more')));
    await tester.pump();
    await tester.scrollUntilVisible(
      find.text('Sync agent 51'),
      800,
      scrollable: scrollable,
    );

    expect(find.text('Sync agent 51'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // ── D-400: banded call-screen gutters on the PAGE header (not a tab body) ──
  // `context.callHeaderPadding` is banded by `anvBandFor` (320–599 / 600–1023 /
  // 1024+), not by `Responsive` (whose mobile-nav switch is 900). The values
  // this header replaced — `pageHeaderPadding` / `useMobileNav ? 16 : 24` —
  // agree with the contract on most widths and disagree on exactly two: 700
  // (old 16, contract 20) and 1000 (old 24, contract 20). Both are pinned here,
  // so a revert to the 900-boundary code cannot pass this group.
  group('D-400 header gutters follow the call band, not the nav switch', () {
    const expected = <(double, EdgeInsets)>[
      (320, EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (390, EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (599, EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (600, EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (700, EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (834, EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (1000, EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (1023, EdgeInsets.fromLTRB(20, 24, 20, 16)),
      (1024, EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (1280, EdgeInsets.fromLTRB(28, 24, 28, 16)),
    ];

    for (final (width, want) in expected) {
      testWidgets('page header pads $want at ${width.toInt()}', (tester) async {
        tester.view.physicalSize = Size(width, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host(_FakeSyncHealthApi(_result())));
        // Entrance animations + the table's async first page. A single short
        // pump would leave a pending timer for the binding to complain about.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner throws nothing, so the
        // geometry assertion below would otherwise be a pass about an empty
        // frame. Both of these only exist once the fake result has loaded.
        expect(find.textContaining('synced in the last 24h'), findsWidgets);
        expect(find.text('Asha Active'), findsWidgets);

        expect(
          tester.widget<Padding>(find.byKey(syncHealthHeaderKey)).padding,
          want,
          reason: 'call header padding at ${width.toInt()}px',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
