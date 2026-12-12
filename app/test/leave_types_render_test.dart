import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_balance.dart';
import 'package:anvatrix_crm/models/leave_type.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/leave_type_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/pages/app/leave_types_page.dart';
import 'package:anvatrix_crm/widgets/leave_balance_chip.dart';
import 'package:anvatrix_crm/widgets/leave_type_catalog.dart';
import 'package:anvatrix_crm/widgets/leave_type_form_dialog.dart';

// Render tests for the Leave Policy screens (HR Config → Leave Types + the form dialog +
// the shared balance chip). Fake LeaveTypeApi, no network — mirrors leave_render_test 1:1
// (the _wrap MultiProvider, setSession AppState, timed pumps; NEVER pumpAndSettle —
// BrandLoadingView carries a repeating animation that never settles).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

LeaveType _type({
  String id = 'lt-1',
  String key = 'CL',
  String name = 'Casual Leave',
  String pattern = 'annual',
  double quota = 12,
  int? earnN,
  bool isPaid = true,
  bool isActive = true,
  int requests = 0,
  int pending = 0,
  double? entitlement,
  bool flexibleOff = false,
  int assigned = 0,
  bool canDelete = false,
}) => LeaveType.fromJson({
  'id': id,
  'key': key,
  'name': name,
  'accrual_pattern': pattern,
  'default_annual_quota': quota.toString(),
  'accrual_every_n_present_days': earnN,
  'is_paid': isPaid,
  'is_active': isActive,
  'min_service_months': 0,
  'requests_count': requests,
  'pending_count': pending,
  'default_entitlement_amount': entitlement,
  'is_flexible_off': flexibleOff,
  'assigned_count': assigned,
  'can_delete': canDelete,
});

class _FakeLeaveTypeApi extends LeaveTypeApi {
  _FakeLeaveTypeApi({
    List<LeaveType> types = const [],
    this.listError,
    this.archivedListError,
    this.listHandler,
    this.deleteError,
  }) : types = List<LeaveType>.of(types),
       super(_DummyClient());

  final List<LeaveType> types;
  Object? listError;
  Object? activeListError;
  Object? archivedListError;
  Future<List<LeaveType>> Function(bool? active)? listHandler;
  final Object? deleteError;
  final List<String> deletedIds = [];

  @override
  Future<List<LeaveType>> list({bool? active}) async {
    final handler = listHandler;
    if (handler != null) return handler(active);
    if (listError != null) throw listError!;
    if (active == true && activeListError != null) throw activeListError!;
    if (active == false && archivedListError != null) {
      throw archivedListError!;
    }
    return types
        .where((type) => active == null || type.isActive == active)
        .toList();
  }

  @override
  Future<void> deletePermanently(String id) async {
    if (deleteError != null) throw deleteError!;
    deletedIds.add(id);
    types.removeWhere((type) => type.id == id);
  }
}

AppState _state({String role = 'admin'}) {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: role, name: 'Boss'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap(
  Widget page, {
  String role = 'admin',
  required LeaveTypeApi api,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<LeaveTypeApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: page,
    ),
  );
}

void _size(WidgetTester tester, double width, [double height = 1600]) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void _wide(WidgetTester tester) => _size(tester, 1200);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
  await tester.pump(const Duration(milliseconds: 60));
}

Future<void> _finishEntrance(WidgetTester tester) =>
    tester.pump(const Duration(milliseconds: 900));

Finder _menuFor(String leaveTypeName) {
  final card = find.ancestor(
    of: find.text(leaveTypeName),
    matching: find.byType(LeaveTypeCatalogCard),
  );
  return find.descendant(
    of: card,
    matching: find.byType(PopupMenuButton<String>),
  );
}

void main() {
  // 1 ─ model parsing (NUMERIC-string fidelity + new Leave Policy fields).
  group('model parsing', () {
    test('LeaveType.fromJson — earned type carries N; counts parse', () {
      final t = _type(
        key: 'EARN',
        pattern: 'per_present_days',
        quota: 0,
        earnN: 20,
        requests: 3,
        pending: 1,
      );
      expect(t.isEarned, isTrue);
      expect(t.accrualEveryNPresentDays, 20);
      expect(t.requestsCount, 3);
      expect(t.pendingCount, 1);
      expect(t.isPaid, isTrue);
      expect(t.canDelete, isFalse, reason: 'older payloads fail closed');
    });

    test('monthly policy parses direct 4/month and assignment metadata', () {
      final t = _type(
        pattern: 'monthly',
        quota: 48,
        entitlement: 4,
        flexibleOff: true,
        assigned: 2,
      );
      expect(t.defaultEntitlementAmount, 4);
      expect(t.isFlexibleOff, isTrue);
      expect(t.assignedCount, 2);
    });

    test('server can_delete is parsed only from explicit true', () {
      expect(_type(isActive: false, canDelete: true).canDelete, isTrue);
      expect(_type(isActive: false).canDelete, isFalse);
    });

    test(
      'LeaveBalance — is_paid=false + earned divisor parse; defaults hold',
      () {
        final b = LeaveBalance.fromJson({
          'leave_type_id': 'x',
          'key': 'UL',
          'name': 'Unpaid Leave (LWP)',
          'accrual_pattern': 'annual',
          'is_paid': false,
          'available': '0',
          'accrued': '0',
          'used': '2.5',
        });
        expect(b.isPaid, isFalse);
        expect(b.used, 2.5);
        // Older-server payload without the new keys → paid by default, no divisor.
        final old = LeaveBalance.fromJson({'key': 'CL', 'available': '5'});
        expect(old.isPaid, isTrue);
        expect(old.accrualEveryNPresentDays, isNull);
      },
    );
  });

  // 2 ─ the shared chip's label rules (unpaid / earned / monthly / plain).
  test('LeaveBalanceChip.labelFor — no-limit, earned, monthly, N-left', () {
    LeaveBalance bal(Map<String, dynamic> j) =>
        LeaveBalance.fromJson({'key': 'X', 'name': 'X', ...j});
    expect(
      LeaveBalanceChip.labelFor(bal({'is_paid': false, 'available': '0'})),
      'no limit',
    );
    expect(
      LeaveBalanceChip.labelFor(
        bal({
          'accrual_pattern': 'per_present_days',
          'accrual_every_n_present_days': 20,
          'available': '0',
        }),
      ),
      'earns 1 per 20 present days',
    );
    expect(
      LeaveBalanceChip.labelFor(
        bal({'accrual_pattern': 'monthly', 'available': '0'}),
      ),
      'accrues monthly',
    );
    expect(
      LeaveBalanceChip.labelFor(
        bal({'accrual_pattern': 'annual', 'available': '7.5'}),
      ),
      '7.5 left',
    );
  });

  // 3 ─ admin list: rows + rule labels + Add button + active count pill.
  testWidgets('list: admin sees rows, rule labels, Add button', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveTypesPage(),
        api: _FakeLeaveTypeApi(
          types: [
            _type(key: 'CL', name: 'Casual Leave', quota: 12),
            _type(
              id: 'lt-2',
              key: 'EARN',
              name: 'Attendance Earned',
              pattern: 'per_present_days',
              quota: 0,
              earnN: 20,
            ),
            _type(
              id: 'lt-3',
              key: 'UL',
              name: 'Unpaid Leave (LWP)',
              isPaid: false,
              quota: 0,
            ),
            _type(
              id: 'lt-4',
              key: 'OLD',
              name: 'Old Type',
              quota: 5, // distinct rule label — CL already renders "12/yr · …"
              isActive: false,
              canDelete: true,
            ),
          ],
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Casual Leave'), findsOneWidget);
    expect(find.text('12/yr · full at year start'), findsOneWidget);
    expect(find.text('Earns 1 per 20 present days'), findsOneWidget);
    expect(find.text('Unpaid (LWP)'), findsOneWidget);
    expect(find.text('Old Type'), findsNothing);
    expect(find.text('Archived (1)'), findsOneWidget);
    expect(find.text('Add leave type'), findsOneWidget);
    expect(find.text('3 active'), findsOneWidget);
    await tester.tap(find.text('Archived (1)'));
    await _settle(tester);
    expect(find.text('Old Type'), findsOneWidget);
    expect(find.text('Archived'), findsOneWidget);
  });

  // 4 ─ manager: read-only (no Add button, no action menus).
  testWidgets('list: manager is read-only', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveTypesPage(),
        role: 'manager',
        api: _FakeLeaveTypeApi(types: [_type()]),
      ),
    );
    await _settle(tester);
    expect(find.text('Casual Leave'), findsOneWidget);
    expect(find.text('Add leave type'), findsNothing);
    expect(find.byType(PopupMenuButton<String>), findsNothing);
  });

  // 5 ─ migration-pending 503 → the specific, actionable error + Retry.
  testWidgets('list: leave_policy_not_migrated → actionable error state', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveTypesPage(),
        api: _FakeLeaveTypeApi(
          listError: DioException(
            requestOptions: RequestOptions(path: '/'),
            response: Response(
              requestOptions: RequestOptions(path: '/'),
              statusCode: 503,
              data: {'error': 'leave_policy_not_migrated'},
            ),
          ),
        ),
      ),
    );
    await _settle(tester);
    expect(find.textContaining('Ask support'), findsOneWidget);
    expect(find.textContaining('migrate-leave-policy.sql'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  // 6 ─ empty state.
  testWidgets('list: empty → EmptyState with the add CTA', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(const LeaveTypesPage(), api: _FakeLeaveTypeApi(types: const [])),
    );
    await _settle(tester);
    expect(find.text('No leave types yet'), findsOneWidget);
    expect(find.text('Add your first leave type'), findsOneWidget);
  });

  // 7 ─ form dialog, create mode (annual default): quota field visible, earned-N absent,
  // Code field editable.
  testWidgets('archived: unused type can be permanently deleted', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeLeaveTypeApi(
      types: [
        _type(),
        _type(
          id: 'unused',
          key: 'TMP',
          name: 'Unused policy',
          isActive: false,
          canDelete: true,
        ),
        _type(
          id: 'history',
          key: 'OLD',
          name: 'Historical policy',
          isActive: false,
        ),
      ],
    );
    await tester.pumpWidget(_wrap(const LeaveTypesPage(), api: api));
    await _settle(tester);
    await tester.tap(find.text('Archived (2)'));
    await _settle(tester);
    await _finishEntrance(tester);

    await tester.tap(_menuFor('Unused policy'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Delete permanently'), findsOneWidget);
    final deleteItem = find.byWidgetPredicate(
      (widget) => widget is PopupMenuItem<String> && widget.value == 'delete',
    );
    Navigator.of(tester.element(deleteItem)).pop('delete');
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Delete “Unused policy” permanently?'), findsOneWidget);
    await tester.tap(find.text('Delete permanently'));
    await _settle(tester);
    expect(api.deletedIds, ['unused']);
    expect(find.text('Unused policy'), findsNothing);
    await _finishEntrance(tester);

    await tester.tap(_menuFor('Historical policy'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Permanent delete unavailable'), findsOneWidget);
    expect(find.text('Delete permanently'), findsNothing);
  });

  testWidgets(
    'list failures are independent and a failed refresh keeps stale active rows',
    (tester) async {
      _size(tester, 320, 900);
      final requestOptions = RequestOptions(path: '/v1/leave/types');
      final connectionError = DioException(
        requestOptions: requestOptions,
        type: DioExceptionType.connectionError,
      );
      final api = _FakeLeaveTypeApi(
        types: [_type(name: 'Company Casual Leave')],
        archivedListError: connectionError,
      );
      await tester.pumpWidget(_wrap(const LeaveTypesPage(), api: api));
      await _settle(tester);

      expect(find.text('Company Casual Leave'), findsOneWidget);
      expect(find.text('1 active'), findsOneWidget);
      expect(
        find.text('Archived policies are temporarily unavailable. Retry'),
        findsOneWidget,
      );

      final activeRefresh = Completer<List<LeaveType>>();
      final archivedRefresh = Completer<List<LeaveType>>();
      api.listHandler = (active) =>
          active == true ? activeRefresh.future : archivedRefresh.future;
      await tester.tap(
        find.text('Archived policies are temporarily unavailable. Retry'),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.text('Company Casual Leave'), findsOneWidget);
      expect(find.text('1 active'), findsOneWidget);
      expect(find.text('Loading archived policies'), findsOneWidget);

      activeRefresh.completeError(connectionError);
      archivedRefresh.complete(const []);
      await _settle(tester);

      expect(find.text('Company Casual Leave'), findsOneWidget);
      expect(find.text('1 active'), findsOneWidget);
      expect(find.text('Could not refresh policies · Retry'), findsOneWidget);
      expect(find.textContaining('Could not reach the backend'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('active policies paint before the archived request completes', (
    tester,
  ) async {
    _wide(tester);
    final archived = Completer<List<LeaveType>>();
    final api = _FakeLeaveTypeApi(
      listHandler: (active) => active == true
          ? Future.value([_type(name: 'Fast active policy')])
          : archived.future,
    );
    await tester.pumpWidget(_wrap(const LeaveTypesPage(), api: api));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('Fast active policy'), findsOneWidget);
    expect(find.text('Loading archived policies'), findsOneWidget);
    archived.complete(const []);
    await _settle(tester);
    expect(find.text('Loading archived policies'), findsNothing);
  });

  testWidgets('UL remains an ordinary company-authored unpaid policy', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveTypesPage(),
        api: _FakeLeaveTypeApi(
          types: [_type(key: 'UL', name: 'Unpaid Leave (LWP)', isPaid: false)],
        ),
      ),
    );
    await _settle(tester);
    expect(find.text('Payroll system'), findsNothing);
    await tester.tap(_menuFor('Unpaid Leave (LWP)'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Archive'), findsOneWidget);
    expect(find.text('Edit'), findsOneWidget);
  });

  testWidgets('COMP_OFF never trusts a stale can_delete flag', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const LeaveTypesPage(),
        api: _FakeLeaveTypeApi(
          types: [
            _type(
              key: 'COMP_OFF',
              name: 'Comp Off',
              pattern: 'on_earn',
              quota: 0,
              entitlement: 1,
              isActive: false,
              canDelete: true,
            ),
          ],
        ),
      ),
    );
    await _settle(tester);
    await tester.tap(find.text('Archived (1)'));
    await _settle(tester);
    await _finishEntrance(tester);
    expect(find.text('Payroll system'), findsOneWidget);
    await tester.tap(_menuFor('Comp Off'));
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.text('Restore'), findsOneWidget);
    expect(find.text('Payroll system policy'), findsOneWidget);
    expect(find.text('Delete permanently'), findsNothing);
    expect(find.text('Edit'), findsNothing);
  });

  testWidgets('catalog card entrance honors reduced-motion preference', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      _wrap(
        const MediaQuery(
          data: MediaQueryData(disableAnimations: true),
          child: LeaveTypesPage(),
        ),
        api: _FakeLeaveTypeApi(types: [_type()]),
      ),
    );
    await _settle(tester);
    final card = find.byType(LeaveTypeCatalogCard);
    expect(card, findsOneWidget);
    expect(
      find.ancestor(of: card, matching: find.byType(Animate)),
      findsNothing,
    );
  });

  testWidgets('archived: delete race keeps the history row and explains why', (
    tester,
  ) async {
    _wide(tester);
    final api = _FakeLeaveTypeApi(
      types: [
        _type(
          id: 'race',
          key: 'RACE',
          name: 'Race policy',
          isActive: false,
          canDelete: true,
        ),
      ],
      deleteError: DioException(
        requestOptions: RequestOptions(path: '/v1/leave/types/race/permanent'),
        response: Response(
          requestOptions: RequestOptions(
            path: '/v1/leave/types/race/permanent',
          ),
          statusCode: 409,
          data: {'error': 'leave_type_has_history'},
        ),
      ),
    );
    await tester.pumpWidget(_wrap(const LeaveTypesPage(), api: api));
    await _settle(tester);
    await tester.tap(find.text('Archived (1)'));
    await _settle(tester);
    await _finishEntrance(tester);
    await tester.tap(_menuFor('Race policy'));
    await tester.pump(const Duration(milliseconds: 350));
    final deleteItem = find.byWidgetPredicate(
      (widget) => widget is PopupMenuItem<String> && widget.value == 'delete',
    );
    Navigator.of(tester.element(deleteItem)).pop('delete');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.text('Delete permanently'));
    await _settle(tester);
    expect(find.text('Race policy'), findsOneWidget);
    expect(
      find.textContaining('linked leave history'),
      findsAtLeastNWidgets(1),
    );
  });

  for (final width in <double>[320, 360, 390, 768, 1024, 1440]) {
    for (final mode in <ThemeMode>[ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'catalog has no overflow at ${width.toInt()}px ${mode.name}',
        (tester) async {
          _size(tester, width, width < 768 ? 900 : 1100);
          await tester.pumpWidget(
            _wrap(
              const LeaveTypesPage(),
              themeMode: mode,
              api: _FakeLeaveTypeApi(
                types: [
                  _type(
                    name: 'A very long company-specific flexible leave policy',
                    key: 'FLEXIBLE_POLICY_2026',
                    pattern: 'monthly',
                    quota: 48,
                    entitlement: 4,
                    flexibleOff: true,
                    assigned: 23,
                  ),
                  _type(
                    id: 'archived-matrix',
                    name: 'Archived company policy',
                    key: 'ARCHIVED_POLICY',
                    isActive: false,
                    canDelete: true,
                  ),
                ],
              ),
            ),
          );
          await _settle(tester);
          expect(tester.takeException(), isNull);
          await tester.tap(find.text('Archived (1)'));
          await _settle(tester);
          await tester.ensureVisible(find.text('Archived company policy'));
          await tester.pump();
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('dialog: create mode shows quota, hides earned-N', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      MultiProvider(
        providers: [Provider<LeaveTypeApi>.value(value: _FakeLeaveTypeApi())],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: const Scaffold(
            body: SizedBox(width: 480, child: LeaveTypeFormDialog()),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Add leave type'), findsOneWidget);
    expect(find.text('Days per year'), findsOneWidget);
    expect(find.text('Present days per leave'), findsNothing);
    expect(find.text('Code'), findsOneWidget);
  });

  testWidgets(
    'dialog: reserved payroll codes show field-level dark-safe feedback',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        MultiProvider(
          providers: [Provider<LeaveTypeApi>.value(value: _FakeLeaveTypeApi())],
          child: MaterialApp(
            theme: buildAppTheme(),
            darkTheme: buildDarkTheme(),
            themeMode: ThemeMode.dark,
            home: const Scaffold(
              body: SizedBox(width: 480, child: LeaveTypeFormDialog()),
            ),
          ),
        ),
      );
      await tester.pump();
      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'My leave');

      for (final code in ['comp_off', 'sys_custom']) {
        await tester.enterText(fields.at(1), code);
        await tester.tap(find.text('Add'));
        await tester.pump();
        expect(
          find.text('This code is reserved for an internal payroll policy.'),
          findsOneWidget,
        );
        await tester.enterText(fields.at(1), 'MY_OFF');
        await tester.pump();
        expect(
          find.text('This code is reserved for an internal payroll policy.'),
          findsNothing,
        );
      }
    },
  );

  // 8 ─ form dialog, edit mode on an earned type: N field visible, quota hidden,
  // key locked (read-only row).
  testWidgets('dialog: edit earned type shows N, hides quota, locks code', (
    tester,
  ) async {
    _wide(tester);
    await tester.pumpWidget(
      MultiProvider(
        providers: [Provider<LeaveTypeApi>.value(value: _FakeLeaveTypeApi())],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 480,
              child: LeaveTypeFormDialog(
                initial: _type(
                  key: 'EARN',
                  name: 'Attendance Earned',
                  pattern: 'per_present_days',
                  quota: 0,
                  earnN: 20,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Edit leave type'), findsOneWidget);
    expect(find.text('Present days per leave'), findsOneWidget);
    expect(find.text('Days per year'), findsNothing);
    expect(find.text('Code can’t be changed after creation'), findsOneWidget);
  });

  testWidgets('dialog: monthly policy asks direct days/month', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      MultiProvider(
        providers: [Provider<LeaveTypeApi>.value(value: _FakeLeaveTypeApi())],
        child: MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: SizedBox(
              width: 480,
              child: LeaveTypeFormDialog(
                initial: _type(
                  pattern: 'monthly',
                  quota: 48,
                  entitlement: 4,
                  flexibleOff: true,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Days per month'), findsOneWidget);
    expect(find.textContaining('use 48'), findsNothing);
    expect(find.text('Use as payroll flexible off'), findsOneWidget);
  });
}
