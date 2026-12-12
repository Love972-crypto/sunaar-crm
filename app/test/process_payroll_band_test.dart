import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/payroll_run.dart';
import 'package:anvatrix_crm/models/payroll_run_line.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/process_payroll_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_group_api.dart';
import 'package:anvatrix_crm/services/payroll_run_api.dart';
import 'package:anvatrix_crm/services/payslip_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_navigation_visual.dart';

import 'support/layout_digest.dart';
import 'support/rendered_gutter.dart';

// Money > Payroll run (/app/payroll) on the shared workforce body contract.
// Frames: Desktop 104:134 / DARK 107:3197, Tablet 107:735, Mobile 107:2291 /
// DARK 107:4060, plus MARK PAID 104:274.
//
// What this file pins, and why each assertion is here rather than implied:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive widths: the inset this
//     page used to inherit came from `AttendanceContent`'s default, which bands
//     on `Responsive`'s 900, so it handed a 700px window a phone's 16 and a
//     1000px window a desktop's 24. Both are wrong against the contract's
//     600/1024 edges, and only a width between 600-900 and a width between
//     901-1023 can tell the two schemes apart.
//
//  2. The RENDERED rectangle, horizontally. Reading a Padding's own `.padding`
//     proves the getter was called; it cannot see an ancestor adding a second
//     inset. This page draws inside `AttendanceContent`, whose own default is
//     the replaced scheme, so it is switched off at the call site — and
//     `expectReachesRightEdge` compares BOTH block edges against the rectangle
//     AppShell hands the page, which is what catches the switch being dropped.
//
//  3. The RENDERED seam, vertically. A spacer between the title block and the
//     body block would be invisible to every assertion above, so the body's top
//     edge is pinned to the header's bottom edge. The body then opens directly
//     on the selector card, whose gap above belongs to the header block, so the
//     card's top edge is pinned to the body's top edge too.
//
//  4. The CONTENT's rendered position. Both blocks are full-bleed by
//     construction, so their own rectangles cannot see content that moved
//     inside them. The header's leading icon badge and the selector card are
//     measured against `block.left + gutter` (and the card's right edge against
//     `block.right - gutter`), which is where the user actually perceives the
//     gutter.
//
//  5. A LAYOUT DIGEST at a phone width and a desktop one — every visible string
//     and every keyed block with its rectangle, so a change no single assertion
//     names still shows up as a readable line in a diff.
//
// Non-vacuity is asserted INSIDE every loop from the totals band's EMPLOYEES
// label, which only the loaded-run branch draws: the initial prompt and the
// branded loader cannot produce it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

/// AppShell's bell needs a controller, but a layout test must never start the
/// real polling timer or touch the network.
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _FakeRunApi extends PayrollRunApi {
  _FakeRunApi({required this.detail}) : super(_DummyClient());

  final PayrollRunDetail detail;

  @override
  Future<PayrollRunDetail> createRun({
    required String periodStart,
    required String periodEnd,
    String? branchId,
    String? groupId,
    String? type,
  }) async => PayrollRunDetail(run: detail.run, lines: const []);

  @override
  Future<PayrollRunDetail> recompute(String id) async => detail;

  @override
  Future<PayrollRunDetail> get(String id) async => detail;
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
    items: [Branch(id: 'br-1', name: 'HQ')],
    page: 1,
    limit: 100,
    total: 1,
  );
}

class _FakeGroupApi extends PayrollGroupApi {
  _FakeGroupApi() : super(_DummyClient());
  @override
  Future<PayrollGroupPage> list({
    bool? isActive,
    int page = 1,
    int limit = 100,
  }) async => const PayrollGroupPage(items: [], page: 1, limit: 100, total: 0);
}

class _FakeUserApi extends UserApi {
  _FakeUserApi() : super(_DummyClient());

  static const List<ManagedUser> _users = [
    ManagedUser(
      id: 'u1',
      name: 'Ramesh Kumar',
      empCode: 'E001',
      branchName: 'HQ',
    ),
    ManagedUser(id: 'u2', name: 'Sita Devi', empCode: 'E002', branchName: 'HQ'),
  ];

  @override
  Future<UserPage> list({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    String? empCode,
    String? name,
    String? email,
    String? mobile,
    String? status,
    bool? active,
    bool excludeOwner = false,
    bool unassigned = false,
    String? payrollGroupId,
    int page = 1,
    int limit = 200,
    dynamic cancelToken,
  }) async {
    final start = (page - 1) * limit;
    return UserPage(
      items: start >= _users.length
          ? const []
          : _users.skip(start).take(limit).toList(),
      page: page,
      limit: limit,
      total: _users.length,
    );
  }
}

class _FakePayslipApi extends PayslipApi {
  _FakePayslipApi() : super(_DummyClient());
}

PayrollRunLine _line({required String userId, required num net}) =>
    PayrollRunLine(
      id: 'l-$userId',
      runId: 'r1',
      userId: userId,
      fullDays: 28,
      unpaidDays: 2,
      paidDays: 28,
      paidLeaveDays: 1,
      dailyWage: 1000,
      grossWages: 30000,
      earnedWages: 28000,
      otherEarnings: 0,
      grossEarnings: 28000,
      epf: 1800,
      esi: 210,
      pt: 200,
      netPayable: net,
      snapshot: const {
        'pay_basis': 'monthly',
        'rate_amount': 30000,
        'divisor': 30,
      },
    );

PayrollRunDetail _detail() {
  final lines = [
    _line(userId: 'u1', net: 25790),
    _line(userId: 'u2', net: 24500),
  ];
  return PayrollRunDetail(
    run: PayrollRun(
      id: 'r1',
      periodStart: '2025-07-01',
      periodEnd: '2025-07-31',
      type: 'Monthly Payroll',
      status: 'draft',
      totals: RunTotals(
        employeeCount: lines.length,
        netPayable: lines.fold<num>(0, (a, l) => a + l.netPayable),
      ),
    ),
    lines: lines,
  );
}

Widget _wrap() {
  final state = AppState();
  state.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Owner'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<PayrollRunApi>.value(value: _FakeRunApi(detail: _detail())),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
      Provider<PayrollGroupApi>.value(value: _FakeGroupApi()),
      Provider<UserApi>.value(value: _FakeUserApi()),
      Provider<PayslipApi>.value(value: _FakePayslipApi()),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      home: HrmsClayScope(
        child: ProcessPayrollPage(
          // A fixed window so the register is the same screen on every run —
          // a past period, so the run is closed rather than "projected".
          initialPeriod: DateTimeRange(
            start: DateTime(2025, 7, 1),
            end: DateTime(2025, 7, 31),
          ),
        ),
      ),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
}

/// The page opens on a "pick a period" prompt; the register only exists after
/// Load run. Every test measures the loaded screen.
Future<void> _load(WidgetTester t) async {
  await _settle(t);
  await t.tap(find.text('Load run'));
  await _settle(t);
}

/// Only the loaded run draws the persistent totals band, so this cannot be
/// satisfied by the initial prompt, the loader, or the error retry view.
void _expectLoaded(WidgetTester t, double width) {
  expect(
    find.text('EMPLOYEES'),
    findsOneWidget,
    reason: 'the run had not loaded at ${width.toInt()}px',
  );
}

// (width, header inset, body inset). The header carries the gutter both sides,
// the body's top pad above the title and the body's section gap below it; the
// body repeats the gutter, opens at zero because the header already spent the
// top pad, and closes on the bottom pad.
const List<(double, EdgeInsets, EdgeInsets)> _bands =
    <(double, EdgeInsets, EdgeInsets)>[
      (
        320,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        390,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        599,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        600,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        700,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        834,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1000,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1023,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1024,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1280,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
    ];

void main() {
  testWidgets('Payroll run — declared page gutter across ten widths', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on — a first-failure loop
    // would die on 600 and never reach 700 or 1000, the two widths that tell
    // the contract's 600/1024 edges apart from the old 900 one.
    final problems = <String>[];

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _load(t);
      _expectLoaded(t, width);

      final header = t
          .widget<Padding>(find.byKey(processPayrollHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t.widget<Padding>(find.byKey(processPayrollBodyKey)).padding;
      if (body != bodyInset) {
        problems.add('body @ ${width.toInt()}: $body != $bodyInset');
      }

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }

    expect(
      problems,
      isEmpty,
      reason:
          'page gutter must be 16/16/16/12 + 16/0/16/16 below 600 and '
          '28/24/28/16 + 28/0/28/24 from 600 up, on all ten widths',
    );
  });

  testWidgets('Payroll run — the gutter the user sees, both edges', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _load(t);
      _expectLoaded(t, width);

      // Both blocks must span the rectangle AppShell gives the page. If the
      // shared frame's own inset is switched back on they are inset twice, and
      // this is where it shows — at both edges.
      expectReachesRightEdge(t, processPayrollHeaderKey, width);
      expectReachesRightEdge(t, processPayrollBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll run — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _load(t);
      _expectLoaded(t, width);

      final headerRect = t.getRect(find.byKey(processPayrollHeaderKey));
      final bodyRect = t.getRect(find.byKey(processPayrollBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // The body opens directly on the selector card. The gap above it belongs
      // to the header block, so a lead-in spacer here would double the gap and
      // no other assertion in this file would notice.
      expect(
        t.getRect(find.byKey(processPayrollControlsKey)).top,
        bodyRect.top,
        reason: 'lead-in spacer above the selector card at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll run — the content starts one gutter in', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _load(t);
      _expectLoaded(t, width);

      final headerRect = t.getRect(find.byKey(processPayrollHeaderKey));
      final bodyRect = t.getRect(find.byKey(processPayrollBodyKey));

      // The leading icon badge is the first thing drawn in the title row, so
      // its left edge is where the user perceives the header's gutter.
      expect(
        t.getRect(find.byType(AppNavIconBadge)).left,
        headerRect.left + headerInset.left,
        reason: 'title badge left at ${width.toInt()}px',
      );

      // The first card the user sees, on both sides — a right-only or
      // left-only inset inside the block is invisible to the block's own
      // rectangle.
      final card = t.getRect(find.byKey(processPayrollControlsKey));
      expect(
        card.left,
        bodyRect.left + bodyInset.left,
        reason: 'selector card left at ${width.toInt()}px',
      );
      expect(
        card.right,
        bodyRect.right - bodyInset.right,
        reason: 'selector card right at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  // A TEXT SNAPSHOT OF THE WHOLE SCREEN, at a phone width and a desktop one.
  //
  // Every assertion above pins ONE number, and each exists because a verifier
  // proved the previous set could not see a real change. A screen has hundreds
  // of numbers and an assertion has one. This pins all of them at once — every
  // visible string and every keyed block, with the rectangle it occupies — so a
  // spacer, a top pad, an alignment or a content shift shows up as a readable
  // line in a diff instead of slipping through green.
  for (final double width in const <double>[390, 1280]) {
    testWidgets('Payroll run — layout digest at ${width.toInt()}px', (t) async {
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _load(t);

      // The digest of a spinner would be a perfectly stable file.
      _expectLoaded(t, width);

      expectLayoutDigest(t, 'process-payroll-${width.toInt()}');
      expect(t.takeException(), isNull);
    });
  }
}
