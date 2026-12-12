import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/movement_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/movement_detail_page.dart';
import 'package:anvatrix_crm/pages/app/movement_history_page.dart';
import 'package:anvatrix_crm/pages/app/movement_live_page.dart';
import 'package:anvatrix_crm/pages/app/movement_queue_page.dart';
import 'package:anvatrix_crm/pages/app/movement_settings_page.dart';
import 'package:anvatrix_crm/pages/app/my_movement_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_lifecycle_coordinator.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/app_table_header_filter.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/movement_live_map.dart';
import 'package:anvatrix_crm/widgets/movement_request_dialog.dart';
import 'package:anvatrix_crm/widgets/movement_trail_map.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

import 'support/app_text_field_finders.dart';
import 'support/hrms_visual_golden.dart';

/// GPStacking Phase 1+2 — render guards for the movement pages (My movement · Movement approvals ·
/// the :id detail with the breadcrumb map). A fake [MovementApi] returns canned rows (no network), so
/// lists, status cards, and the detail render DETERMINISTICALLY. The decisive assertion at every
/// The breakpoint check is `tester.takeException() isNull` — nothing overflows while painting.
/// The real GoogleMap needs a platform view flutter test can't provide, so [MovementTrailMap]'s
/// debugDisableMap seam swaps in a placeholder.
class _FakeMovementApi extends MovementApi {
  // ignore: use_super_parameters
  _FakeMovementApi(
    ApiClient client, {
    this.items = const [],
    this.detail,
    this.trailData,
    this.trailError,
    this.liveTrips = const [],
    this.livePointPage,
    this.reportRows = const [],
  }) : super(client);
  final List<MovementRequest> items;
  final MovementRequest? detail;
  final MovementTrail? trailData;
  final Object? trailError;
  final List<MovementLiveTrip> liveTrips;
  final MovementPointPage? livePointPage;
  final List<MovementReportRow> reportRows;
  final List<String?> queueStatuses = <String?>[];
  int startCalls = 0;
  int submitCalls = 0;
  int livePointCalls = 0;
  int requestByIdCalls = 0;
  int trailCalls = 0;
  final reportCalls =
      <
        ({
          int page,
          int limit,
          String? requestStatus,
          String? tripStatus,
          String? branchId,
          String? from,
          String? to,
          String? search,
        })
      >[];

  @override
  Future<MovementLiveBoard> live({String? branchId}) async => MovementLiveBoard(
    active: liveTrips,
    serverTime: DateTime.utc(2026, 7, 10, 10, 1),
  );

  @override
  Future<MovementPointPage> livePoints(
    String requestId, {
    String? afterId,
    int limit = 500,
  }) async {
    livePointCalls++;
    return livePointPage ??
        MovementPointPage(
          requestId: requestId,
          sessionId: 'session-$requestId',
          status: 'active',
          points: const [],
          nextAfterId: '0',
          hasMore: false,
          serverTime: DateTime.utc(2026, 7, 10, 10),
        );
  }

  @override
  Future<({List<MovementReportRow> rows, int total})> reports({
    required int page,
    required int limit,
    String? requestStatus,
    String? tripStatus,
    String? branchId,
    String? from,
    String? to,
    String? search,
  }) async {
    reportCalls.add((
      page: page,
      limit: limit,
      requestStatus: requestStatus,
      tripStatus: tripStatus,
      branchId: branchId,
      from: from,
      to: to,
      search: search,
    ));
    return (rows: reportRows, total: reportRows.length);
  }

  @override
  Future<MovementSettings> getSettings() async => const MovementSettings(
    trackingIntervalS: 30,
    stopThresholdM: 5,
    longHaltMinutes: 15,
    offlineAlertMinutes: 10,
    pointRetentionDays: 180,
    batchMaxPoints: 100,
    requireCompletionApproval: false,
  );

  @override
  Future<({bool consented, bool available})> getConsent() async =>
      (consented: false, available: true);

  @override
  Future<bool> setConsent(bool consent) async => consent;

  @override
  Future<List<MovementRequest>> myRequests({String? status}) async =>
      status == null ? items : items.where((r) => r.status == status).toList();

  @override
  Future<PagedResult<MovementRequest>> myRequestsPage({
    required int page,
    required int limit,
    String? status,
  }) async {
    final rows = status == null
        ? items
        : items.where((request) => request.status == status).toList();
    final start = (page - 1) * limit;
    final end = (start + limit).clamp(0, rows.length);
    return PagedResult<MovementRequest>(
      start >= rows.length
          ? const <MovementRequest>[]
          : rows.sublist(start, end),
      rows.length,
    );
  }

  @override
  Future<PagedResult<MovementRequest>> queue({
    required int page,
    required int limit,
    String? status,
    String? branchId,
    String? search,
  }) async {
    queueStatuses.add(status);
    final rows = switch (status) {
      null => items,
      'terminal' =>
        items.where((request) => request.status != 'pending').toList(),
      _ => items.where((request) => request.status == status).toList(),
    };
    return PagedResult<MovementRequest>(rows, rows.length);
  }

  @override
  Future<MovementRequest> requestById(String id) async {
    requestByIdCalls += 1;
    return detail ?? (items.isNotEmpty ? items.first : _mk('x', 'approved'));
  }

  @override
  Future<MovementTrail> trail(String id) async {
    trailCalls += 1;
    if (trailError case final error?) throw error;
    return trailData ?? const MovementTrail();
  }

  @override
  Future<MovementSubmitResult> submitRequest({
    required String purpose,
    String? plannedDestination,
    String? plannedStartAt,
    String? plannedEndAt,
  }) async {
    submitCalls += 1;
    return const MovementSubmitResult(id: 'x', status: 'pending');
  }

  @override
  Future<
    ({String sessionId, String movementToken, int intervalMs, int batchMax})
  >
  start(String id) async {
    startCalls += 1;
    return (
      sessionId: 'session-$id',
      movementToken: 'movement-token',
      intervalMs: 30000,
      batchMax: 100,
    );
  }

  @override
  Future<String> decide(
    String id, {
    required bool approve,
    String? note,
  }) async => approve ? 'approved' : 'rejected';

  @override
  Future<String> cancel(String id) async => 'cancelled';
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(super.client, this.branches);

  final List<Branch> branches;

  @override
  Future<List<Branch>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async => branches;
}

MovementRequest _mk(String id, String status) => MovementRequest(
  id: id,
  requestedByUserId: 'u9',
  branchId: 'b1',
  status: status,
  purpose:
      'Client site visit to a deliberately long destination to exercise ellipsis at 320px',
  plannedDestination: 'MG Road, Bengaluru',
  decisionNote: status == 'rejected' ? 'Not billable to this client' : null,
  createdAt: DateTime(2026, 7, 1, 9, 30),
  employeeName: 'Ramesh Kumar Verylongsurname',
  employeeCode: 'EMP-0007',
  branchName: 'Bengaluru Head Office',
  departmentName: 'Field Sales',
  designationName: 'Senior Field Executive',
);

MovementTrail _trail(String status, {int n = 4}) => MovementTrail(
  session: MovementSession(
    id: 's1',
    status: status,
    branchLat: 12.97,
    branchLng: 77.59,
    startedAt: DateTime(2026, 7, 1, 9),
    endedAt: status == 'active' ? null : DateTime(2026, 7, 1, 11),
    pointCount: n,
    distanceM: 2400,
    maxDistanceFromBranchM: 1800,
    lastPointAt: DateTime(2026, 7, 1, 10, 45),
  ),
  points: List.generate(
    n,
    (i) => MovementTrailPoint(
      lat: 12.97 + i * 0.001,
      lng: 77.59 + i * 0.001,
      recordedAt: DateTime(2026, 7, 1, 9, i * 10),
    ),
  ),
  activity: [
    MovementActivityEvent(
      type: 'started',
      at: DateTime(2026, 7, 1, 9),
      lat: 12.97,
      lng: 77.59,
      label: 'Tracking started',
      detail: 'Left the branch — live location tracking began.',
    ),
    MovementActivityEvent(
      type: 'move',
      activity: 'walk',
      at: DateTime(2026, 7, 1, 9, 5),
      endAt: DateTime(2026, 7, 1, 9, 20),
      durationS: 900,
      distanceM: 1200,
      avgSpeedKmh: 4.8,
      maxSpeedKmh: 6.1,
      accuracyM: 12,
      label: 'On foot',
    ),
    MovementActivityEvent(
      type: 'stop',
      at: DateTime(2026, 7, 1, 9, 20),
      endAt: DateTime(2026, 7, 1, 9, 40),
      durationS: 1200,
      distanceFromBranchM: 1200,
      accuracyM: 180,
      lowAccuracy: true,
      isLong: true,
      address: 'MG Road, Sector 22, Chandigarh',
      label: 'Long stop',
    ),
    MovementActivityEvent(
      type: 'gps_lost',
      at: DateTime(2026, 7, 1, 9, 45),
      label: 'Signal lost',
      detail: 'Location stopped updating.',
    ),
    MovementActivityEvent(
      type: 'gps_restored',
      at: DateTime(2026, 7, 1, 9, 55),
      label: 'Signal restored',
    ),
    if (status != 'active')
      MovementActivityEvent(
        type: 'ended',
        at: DateTime(2026, 7, 1, 11),
        distanceM: 2400,
        durationS: 7200,
        label: status == 'completed' ? 'Tracking completed' : 'Auto-completed',
      ),
  ],
);

void main() {
  setUpAll(loadHrmsVisualFonts);

  // The trail map needs a platform view flutter test can't provide — use its placeholder seam.
  MovementTrailMap.debugDisableMap = true;
  MovementLiveMap.debugDisableMap = true;

  const employee = AppUser(
    id: 'u0',
    tenantId: 't1',
    role: 'user',
    name: 'Uma User',
    isCrmUser: false,
  );
  const owner = AppUser(
    id: 'u9',
    tenantId: 't1',
    role: 'user',
    name: 'Owner Om',
    isCrmUser: false,
  );
  const admin = AppUser(
    id: 'u1',
    tenantId: 't1',
    role: 'admin',
    name: 'Ada Admin',
    isCrmUser: true,
  );

  final populated = [
    _mk('1', 'pending'),
    _mk('2', 'approved'),
    _mk('3', 'rejected'),
    _mk('4', 'cancelled'),
  ];

  Widget host({
    required Widget child,
    required AppUser user,
    List<MovementRequest> items = const [],
    MovementRequest? detail,
    MovementTrail? trail,
    Object? trailError,
    List<MovementLiveTrip> liveTrips = const [],
    MovementPointPage? livePointPage,
    List<MovementReportRow> reportRows = const [],
    List<Branch> branches = const [],
    ThemeMode themeMode = ThemeMode.light,
    void Function(_FakeMovementApi api)? captureApi,
  }) {
    final appState = AppState();
    appState.updateCurrentUser(
      user,
    ); // no tokens → isAuthenticated false → no poll timer
    final api = ApiClient(appState);
    final router = GoRouter(
      initialLocation: '/host',
      routes: [
        GoRoute(
          path: '/host',
          builder: (_, _) => HrmsClayScope(child: child),
        ),
        GoRoute(path: '/app/org', builder: (_, _) => const SizedBox.shrink()),
        GoRoute(
          path: '/app/movement/my',
          builder: (_, _) => const SizedBox.shrink(),
        ),
        GoRoute(
          path: '/app/movement/:id',
          builder: (_, _) => const SizedBox.shrink(),
        ),
      ],
    );
    final movementApi = _FakeMovementApi(
      api,
      items: items,
      detail: detail,
      trailData: trail,
      trailError: trailError,
      liveTrips: liveTrips,
      livePointPage: livePointPage,
      reportRows: reportRows,
    );
    captureApi?.call(movementApi);
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        Provider<ApiClient>.value(value: api),
        Provider<AuthApi>.value(value: AuthApi(api)),
        Provider<NotificationApi>.value(value: NotificationApi(api)),
        ChangeNotifierProvider<NotificationsController>(
          create: (_) =>
              NotificationsController(NotificationApi(api), appState),
        ),
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController.initial(),
        ),
        Provider<MovementApi>.value(value: movementApi),
        ChangeNotifierProvider<MovementLifecycleCoordinator>(
          create: (_) => MovementLifecycleCoordinator(movementApi, appState),
        ),
        Provider<BranchApi>.value(value: _FakeBranchApi(api, branches)),
      ],
      child: MaterialApp.router(
        theme: buildAppTheme(),
        darkTheme: buildDarkTheme(),
        themeMode: themeMode,
        routerConfig: router,
      ),
    );
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump(); // resolve the fake fetch future
    await tester.pump(
      const Duration(milliseconds: 80),
    ); // paint the resolved content (no pumpAndSettle: loaders animate)
  }

  const widths = [
    320.0,
    360.0,
    390.0,
    768.0,
    900.0,
    901.0,
    1023.0,
    1024.0,
    1440.0,
  ];

  for (final w in widths) {
    testWidgets('MyMovementPage paints without overflow @ ${w.toInt()}px', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(w, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(child: const MyMovementPage(), user: employee, items: populated),
      );
      await settle(tester);
      expect(
        tester.takeException(),
        isNull,
        reason: 'MyMovementPage overflowed @ ${w.toInt()}px',
      );
      expect(
        find.textContaining('Client site visit'),
        findsWidgets,
        reason: 'the request cards rendered',
      );
    });

    testWidgets('MovementQueuePage paints without overflow @ ${w.toInt()}px', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(w, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(child: const MovementQueuePage(), user: admin, items: populated),
      );
      await settle(tester);
      expect(
        tester.takeException(),
        isNull,
        reason: 'MovementQueuePage overflowed @ ${w.toInt()}px',
      );
    });

    testWidgets(
      'MovementDetailPage (owner, active trip) paints without overflow @ ${w.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(w, 900);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          host(
            child: const MovementDetailPage(id: '42'),
            user: owner,
            detail: _mk('42', 'approved'),
            trail: _trail('active'),
          ),
        );
        await settle(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'MovementDetailPage overflowed @ ${w.toInt()}px',
        );
        expect(
          find.byType(MovementTrailMap),
          findsOneWidget,
          reason: 'the trail map rendered (placeholder)',
        );
        expect(
          find.text('Complete'),
          findsWidgets,
          reason: 'the owner of an active trip can complete it',
        );
      },
    );
  }

  testWidgets(
    'active detail resumes silently without starting or requiring reconnect',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final startedAt = DateTime.utc(2026, 7, 11, 8, 22, 5);
      final trail = MovementTrail(
        session: MovementSession(
          id: 's-resume',
          status: 'active',
          startedAt: startedAt,
          pointCount: 1,
        ),
        serverTime: startedAt,
        durationS: 0,
        expectedIntervalS: 5,
        points: [
          MovementTrailPoint(
            id: '1',
            lat: 30.65,
            lng: 76.75,
            recordedAt: startedAt,
          ),
        ],
      );
      _FakeMovementApi? fake;
      await tester.pumpWidget(
        host(
          child: const MovementDetailPage(id: '42'),
          user: owner,
          detail: _mk('42', 'approved'),
          trail: trail,
          captureApi: (api) => fake = api,
        ),
      );
      await settle(tester);

      expect(find.text('0 min'), findsOneWidget);
      expect(find.text('Reconnect phone tracking'), findsNothing);
      expect(fake?.requestByIdCalls, 1);
      expect(fake?.trailCalls, 1);
      expect(fake?.startCalls, 0);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));

      expect(fake?.requestByIdCalls, 2);
      expect(fake?.trailCalls, 2);
      expect(fake?.startCalls, 0, reason: 'resume must never call /start');
      expect(find.text('Reconnect phone tracking'), findsNothing);

      await tester.pump(const Duration(seconds: 5));
      await tester.pump();
      expect(fake?.trailCalls, 3, reason: 'active detail silently stays live');
      expect(
        fake?.startCalls,
        0,
        reason: 'live refresh must never call /start',
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'active detail surfaces native battery restriction without overflow',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 900);
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      const channel = MethodChannel('anvatrix/movement_tracking');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            if (call.method != 'status') return null;
            return <String, Object?>{
              'supported': true,
              'ok': true,
              'code': 'collector_active',
              'session_id': 's1',
              'subscribed': true,
              'battery_optimization_ignored': false,
              'background_restricted': true,
            };
          });
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      await tester.pumpWidget(
        host(
          child: const MovementDetailPage(id: '42'),
          user: owner,
          detail: _mk('42', 'approved'),
          trail: _trail('active'),
        ),
      );
      await settle(tester);

      expect(find.text('Phone setup needs attention'), findsOneWidget);
      expect(
        find.textContaining('battery usage to Unrestricted'),
        findsOneWidget,
      );
      expect(find.text('Reconnect phone tracking'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      debugDefaultTargetPlatformOverride = null;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    },
  );

  testWidgets(
    'Movement approvals keeps one in-body title and frozen shell chrome',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1024, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(child: const MovementQueuePage(), user: admin, items: populated),
      );
      await settle(tester);

      expect(find.text('Movement approvals'), findsOneWidget);
      expect(find.byTooltip('Back'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('MyMovementPage empty state paints without overflow (mobile)', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      host(child: const MyMovementPage(), user: employee),
    );
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('No trips yet'), findsOneWidget);
    expect(find.text('Request a field trip'), findsWidgets);
  });

  testWidgets('request form explains each field and blocks unclear input', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    late _FakeMovementApi fake;
    await tester.pumpWidget(
      host(
        child: const Scaffold(body: MovementRequestDialog()),
        user: employee,
        captureApi: (api) => fake = api,
      ),
    );
    await tester.pump();

    expect(find.text('Work purpose *'), findsOneWidget);
    expect(
      find.text(
        'State the task or customer clearly so your manager can decide without calling you.',
      ),
      findsOneWidget,
    );
    expect(find.text('Destination or area'), findsOneWidget);
    expect(find.text('Planned departure'), findsOneWidget);
    expect(find.text('Expected return'), findsOneWidget);
    final purposeDecorator = tester.widget<InputDecorator>(
      findAppTextFieldDecorator('Work purpose *'),
    );
    expect(
      purposeDecorator.decoration.hintText,
      'State the task or customer clearly so your manager can decide without calling you.',
    );
    expect(purposeDecorator.decoration.helperText, isNull);

    await tester.ensureVisible(find.text('Send for approval'));
    await tester.tap(find.text('Send for approval'));
    await tester.pump();
    expect(
      find.text('Tell your manager why this trip is needed.'),
      findsOneWidget,
    );
    expect(fake.submitCalls, 0);

    final fields = find.byType(TextFormField);
    expect(fields, findsNWidgets(2));
    await tester.enterText(fields.at(0), 'Install equipment at ABC Hospital');
    await tester.enterText(fields.at(1), List<String>.filled(501, 'x').join());
    await tester.ensureVisible(find.text('Send for approval'));
    await tester.tap(find.text('Send for approval'));
    await tester.pump();
    expect(
      find.text('Keep the destination under 500 characters.'),
      findsOneWidget,
    );
    expect(fake.submitCalls, 0);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 360.0]) {
    testWidgets(
      'request dialog keeps fixed header and reachable submit with keyboard @ ${width.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(width, 640);
        addTearDown(() {
          tester.view.resetViewInsets();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          host(
            child: const Scaffold(body: MovementRequestDialog()),
            user: employee,
          ),
        );
        await tester.pump();

        await tester.tap(find.byType(EditableText).first);
        tester.view.viewInsets = const FakeViewPadding(bottom: 220);
        await tester.pump(const Duration(milliseconds: 300));

        final scroll = find.byType(SingleChildScrollView);
        for (var index = 0; index < 5; index++) {
          await tester.drag(scroll, const Offset(0, -240));
          await tester.pump();
        }
        final submit = find.text('Send for approval');
        expect(tester.getRect(submit).bottom, lessThanOrEqualTo(420));
        await tester.tap(submit);
        await tester.pump();
        for (var index = 0; index < 2; index++) {
          await tester.drag(scroll, const Offset(0, -160));
          await tester.pump();
        }

        final headerRect = tester.getRect(
          find.byKey(const ValueKey<String>('movement-request-header')),
        );
        final titleRect = tester.getRect(find.text('Request a field trip'));
        final purposeDecorator = tester.widget<InputDecorator>(
          findAppTextFieldDecorator('Work purpose *'),
        );
        expect(headerRect.top, greaterThanOrEqualTo(0));
        expect(headerRect.bottom, lessThanOrEqualTo(420));
        expect(titleRect.top, greaterThanOrEqualTo(headerRect.top));
        expect(titleRect.bottom, lessThanOrEqualTo(headerRect.bottom));
        expect(purposeDecorator.decoration.helperText, isNull);
        expect(tester.getRect(submit).bottom, lessThanOrEqualTo(420));
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'MovementQueuePage empty state paints without overflow (dark, mobile)',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 780);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(
          child: const MovementQueuePage(),
          user: admin,
          themeMode: ThemeMode.dark,
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('No pending requests'), findsOneWidget);
    },
  );

  testWidgets(
    'MovementDetailPage: approved-not-started explains phone start (owner, mobile)',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 780);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(
          child: const MovementDetailPage(id: '42'),
          user: owner,
          detail: _mk('42', 'approved'),
          trail: const MovementTrail(), // no session yet
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Start trip on phone'), findsOneWidget);
      expect(
        find.textContaining('Approved — not started yet.'),
        findsOneWidget,
      );
    },
  );

  testWidgets(
    'MovementDetailPage: trail failure is an error, not a not-started trip',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 820);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(
          child: const MovementDetailPage(id: '42'),
          user: owner,
          detail: _mk('42', 'approved'),
          trailError: StateError('trail unavailable'),
        ),
      );
      await settle(tester);

      expect(
        find.text('Could not load this movement. Please try again.'),
        findsOneWidget,
      );
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Start trip on phone'), findsNothing);
      expect(find.textContaining('not started yet'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unsupported device cannot create a server tracking session', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 820);
    addTearDown(() {
      debugDefaultTargetPlatformOverride = null;
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    late _FakeMovementApi fake;
    await tester.pumpWidget(
      host(
        child: const MovementDetailPage(id: '42'),
        user: owner,
        detail: _mk('42', 'approved'),
        trail: const MovementTrail(),
        captureApi: (api) => fake = api,
      ),
    );
    await settle(tester);

    await tester.tap(find.text('Start trip on phone'));
    await tester.pump();

    expect(
      fake.startCalls,
      0,
      reason: 'phone preflight must happen before POST /start',
    );
    expect(
      find.text(
        'Open the Anvatrix app on your Android phone, go to My trips → this '
        'trip, and tap Start trip on phone.',
      ),
      findsOneWidget,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('MovementQueuePage Decided uses the terminal server bucket', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(768, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    late _FakeMovementApi fake;
    await tester.pumpWidget(
      host(
        child: const MovementQueuePage(),
        user: admin,
        items: populated,
        captureApi: (api) => fake = api,
      ),
    );
    await settle(tester);

    await tester.tap(find.text('Decided'));
    await settle(tester);

    expect(fake.queueStatuses, contains('terminal'));
    expect(find.text('Rejected'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  // The approved W4 notice explains what Approve does, so it belongs where an
  // Approve button exists. _listHeader is passed to BOTH tabs, so without a gate
  // it also paints on Decided (terminal rows draw no actions) and above the empty
  // state. These pin the gate rather than the copy.
  testWidgets('MovementQueuePage: the approval notice shows on Pending with data', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(768, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      host(child: const MovementQueuePage(), user: admin, items: populated),
    );
    await settle(tester);

    expect(find.textContaining('it does not start it'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MovementQueuePage: the approval notice is absent on Decided', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(768, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      host(child: const MovementQueuePage(), user: admin, items: populated),
    );
    await settle(tester);
    expect(find.textContaining('it does not start it'), findsOneWidget);

    await tester.tap(find.text('Decided'));
    await settle(tester);

    expect(
      find.textContaining('it does not start it'),
      findsNothing,
      reason: 'terminal rows offer no Approve, so the notice qualifies nothing',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'MovementQueuePage: the approval notice is absent on an empty queue',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(360, 780);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(child: const MovementQueuePage(), user: admin),
      );
      await settle(tester);

      expect(find.text('No pending requests'), findsOneWidget);
      expect(find.textContaining('it does not start it'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'MovementDetailPage: a manager sees Mark-reviewed on a completed trip (tablet)',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(768, 1024);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(
          child: const MovementDetailPage(id: '42'),
          user: admin, // not the owner (u9)
          detail: _mk('42', 'approved'),
          trail: _trail('completed'),
        ),
      );
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Mark reviewed'), findsOneWidget);
    },
  );

  testWidgets('visual capture — movement request dialog at 390 dark', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(390, 844), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          host(
            child: const MyMovementPage(),
            user: employee,
            items: populated,
            themeMode: ThemeMode.dark,
          ),
        ),
      );
      await settle(tester);

      final requestAction = find.text('Request a field trip').last;
      await tester.ensureVisible(requestAction);
      await tester.tap(requestAction);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 50));

      expect(find.text('Work purpose *'), findsOneWidget);
      final submitAction = find.text('Send for approval');
      await tester.ensureVisible(submitAction);
      await tester.tap(submitAction);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final validationMessage = find.text(
        'Tell your manager why this trip is needed.',
      );
      expect(validationMessage, findsOneWidget);
      await tester.ensureVisible(validationMessage);
      await tester.pump(const Duration(milliseconds: 50));
      final dialogRect = tester.getRect(find.byType(MovementRequestDialog));
      final headerRect = tester.getRect(
        find.byKey(const ValueKey<String>('movement-request-header')),
      );
      final titleRect = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('movement-request-header')),
          matching: find.text('Request a field trip'),
        ),
      );
      final headerIconRect = tester.getRect(
        find.descendant(
          of: find.byKey(const ValueKey<String>('movement-request-header')),
          matching: find.byIcon(Icons.add_location_alt_outlined),
        ),
      );
      expect(headerRect.top, greaterThanOrEqualTo(dialogRect.top));
      expect(headerRect.bottom, lessThanOrEqualTo(dialogRect.bottom));
      expect(titleRect.top, greaterThanOrEqualTo(headerRect.top));
      expect(titleRect.bottom, lessThanOrEqualTo(headerRect.bottom));
      expect(headerIconRect.top, greaterThanOrEqualTo(headerRect.top));
      expect(headerIconRect.bottom, lessThanOrEqualTo(headerRect.bottom));
      expect(find.byType(HrmsClayScope), findsWidgets);
      expect(
        Theme.of(tester.element(find.text('Work purpose *'))).brightness,
        Brightness.dark,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile(
          'goldens/hrms/movement-390-dark-request-dialog-error.png',
        ),
      );
    });
  });

  // ── Phase 3 — live board + history/reports ──────────────────────────────────────────────────────
  final liveTrips = [
    MovementLiveTrip(
      requestId: '1',
      sessionId: 's1',
      userId: 'e1',
      employeeName: 'Ravi Kumar',
      employeeCode: 'EMP1',
      purpose: 'Client visit',
      branchName: 'HQ',
      branchLat: 12.97,
      branchLng: 77.59,
      lastLat: 12.98,
      lastLng: 77.60,
      lastPointAt: DateTime(2026, 7, 1, 10, 40),
      distanceM: 2100,
      maxDistanceFromBranchM: 1500,
      collectorState: 'running',
    ),
    MovementLiveTrip(
      requestId: '2',
      sessionId: 's2',
      userId: 'e2',
      employeeName: 'Sita Devi',
      employeeCode: 'EMP2',
      purpose: 'Bank run',
      branchName: 'HQ',
      branchLat: 12.97,
      branchLng: 77.59,
      lastLat: 12.96,
      lastLng: 77.58,
      lastPointAt: DateTime(2026, 7, 1, 10, 30),
      distanceM: 900,
      collectorState: 'running',
    ),
  ];
  const reportBranches = [
    Branch(id: 'branch-hq', name: 'HQ'),
    Branch(id: 'branch-field', name: 'Field office', isActive: false),
  ];
  final reportRows = [
    MovementReportRow(
      requestId: '1',
      requestStatus: 'approved',
      purpose: 'Client site visit',
      employeeName: 'Ravi Kumar',
      employeeCode: 'EMP1',
      branchName: 'HQ',
      sessionStatus: 'completed',
      createdAt: DateTime(2026, 7, 1),
      startedAt: DateTime(2026, 7, 1, 9),
      endedAt: DateTime(2026, 7, 1, 11),
      pointCount: 40,
      distanceM: 5400,
      maxDistanceFromBranchM: 3200,
    ),
    MovementReportRow(
      requestId: '2',
      requestStatus: 'pending',
      purpose: 'Bank deposit',
      employeeName: 'Sita Devi',
      employeeCode: 'EMP2',
      branchName: 'HQ',
      createdAt: DateTime(2026, 7, 2),
    ),
    MovementReportRow(
      requestId: '3',
      requestStatus: 'approved',
      purpose: 'Site inspection',
      employeeName: 'Amit Roy',
      branchName: 'HQ',
      sessionStatus: 'active',
      createdAt: DateTime(2026, 7, 3),
      startedAt: DateTime(2026, 7, 3, 14),
      pointCount: 12,
      distanceM: 1800,
    ),
  ];
  final livePointPage = MovementPointPage(
    requestId: '1',
    sessionId: 's1',
    status: 'active',
    points: [
      MovementTrailPoint(
        id: '10',
        devicePointId: '10',
        lat: 12.970,
        lng: 77.590,
        recordedAt: DateTime.utc(2026, 7, 10, 10),
      ),
      MovementTrailPoint(
        id: '11',
        devicePointId: '11',
        lat: 12.975,
        lng: 77.595,
        recordedAt: DateTime.utc(2026, 7, 10, 10, 0, 30),
      ),
      MovementTrailPoint(
        id: '12',
        devicePointId: '12',
        lat: 12.980,
        lng: 77.600,
        recordedAt: DateTime.utc(2026, 7, 10, 10, 1),
      ),
    ],
    nextAfterId: '12',
    hasMore: false,
    historyTruncated: true,
    rawPointCount: 24000,
    serverTime: DateTime.utc(2026, 7, 10, 10, 1),
    expectedIntervalS: 30,
  );

  for (final w in widths) {
    testWidgets('MovementLivePage paints without overflow @ ${w.toInt()}px', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(w, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(
          child: const MovementLivePage(),
          user: admin,
          liveTrips: liveTrips,
        ),
      );
      await settle(tester);
      expect(
        tester.takeException(),
        isNull,
        reason: 'MovementLivePage overflowed @ ${w.toInt()}px',
      );
      expect(find.byType(MovementLiveMap), findsOneWidget);
      expect(find.text('Ravi Kumar'), findsOneWidget);
      expect(
        find.byType(FloatingActionButton),
        w < 1024 ? findsOneWidget : findsNothing,
      );
      await tester.pumpWidget(
        const SizedBox.shrink(),
      ); // dispose → cancels the 20s poll timer
    });

    testWidgets(
      'MovementHistoryPage paints without overflow @ ${w.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(w, 900);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          host(
            child: const MovementHistoryPage(),
            user: admin,
            reportRows: reportRows,
            branches: reportBranches,
          ),
        );
        await settle(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'MovementHistoryPage overflowed @ ${w.toInt()}px',
        );
        expect(find.textContaining('Ravi Kumar'), findsWidgets);
        expect(
          find.byType(FloatingActionButton),
          w < 1024 ? findsOneWidget : findsNothing,
        );
        expect(
          find.byType(AppPagedDataTable<MovementReportRow>),
          w < 1024 ? findsNothing : findsOneWidget,
        );
        if (w < 1024) {
          expect(find.byType(DataTable), findsNothing);
          final filters = tester
              .widget<FilterFab>(find.byType(FilterFab))
              .filters;
          expect(filters.map((filter) => filter.label), [
            'Branch',
            'Request status',
            'Trip status',
            'Requested date',
          ]);
          expect(filters.first.options.map((option) => option.label), [
            'HQ',
            'Field office',
          ]);
          expect(find.byType(AppSearchableSelect<String?>), findsNothing);
        } else {
          final headerFilters = tester
              .widgetList<AppTableHeaderFilter>(
                find.byType(AppTableHeaderFilter),
              )
              .map((header) => header.filter.label)
              .toSet();
          expect(headerFilters, {
            'Branch',
            'Request status',
            'Trip status',
            'Requested date',
          });
          expect(find.byType(AppTablePaginationFooter), findsOneWidget);
          expect(find.textContaining('Total pages: 1'), findsOneWidget);
        }
      },
    );
  }

  testWidgets(
    'Trip report request and trip status filters remain independent',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      late _FakeMovementApi fake;
      await tester.pumpWidget(
        host(
          child: const MovementHistoryPage(),
          user: admin,
          reportRows: reportRows,
          branches: reportBranches,
          captureApi: (api) => fake = api,
        ),
      );
      await settle(tester);

      var filters = tester.widget<FilterFab>(find.byType(FilterFab)).filters;
      expect(filters.map((filter) => filter.label), [
        'Branch',
        'Request status',
        'Trip status',
        'Requested date',
      ]);
      filters[1].onChanged('approved');
      await settle(tester);
      filters = tester.widget<FilterFab>(find.byType(FilterFab)).filters;
      filters[2].onChanged('completed');
      await settle(tester);
      expect(fake.reportCalls.last.requestStatus, 'approved');
      expect(fake.reportCalls.last.tripStatus, 'completed');
      expect(fake.reportCalls.last.page, 1);

      filters = tester.widget<FilterFab>(find.byType(FilterFab)).filters;
      filters[1].onChanged(null);
      await settle(tester);
      expect(fake.reportCalls.last.requestStatus, isNull);
      expect(
        fake.reportCalls.last.tripStatus,
        'completed',
        reason: 'clearing Request status must not clear Trip status',
      );
    },
  );

  testWidgets('Trip report desktop keeps the exact zero-result footer', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1024, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      host(
        child: const MovementHistoryPage(),
        user: admin,
        branches: reportBranches,
      ),
    );
    await settle(tester);
    expect(tester.takeException(), isNull);
    expect(find.byType(AppPagedDataTable<MovementReportRow>), findsOneWidget);
    expect(find.byType(AppTableHeaderFilter), findsNWidgets(4));
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
  });

  for (final w in const [320.0, 360.0, 390.0, 768.0, 1023.0, 1024.0, 1440.0]) {
    testWidgets('MovementHistoryPage paints in dark mode @ ${w.toInt()}px', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = Size(w, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        host(
          child: const MovementHistoryPage(),
          user: admin,
          reportRows: reportRows,
          branches: reportBranches,
          themeMode: ThemeMode.dark,
        ),
      );
      await settle(tester);
      expect(
        tester.takeException(),
        isNull,
        reason: 'Dark MovementHistoryPage overflowed @ ${w.toInt()}px',
      );
      expect(
        find.byType(AppPagedDataTable<MovementReportRow>),
        w < 1024 ? findsNothing : findsOneWidget,
      );
      expect(find.byType(FilterFab), w < 1024 ? findsOneWidget : findsNothing);
    });
  }

  for (final w in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    testWidgets(
      'Live tracking detail + map render in dark mode @ ${w.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(w, 900);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        await tester.pumpWidget(
          host(
            child: const MovementDetailPage(id: '42'),
            user: owner,
            detail: _mk('42', 'approved'),
            trail: _trail('active'),
            themeMode: ThemeMode.dark,
          ),
        );
        await settle(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Dark MovementDetailPage overflowed @ ${w.toInt()}px',
        );

        await tester.pumpWidget(
          host(
            child: const MovementLivePage(),
            user: admin,
            liveTrips: liveTrips,
            themeMode: ThemeMode.dark,
          ),
        );
        await settle(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Dark MovementLivePage overflowed @ ${w.toInt()}px',
        );
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final w in [390.0, 1440.0]) {
    testWidgets(
      'MovementLivePage selects one route accessibly @ ${w.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(w, 900);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          host(
            child: const MovementLivePage(),
            user: admin,
            liveTrips: liveTrips,
            livePointPage: livePointPage,
          ),
        );
        await settle(tester);
        if (w < 600) {
          final pageList = find.byWidgetPredicate(
            (widget) =>
                widget is ListView &&
                widget.physics is AlwaysScrollableScrollPhysics,
          );
          expect(pageList, findsOneWidget);
          await tester.drag(pageList, const Offset(0, -900));
          await tester.pumpAndSettle();
        } else {
          await tester.ensureVisible(find.text('Ravi Kumar'));
        }
        await tester.tap(find.text('Ravi Kumar'));
        await settle(tester);

        final map = tester.widget<MovementLiveMap>(
          find.byType(MovementLiveMap),
        );
        expect(map.selectedTrip?.requestId, '1');
        expect(map.selectedPoints, hasLength(3));
        expect(map.following, isTrue);
        expect(map.historyTruncated, isTrue);
        expect(find.text('Expected fixes · 30s'), findsOneWidget);
        expect(find.text('Live'), findsWidgets);
        expect(find.widgetWithText(AppChip, 'Fresh GPS'), findsOneWidget);
        expect(
          find.textContaining('Older route history is simplified'),
          findsOneWidget,
        );
        expect(find.byTooltip('Pause route follow'), findsOneWidget);
        expect(find.byTooltip('View trip details'), findsWidgets);
        expect(tester.takeException(), isNull);

        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final w in widths) {
    testWidgets(
      'MovementSettingsPage paints without overflow @ ${w.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1.0;
        tester.view.physicalSize = Size(w, 900);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          host(child: const MovementSettingsPage(), user: admin),
        );
        await settle(tester);
        expect(
          tester.takeException(),
          isNull,
          reason: 'MovementSettingsPage overflowed @ ${w.toInt()}px',
        );
        expect(find.text('Save settings'), findsOneWidget);
        expect(find.text('Manager review required'), findsOneWidget);
        expect(find.text('Long stop label after *'), findsOneWidget);
        expect(find.textContaining('trip activity timeline'), findsOneWidget);
        expect(
          find.textContaining('apply when a new trip starts'),
          findsOneWidget,
        );
        expect(find.text('Allowed range: 1-1000 metres.'), findsOneWidget);
      },
    );
  }
}
