import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/models/leave_balance.dart';
import 'package:anvatrix_crm/models/leave_request.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/compensation_version.dart';
import 'package:anvatrix_crm/models/payroll_group.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/user_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/document_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/compensation_api.dart';
import 'package:anvatrix_crm/services/payroll_group_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/attendance_history_view.dart';

import 'support/hrms_visual_golden.dart';

// Day 5-7 — Employee 360 (user_detail_page) render + role-gating smoke. The rebuild
// replaced the single info card with a DefaultTabController + scrollable TabBar (Customer
// Detail style). The decisive assertions: the role-gated tab set is correct (admin = 7,
// a non-admin loses Compensation), the `?tab=` deep-link lands on the right tab, and the
// shell paints with no overflow/exception at mobile + desktop.

const _uid = '11111111-1111-1111-1111-111111111111';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeUserApi extends UserApi {
  _FakeUserApi() : super(_DummyClient());
  @override
  Future<ManagedUser> get(String id) async => const ManagedUser(
    id: _uid,
    name: 'Asha Rao',
    email: 'asha@example.com',
    mobile: '9000000000',
    role: 'user',
    branchName: 'Rajouri',
    departmentName: 'Sales',
    designationName: 'Sales Officer',
    empCode: 'E001',
    isActive: true,
    isEmailVerified: true,
    monthlySalary: '25000',
    salaryType: 'monthly',
    pfApplicable: true,
    esiApplicable: true,
  );
}

class _FakeDocumentApi extends DocumentApi {
  _FakeDocumentApi() : super(_DummyClient());
  @override
  Future<List<DocumentType>> listDocumentTypes(String userId) async => const [
    DocumentType(
      id: 'dt1',
      category: 'Identity / KYC',
      name: 'Aadhaar Card',
      isMandatory: true,
    ),
  ];
  @override
  Future<DocumentList> listDocuments(String userId) async => const DocumentList(
    documents: [],
    completeness: DocumentCompleteness(missingMandatory: ['Aadhaar Card']),
  );
}

class _FakeCompensationApi extends CompensationApi {
  _FakeCompensationApi() : super(_DummyClient());

  @override
  Future<CompensationHistory> list(String userId) async =>
      const CompensationHistory(
        resolvedPayrollGroup: ResolvedPayrollGroup(
          id: 'pg1',
          name: 'Factory Monthly',
          isActive: true,
        ),
        payrollGroupResolutionSource: 'employee_assignment',
        current: CompensationVersion(
          id: 'cv1',
          userId: _uid,
          version: 1,
          effectiveFrom: '2026-07-01',
          effectiveTo: '2099-06-30',
          payBasis: 'monthly',
          rateAmount: 25000,
          payrollGroupId: 'pg1',
          reason: 'Joining compensation',
          source: 'manual',
          createdAt: '2026-07-01T10:00:00Z',
          activeNow: true,
        ),
        versions: [
          CompensationVersion(
            id: 'cv1',
            userId: _uid,
            version: 1,
            effectiveFrom: '2026-07-01',
            effectiveTo: '2099-06-30',
            payBasis: 'monthly',
            rateAmount: 25000,
            payrollGroupId: 'pg1',
            reason: 'Joining compensation',
            source: 'manual',
            createdAt: '2026-07-01T10:00:00Z',
            activeNow: true,
          ),
          CompensationVersion(
            id: 'cv2',
            userId: _uid,
            version: 2,
            effectiveFrom: '2099-07-01',
            payBasis: 'daily',
            rateAmount: 1200,
            payrollGroupId: 'pg1',
            reason: 'Future daily-rate change',
            source: 'manual',
            createdAt: '2026-07-11T10:00:00Z',
            activeNow: false,
          ),
        ],
      );
}

class _FakePayrollGroupApi extends PayrollGroupApi {
  _FakePayrollGroupApi() : super(_DummyClient());

  @override
  Future<PayrollGroupPage> list({
    bool? isActive,
    int page = 1,
    int limit = 100,
  }) async => const PayrollGroupPage(
    items: [PayrollGroup(id: 'pg1', name: 'Factory Monthly')],
    page: 1,
    limit: 100,
    total: 1,
  );
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi() : super(_DummyClient());
  @override
  Future<AttendanceMonth> fetchUserMonth(String userId, String month) async =>
      AttendanceMonth.fromJson(const {
        'month': '2026-06',
        'records': [],
        'summary': {},
        'leave_spans': [],
        'holidays': [],
      });
}

class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi() : super(_DummyClient());
  @override
  Future<List<LeaveRequest>> requestsForUser(String userId) async => const [];
  @override
  Future<List<LeaveBalance>> balanceForUser(String userId) async => const [];
}

AppUser _admin() => const AppUser(
  id: 'admin1',
  tenantId: 't1',
  role: 'admin',
  name: 'Ada Admin',
  isCrmUser: true,
);

AppUser _manager() => const AppUser(
  id: 'bm1',
  tenantId: 't1',
  role: 'manager',
  name: 'Bia Manager',
  isCrmUser: false,
);

Widget _host({
  required AppUser me,
  String location = '/app/users/$_uid',
  ThemeMode themeMode = ThemeMode.light,
  bool inSheet = false,
}) {
  final appState = AppState()..updateCurrentUser(me);
  final api = ApiClient(appState);
  final router = GoRouter(
    initialLocation: location,
    routes: [
      GoRoute(
        path: '/app/users/:id',
        builder: (_, state) => HrmsClayScope(
          child: UserDetailPage(
            id: state.pathParameters['id']!,
            inSheet: inSheet,
          ),
        ),
      ),
    ],
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: NotificationApi(api)),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(NotificationApi(api), appState),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<UserApi>.value(value: _FakeUserApi()),
      Provider<DocumentApi>.value(value: _FakeDocumentApi()),
      Provider<CompensationApi>.value(value: _FakeCompensationApi()),
      Provider<PayrollGroupApi>.value(value: _FakePayrollGroupApi()),
      Provider<AttendanceApi>.value(value: _FakeAttendanceApi()),
      Provider<LeaveApi>.value(value: _FakeLeaveApi()),
    ],
    child: MaterialApp.router(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      routerConfig: router,
    ),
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

void main() {
  setUpAll(loadHrmsVisualFonts);

  testWidgets('admin sees all 7 Employee-360 tabs with no overflow (desktop)', (
    t,
  ) async {
    _size(t, 1280, 1000);
    await t.pumpWidget(_host(me: _admin()));
    await t.pump(); // post-frame _fetch fires
    await t.pump(const Duration(milliseconds: 50)); // user resolves
    await t.pump(
      const Duration(milliseconds: 50),
    ); // chip best-effort fetch settles

    // Full-route identity/actions belong to the body; the frozen top bar keeps
    // its logo. Employee 360 only ever opens from a widget (Users rows, links,
    // My profile), so the shared in-body context Back renders below the top
    // bar (§4.7 contextual-back lock).
    final identityHeader = find.byKey(
      const ValueKey('employee-identity-header'),
    );
    expect(identityHeader, findsOneWidget);
    expect(find.text('Asha Rao'), findsWidgets);
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(find.byKey(const ValueKey('employee-tab-control')), findsOneWidget);
    expect(
      find.descendant(
        of: identityHeader,
        matching: find.byKey(const ValueKey('employee-edit-action')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: identityHeader,
        matching: find.byKey(const ValueKey('employee-more-action')),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: identityHeader, matching: find.byType(AppChip)),
      findsNWidgets(4),
    );
    expect(find.text('Edit'), findsOneWidget);
    // The full admin tab set.
    for (final label in [
      'Overview',
      'Job',
      'Compensation',
      'Documents',
      'Attendance',
      'Leave',
      'Details',
    ]) {
      expect(find.text(label), findsOneWidget, reason: 'missing tab: $label');
    }
    expect(
      t.takeException(),
      isNull,
      reason: 'tab shell threw at desktop width',
    );
  });

  testWidgets('non-admin (manager) does NOT see the Compensation tab', (
    t,
  ) async {
    _size(t, 420, 1000);
    await t.pumpWidget(_host(me: _manager()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));

    // Documents / Attendance / Leave stay visible to a manager (§7) — scoped to the TabBar,
    // because the manager-tier shell ALSO shows a 'Leave' nav label (4-role model: manager =
    // the branch-manager tier) and a bare text finder would match both.
    final tabBar = find.byType(TabBar);
    expect(
      find.descendant(of: tabBar, matching: find.text('Documents')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tabBar, matching: find.text('Attendance')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tabBar, matching: find.text('Leave')),
      findsOneWidget,
    );
    // … but Compensation is admin-only and must be gated out.
    expect(find.text('Compensation'), findsNothing);
    expect(find.byKey(const ValueKey('employee-edit-action')), findsNothing);
    expect(find.byKey(const ValueKey('employee-more-action')), findsNothing);
    expect(
      t.takeException(),
      isNull,
      reason: 'gated tab shell threw at mobile width',
    );
  });

  testWidgets('?tab=details deep-links onto the Details tab', (t) async {
    _size(t, 1280, 1000);
    await t.pumpWidget(
      _host(me: _admin(), location: '/app/users/$_uid?tab=details'),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    await t.pump(const Duration(milliseconds: 50));

    // The Details tab's Personal section heading proves we landed on it (not Overview).
    expect(find.text('Personal'), findsOneWidget);
    // Statutory + Bank sections are admin-gated and present for an admin.
    expect(find.text('Statutory'), findsOneWidget);
    expect(find.text('Bank'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final width in const [390.0, 1024.0]) {
    testWidgets(
      'Compensation is one effective monthly/daily editor at ${width.toInt()}px',
      (t) async {
        _size(t, width, 1100);
        await t.pumpWidget(
          _host(me: _admin(), location: '/app/users/$_uid?tab=compensation'),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 80));
        await t.pump(const Duration(milliseconds: 80));

        expect(find.text('Current compensation'), findsOneWidget);
        expect(find.text('Monthly gross'), findsOneWidget);
        expect(find.text('₹25,000'), findsWidgets);
        expect(find.text('Create a new effective version'), findsOneWidget);
        expect(find.text('Monthly salary'), findsWidgets);
        expect(find.text('Pay basis'), findsOneWidget);
        expect(find.text('Save pay version'), findsOneWidget);
        expect(find.text('Factory Monthly'), findsOneWidget);
        expect(find.text('Employee assignment'), findsOneWidget);
        expect(find.text('Open payroll groups'), findsOneWidget);
        expect(find.text('Upcoming'), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }

  for (final viewport in const [
    (width: 320.0, gutter: AppSpacing.lg),
    (width: 901.0, gutter: AppSpacing.xl),
  ]) {
    testWidgets(
      'Details tab uses ${viewport.gutter}px gutter at ${viewport.width}px',
      (t) async {
        _size(t, viewport.width, 1000);
        await t.pumpWidget(
          _host(me: _admin(), location: '/app/users/$_uid?tab=details'),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        await t.pump(const Duration(milliseconds: 50));

        final detailsList = find.ancestor(
          of: find.text('Personal'),
          matching: find.byType(ListView),
        );
        expect(detailsList, findsOneWidget);
        expect(
          t.widget<ListView>(detailsList).padding,
          EdgeInsets.all(viewport.gutter),
        );
        expect(t.takeException(), isNull);
      },
    );

    testWidgets(
      'Attendance tab uses ${viewport.gutter}px gutter at ${viewport.width}px',
      (t) async {
        _size(t, viewport.width, 1000);
        await t.pumpWidget(
          _host(me: _admin(), location: '/app/users/$_uid?tab=attendance'),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 50));
        await t.pump(const Duration(milliseconds: 50));

        final attendance = t.widget<AttendanceHistoryView>(
          find.byType(AttendanceHistoryView),
        );
        expect(attendance.padding, EdgeInsets.all(viewport.gutter));
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('invalid id short-circuits to the friendly invalid-link state', (
    t,
  ) async {
    _size(t, 1280, 1000);
    await t.pumpWidget(_host(me: _admin(), location: '/app/users/not-a-uuid'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));

    expect(find.text('This user link looks invalid.'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('visual capture — Employee 360 overview at 1440 light', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(1440, 900), () async {
      await tester.pumpWidget(hrmsVisualBoundary(_host(me: _admin())));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 30));

      expect(find.byType(HrmsClayScope), findsWidgets);
      expect(find.text('Asha Rao'), findsWidgets);
      expect(find.text('Overview'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/employee360-1440-light-overview.png'),
      );
    });
  });

  testWidgets('visual capture — Employee 360 details at 390 dark', (
    tester,
  ) async {
    await runHrmsVisualTest(tester, const Size(390, 844), () async {
      await tester.pumpWidget(
        hrmsVisualBoundary(
          _host(
            me: _admin(),
            location: '/app/users/$_uid?tab=details',
            themeMode: ThemeMode.dark,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump(const Duration(milliseconds: 30));

      expect(find.byType(HrmsClayScope), findsWidgets);
      expect(find.text('Personal'), findsOneWidget);
      expect(find.text('Statutory'), findsOneWidget);
      expect(find.text('Bank'), findsOneWidget);
      // Widget-opened page — the in-body context Back renders (§4.7).
      expect(find.byTooltip('Back'), findsOneWidget);
      expect(find.byTooltip('Edit'), findsOneWidget);
      expect(find.text('Edit'), findsNothing);
      expect(
        Theme.of(tester.element(find.text('Personal'))).brightness,
        Brightness.dark,
      );
      expect(tester.takeException(), isNull);
      await expectLater(
        hrmsVisualFinder,
        matchesGoldenFile('goldens/hrms/employee360-390-dark-details.png'),
      );
    });
  });

  // ── G4 body contract (`D-399`) ────────────────────────────────────────────
  //
  // `23:347` (Desktop `23:256`) pads 28 across, opens at 20 and separates its
  // sections by 16; `28:753` (Mobile `28:727`) does 16 / 16 / 12. There is no
  // tablet frame, so the tablet gutter is the house 20 that every other
  // adopted body carries.
  //
  // 700 AND 1000 ARE THE CASES THAT MATTER. The page used to read
  // `isCompact ? 16 : 24`, a two-way switch on `Responsive`, whose boundary is
  // 900 — so 700 took a phone's 16 and 1000 took a desktop's 24, and neither is
  // what the contract's 600–1023 band asks for. A revert to `isCompact` passes
  // every other width in this table and fails exactly these two.
  for (final band
      in const <({double width, double gutter, double top, double gap, String name})>[
        (width: 320, gutter: 16, top: 16, gap: 12, name: 'mobile floor'),
        (width: 390, gutter: 16, top: 16, gap: 12, name: 'mobile'),
        (width: 599, gutter: 16, top: 16, gap: 12, name: 'mobile ceiling'),
        (width: 600, gutter: 20, top: 20, gap: 16, name: 'tablet floor'),
        (width: 700, gutter: 20, top: 20, gap: 16, name: 'tablet below 900'),
        (width: 834, gutter: 20, top: 20, gap: 16, name: 'tablet'),
        (width: 1000, gutter: 20, top: 20, gap: 16, name: 'tablet above 900'),
        (width: 1023, gutter: 20, top: 20, gap: 16, name: 'tablet ceiling'),
        (width: 1024, gutter: 28, top: 20, gap: 16, name: 'desktop floor'),
        (width: 1280, gutter: 28, top: 20, gap: 16, name: 'desktop'),
      ]) {
    testWidgets(
      'Employee 360 body pads ${band.gutter}/${band.top}/${band.gap} at '
      '${band.width} (${band.name})',
      (t) async {
        _size(t, band.width, 1000);
        await t.pumpWidget(_host(me: _admin()));
        await t.pump();
        for (var i = 0; i < 8; i++) {
          await t.pump(const Duration(milliseconds: 120));
        }

        // Not vacuous: a page still on its spinner has no header to measure,
        // and every assertion below would pass against an empty frame.
        expect(find.text('Asha Rao'), findsWidgets);

        final Rect outer = t.getRect(find.byKey(employee360HeaderPadKey));
        final Rect inner = t
            .getRect(
              find
                  .descendant(
                    of: find.byKey(employee360HeaderPadKey),
                    matching: find.byType(Center),
                  )
                  .first,
            );
        expect(inner.left - outer.left, band.gutter, reason: 'left gutter');
        expect(outer.right - inner.right, band.gutter, reason: 'right gutter');
        expect(inner.top - outer.top, band.top, reason: 'body top pad');
        expect(outer.bottom - inner.bottom, band.gap, reason: 'section gap');

        // The tab strip under it takes the same gutter and the same gap, and
        // no top pad — the header above already spent it.
        final Rect tabsOuter = t.getRect(find.byKey(employee360TabsPadKey));
        final Rect tabsInner = t
            .getRect(
              find
                  .descendant(
                    of: find.byKey(employee360TabsPadKey),
                    matching: find.byType(Center),
                  )
                  .first,
            );
        expect(tabsInner.left - tabsOuter.left, band.gutter);
        expect(tabsInner.top - tabsOuter.top, 0);
        expect(tabsOuter.bottom - tabsInner.bottom, band.gap);
        expect(t.takeException(), isNull);
      },
    );
  }

  testWidgets('the Employee 360 DRAWER pads 20/16/20, not the route gutter', (
    t,
  ) async {
    // `3912:11192` (Desktop 520) and `3915:9442` (Mobile 390) are one surface
    // with one set of numbers, so this is the same at both ends of the range.
    _size(t, 1280, 1000);
    await t.pumpWidget(_host(me: _admin(), inSheet: true));
    await t.pump();
    for (var i = 0; i < 8; i++) {
      await t.pump(const Duration(milliseconds: 120));
    }
    expect(find.text('Asha Rao'), findsWidgets);

    final ListView sheet = t.widget<ListView>(
      find.byKey(employee360SheetPadKey),
    );
    expect(sheet.padding, const EdgeInsets.fromLTRB(20, 16, 20, 20));
    expect(t.takeException(), isNull);
  });
}
