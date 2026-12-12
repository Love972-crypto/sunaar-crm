import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_permission.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/attendance_permissions_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_permissions_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// HRMS Phase 4 · Day 1 — AttendancePermissionsPage render smoke (ZERO coverage
// before this). Fake AttendancePermissionsApi, no network. The two key asserts:
//   • ≥900 desktop  → the frozen identity-column matrix paints (Emp code,
//     Emp name, Branch name, an employee row) with no exception.
//   • <900 mobile   → the per-employee CARD list paints at 360px wide with NO
//     render/overflow exception (the no-horizontal-scroll lock, R19).
// Timed pump() — NEVER pumpAndSettle (BrandLoadingView carries a repeating anim).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

AttendancePermissionMatrix _matrix({int count = 2}) =>
    AttendancePermissionMatrix.fromJson({
      'defaults': {
        'mobile_attendance': true,
        'geofencing': true,
        'biometric_registered': false,
        'attendance_method': 'mobile',
      },
      'data': [
        for (var i = 1; i <= count; i++)
          {
            'user_id': 'u$i',
            'name': switch (i) {
              1 => 'Ramesh Kumar',
              2 => 'Asha Rao',
              _ => 'Employee $i',
            },
            'emp_code': 'E${i.toString().padLeft(3, '0')}',
            'branch_id': 'br-1',
            'branch_name': 'Mohali',
            'mobile_attendance': i % 3 != 0,
            'geofencing': true,
            'biometric_registered': i.isOdd,
            'attendance_method': i % 2 == 0 ? 'biometric' : 'mobile',
            'has_override': i.isEven,
          },
      ],
    });

class _FakeApi extends AttendancePermissionsApi {
  _FakeApi({AttendancePermissionMatrix? matrix})
    : _matrixData = matrix,
      super(_DummyClient());
  final AttendancePermissionMatrix? _matrixData;

  @override
  Future<AttendancePermissionMatrix> list({String? branchId}) async =>
      _matrixData ?? _matrix();

  @override
  Future<AttendancePermissionRow> patch(
    String userId, {
    bool? mobileAttendance,
    bool? geofencing,
    bool? biometricRegistered,
    String? attendanceMethod,
  }) async => AttendancePermissionRow(
    userId: userId,
    mobileAttendance: mobileAttendance ?? true,
    geofencing: geofencing ?? true,
    biometricRegistered: biometricRegistered ?? false,
    attendanceMethod: attendanceMethod ?? 'mobile',
    hasOverride: true,
  );
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => const BranchPage(
    items: [Branch(id: 'br-1', name: 'Mohali')],
    page: 1,
    limit: 100,
    total: 1,
  );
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

Widget _wrap(Widget page, {String role = 'admin', _FakeApi? api}) {
  final state = _state(role: role);
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<AttendancePermissionsApi>.value(value: api ?? _FakeApi()),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: page),
  );
}

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

// Let the async fetch (didChangeDependencies → list/branches) settle. Timed pumps
// — NEVER pumpAndSettle (BrandLoadingView carries a repeating animation).
Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 60));
  await t.pump(const Duration(milliseconds: 60));
}

void main() {
  testWidgets(
    'desktop: frozen-column matrix renders defaults + an employee row, no overflow',
    (t) async {
      _size(t, 1800, 1600);
      await t.pumpWidget(_wrap(const AttendancePermissionsPage()));
      await _settle(t);

      // The page title is in the content header; the removed defaults card stays gone.
      expect(find.text('Attendance permissions'), findsWidgets);
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
      expect(find.text('Global defaults'), findsNothing);
      // V2 Slice A / L8: the misleading Auto punch-out toggle is gone for good.
      expect(find.textContaining('Auto punch'), findsNothing);
      expect(find.text('Auto out'), findsNothing);
      // The frozen identity headers + employees from the matrix.
      expect(find.text('EMP CODE'), findsOneWidget);
      expect(find.text('EMP NAME'), findsOneWidget);
      expect(find.text('BRANCH NAME'), findsOneWidget);
      expect(find.text('EMPLOYEE'), findsNothing);
      expect(
        t.getTopLeft(find.text('EMP CODE')).dx,
        lessThan(t.getTopLeft(find.text('EMP NAME')).dx),
      );
      expect(
        t.getTopLeft(find.text('EMP NAME')).dx,
        lessThan(t.getTopLeft(find.text('BRANCH NAME')).dx),
      );
      expect(find.text('Ramesh Kumar'), findsOneWidget);
      expect(find.text('Asha Rao'), findsOneWidget);
      expect(
        t
            .getSize(
              find.byKey(const ValueKey('attendance-permissions-control-grid')),
            )
            .width,
        greaterThan(1000),
        reason:
            'control columns should fill the wide table instead of leaving right blank space',
      );
      final disabledSwitches = t
          .widgetList<Switch>(find.byType(Switch))
          .where((w) => w.onChanged == null)
          .length;
      expect(
        disabledSwitches,
        2,
        reason:
            'Biometric is coming soon and must be visible but non-clickable',
      );
      expect(
        t.takeException(),
        isNull,
        reason: 'no render exception in the desktop matrix',
      );
    },
  );

  testWidgets(
    'desktop: matrix loads next 50 inside its frozen-header viewport',
    (t) async {
      _size(t, 1200, 1000);
      await t.pumpWidget(
        _wrap(
          const AttendancePermissionsPage(),
          api: _FakeApi(matrix: _matrix(count: 60)),
        ),
      );
      await _settle(t);

      expect(find.text('EMP CODE'), findsOneWidget);
      expect(find.text('Employee 60'), findsNothing);

      final gridScroll = find.byType(ListView).last;
      for (var i = 0; i < 12; i++) {
        if (find.text('Employee 60').evaluate().isNotEmpty) break;
        await t.drag(gridScroll, const Offset(0, -700));
        await t.pump(const Duration(milliseconds: 60));
      }

      expect(find.text('Employee 60'), findsOneWidget);
      expect(find.text('EMP CODE'), findsOneWidget);
      expect(
        t.getTopLeft(find.text('EMP CODE')).dy,
        lessThan(t.getTopLeft(find.text('Employee 60')).dy),
        reason: 'matrix header should stay frozen while rows scroll internally',
      );
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'mobile: per-employee cards render at 360px with no horizontal-scroll overflow',
    (t) async {
      _size(
        t,
        360,
        2600,
      ); // narrow WIDTH (overflow check) but tall so cards paint
      await t.pumpWidget(_wrap(const AttendancePermissionsPage()));
      await _settle(t);

      expect(find.text('Global defaults'), findsNothing);
      // V2 Slice A / L8: the misleading Auto punch-out toggle is gone for good.
      expect(find.textContaining('Auto punch'), findsNothing);
      expect(find.text('Auto out'), findsNothing);
      // The mobile per-employee card list (no desktop frozen-column header here).
      expect(find.text('Ramesh Kumar'), findsOneWidget);
      expect(find.text('Asha Rao'), findsOneWidget);
      await t.tap(find.text('Ramesh Kumar'));
      await t.pump(const Duration(milliseconds: 120));
      expect(find.text('Biometric registered'), findsOneWidget);
      expect(
        find.text('Coming soon. Device enrollment will sync automatically.'),
        findsOneWidget,
      );
      final disabledSwitches = t
          .widgetList<Switch>(find.byType(Switch))
          .where((w) => w.onChanged == null)
          .length;
      expect(disabledSwitches, 1);
      expect(find.text('EMPLOYEE'), findsNothing);
      expect(find.text('All branches'), findsNothing);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      await t.tap(find.byType(FloatingActionButton));
      await t.pumpAndSettle();
      expect(find.text('Filters'), findsOneWidget);
      expect(find.text('All branches'), findsOneWidget);
      expect(
        t.takeException(),
        isNull,
        reason:
            'no overflow / render exception at 360px (no page-level h-scroll)',
      );
    },
  );

  testWidgets('empty matrix → in-scope empty state', (t) async {
    _size(t, 1200, 1600);
    await t.pumpWidget(
      _wrap(
        const AttendancePermissionsPage(),
        api: _FakeApi(
          matrix: const AttendancePermissionMatrix(
            rows: [],
            defaults: AttendanceDefaults(),
          ),
        ),
      ),
    );
    await _settle(t);
    expect(find.text('No employees in scope'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
