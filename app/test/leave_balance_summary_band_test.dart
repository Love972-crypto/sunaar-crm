import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/leave_balance_summary_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// W4 workforce body contract (`D-401`) for /app/leave/balance-summary —
// Leave balances Desktop `92:535`, Tablet `93:839`; the mobile row is the house
// phone body the wave-mates carry.
//
//   320 / 360 / 390 / 599  -> fromLTRB(16, 16, 16, 12)
//   600 / 700 / 834 / 1000 / 1023 / 1024 / 1280 -> fromLTRB(28, 24, 28, 16)
//
// Tablet and desktop are DELIBERATELY identical (28 across, not the 20 the W3
// call screens use), so the only edge that moves is 599 -> 600. 700 and 1000 are
// the load-bearing widths: the page used to inherit `AttendanceContent`'s
// app-wide `isCompact ? 16 : 24`, whose edge is 900 — at 700 that gave a phone's
// inset and at 1000 a desktop's, both wrong against a contract banded on
// 600 / 1024. Drop either width and this test can no longer tell the two
// schemes apart.
//
// Harness mirrors day65_render_test 1:1 (that file already fakes this page's
// LeaveApi / BranchApi): timed pumps at dpr 1.0, NEVER pumpAndSettle —
// BrandLoadingView carries a repeating animation that never settles.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi(this.summary) : super(_DummyClient());

  final LeaveBalanceSummary summary;

  @override
  Future<LeaveBalanceSummary> balanceSummary({
    String? branchId,
    String? fyStart,
  }) async => summary;
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(this._branches) : super(_DummyClient());
  final List<Branch> _branches;

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => BranchPage(
    items: _branches,
    page: 1,
    limit: limit,
    total: _branches.length,
  );
}

LeaveBalanceRow _row({
  required String userId,
  required String name,
  required String typeKey,
  required String typeName,
  double accrued = 12,
  double used = 2,
  double available = 10,
  double pending = 1,
}) => LeaveBalanceRow(
  userId: userId,
  employeeName: name,
  employeeCode: 'EMP-$userId',
  branchName: 'HQ Bengaluru',
  leaveTypeKey: typeKey,
  leaveTypeName: typeName,
  accrualPattern: typeKey == 'EL' ? 'monthly' : 'annual',
  accrued: accrued,
  used: used,
  available: available,
  pendingDays: pending,
  isPaid: true,
);

final LeaveBalanceSummary _summary = LeaveBalanceSummary(
  fyStart: '2026-04-01',
  rows: [
    _row(
      userId: 'u1',
      name: 'Asha Rao',
      typeKey: 'CL',
      typeName: 'Casual Leave',
    ),
    _row(
      userId: 'u1',
      name: 'Asha Rao',
      typeKey: 'EL',
      typeName: 'Earned Leave',
    ),
    _row(
      userId: 'u2',
      name: 'Vikram Singh',
      typeKey: 'CL',
      typeName: 'Casual Leave',
    ),
    _row(
      userId: 'u2',
      name: 'Vikram Singh',
      typeKey: 'EL',
      typeName: 'Earned Leave',
    ),
  ],
);

Widget _wrap() {
  final state = AppState();
  state.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Boss'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<LeaveApi>.value(value: _FakeLeaveApi(_summary)),
      Provider<BranchApi>.value(
        value: _FakeBranchApi(const [Branch(id: 'b1', name: 'HQ Bengaluru')]),
      ),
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
      themeMode: ThemeMode.light,
      home: const LeaveBalanceSummaryPage(),
    ),
  );
}

const EdgeInsets _phone = EdgeInsets.fromLTRB(16, 16, 16, 12);
const EdgeInsets _wide = EdgeInsets.fromLTRB(28, 24, 28, 16);

// A list, not a map: a const Map with double keys is a compile error
// ("does not have a primitive equality").
const List<(double, EdgeInsets)> _expected = <(double, EdgeInsets)>[
  (320, _phone),
  (360, _phone),
  (390, _phone),
  (599, _phone),
  (600, _wide),
  (700, _wide),
  (834, _wide),
  (1000, _wide),
  (1023, _wide),
  (1024, _wide),
  (1280, _wide),
];

void main() {
  group('leave balance summary — W4 workforce body band', () {
    for (final (double width, EdgeInsets want) in _expected) {
      testWidgets('${width.toInt()}px pads $want', (tester) async {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrap());
        // Timed pumps, never pumpAndSettle: the entrance animations leave
        // pending timers that fail at teardown otherwise.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a screen stuck on its spinner throws nothing, so prove
        // the LOADED report is on screen before measuring any geometry. Below
        // 1024 that is an employee card; at/above it the same name is a table
        // cell.
        expect(
          find.text('Asha Rao'),
          findsWidgets,
          reason: 'page must be loaded (not the spinner) at ${width}px',
        );

        // The `.padding` assertion below only proves the contract getter was
        // called. It cannot see an ANCESTOR gutter — `AttendanceContent`'s
        // app-wide `isCompact ? 16 : 24` — stacking a second inset on top. This
        // measures what the block actually RENDERS AS: `kAttendanceMaxWidth` is
        // `double.infinity`, so the keyed block must still reach the window's
        // right edge.
        expectReachesRightEdge(tester, leaveBalanceSummaryHeaderKey, width);

        expect(
          tester
              .widget<Padding>(find.byKey(leaveBalanceSummaryHeaderKey))
              .padding,
          want,
          reason: 'header gutter at ${width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
