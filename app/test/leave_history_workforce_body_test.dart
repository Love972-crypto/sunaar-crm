import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/rendered_gutter.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/responsive.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_balance.dart';
import 'package:anvatrix_crm/models/leave_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/leave_history_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// W4 workforce body contract (`D-401`) for /app/leave/history — My leave
// `90:440`, DARK `93:1813`, both at 390.
//
//   320 / 390 / 599                             -> fromLTRB(16, 16, 16, 12)
//   600 / 700 / 834 / 1000 / 1023 / 1024 / 1280 -> fromLTRB(28, 24, 28, 16)
//
// This screen is PHONE-ONLY in Figma: only the 390 frames exist, so only the
// mobile row is frame-backed. The wide rows are the wave's convention (28/24/16)
// because the route really does render in a desktop window inside the nav shell.
// The `workforce*` getters serve it rather than a second set — the Today
// family's independently-measured body (pad 16, gap 12) came out identical to
// the workforce family's mobile row.
//
// Tablet and desktop are DELIBERATELY identical, so the only padding edge that
// moves is 599 -> 600. 700 and 1000 are the load-bearing widths: the page used
// to read `AppSpacing.lg` on the compact path and `AttendanceContent`'s app-wide
// `isCompact ? 16 : 24` on the wide one, both banded on 900 — at 700 that gave a
// phone's inset and at 1000 a desktop's, neither matching a contract whose edges
// are 600 and 1024. Drop either width and this test can no longer tell the two
// schemes apart.
//
// Harness mirrors leave_render_test 1:1 (that file already fakes this page's
// LeaveApi / BranchApi): timed pumps at dpr 1.0, NEVER pumpAndSettle —
// BrandLoadingView carries a repeating animation that never settles.
//
// Its own file, not an extension of the shared leave_render_test.dart: that file
// covers four leave pages at once and other agents are editing its siblings in
// the same wave.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

LeaveRequest _req({
  String id = 'lr-1',
  String typeKey = 'CL',
  String typeName = 'Casual Leave',
  String status = 'pending',
}) => LeaveRequest.fromJson({
  'id': id,
  'user_id': 'me',
  'leave_type_id': 'lt-$typeKey',
  'leave_type_key': typeKey,
  'leave_type_name': typeName,
  'status': status,
  'total_days': '1',
  'from_date': '2026-06-12',
  'to_date': '2026-06-12',
  'is_half_day': false,
  'reason': 'Family function',
  'created_at': '2026-06-10T10:00:00Z',
});

LeaveBalance _bal({
  String key = 'CL',
  String name = 'Casual Leave',
  double available = 12,
}) => LeaveBalance.fromJson({
  'leave_type_id': 'lt-$key',
  'key': key,
  'name': name,
  'accrual_pattern': 'annual',
  'gender_restriction': null,
  'default_annual_quota': '12',
  'accrued': '12',
  'used': '0',
  'available': available.toString(),
});

class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi({this.mine = const [], this.balances = const []})
    : super(_DummyClient());

  final List<LeaveRequest> mine;
  final List<LeaveBalance> balances;

  @override
  Future<List<LeaveBalance>> balance() async => balances;

  @override
  Future<Map<String, String>> requestFilterOptions({
    String? from,
    String? to,
  }) async => {
    for (final balance in balances) balance.leaveTypeId: balance.name,
  };

  @override
  Future<PagedResult<LeaveRequest>> myRequestsPage({
    required int page,
    required int limit,
    String? status,
    String? branchId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
  }) async => PagedResult<LeaveRequest>(mine, mine.length);
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());

  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async => const BranchPage(items: [], page: 1, limit: 100, total: 0);
}

Widget _wrap() {
  final state = AppState();
  state.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'user', name: 'Asha'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<LeaveApi>.value(
        value: _FakeLeaveApi(
          mine: [
            _req(id: 'lr-1'),
            _req(id: 'lr-2', typeKey: 'EL', typeName: 'Earned Leave'),
          ],
          balances: [
            _bal(),
            _bal(key: 'EL', name: 'Earned Leave'),
          ],
        ),
      ),
      Provider<BranchApi>.value(value: _FakeBranchApi()),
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
      home: const HrmsClayScope(child: LeaveHistoryPage()),
    ),
  );
}

const EdgeInsets _phone = EdgeInsets.fromLTRB(16, 16, 16, 12);
const EdgeInsets _wide = EdgeInsets.fromLTRB(28, 24, 28, 16);

/// The reading-width cap the compact branch centres its header inside
/// (`BoxConstraints(maxWidth: 720)` in `_compactHistory`). Mirrored here so the
/// rendered-gutter probe below is only asked at widths where the keyed block is
/// genuinely uncapped and its right edge is therefore a readable signal.
const double _compactCap = 720;

// A list, not a map: a const Map with double keys is a compile error
// ("does not have a primitive equality").
const List<(double, EdgeInsets)> _expected = <(double, EdgeInsets)>[
  (320, _phone),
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
  group('leave history — W4 workforce body band', () {
    for (final (double width, EdgeInsets want) in _expected) {
      testWidgets('${width.toInt()}px pads $want', (tester) async {
        tester.view.physicalSize = Size(width, 1400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrap());
        // Timed pumps, never pumpAndSettle: BrandLoadingView's animation repeats
        // forever and the entrance animations leave timers that fail teardown.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a screen stuck on its spinner throws nothing, so prove
        // the LOADED page is on screen before measuring any geometry. Below
        // 1024 'Casual Leave' is a request card's title; at/above it the same
        // string is the first table cell of row one.
        expect(
          find.text('Casual Leave'),
          findsWidgets,
          reason: 'page must be loaded (not the spinner) at ${width}px',
        );
        expect(
          find.text('Your balances'),
          findsOneWidget,
          reason: 'balance strip must be loaded at ${width}px',
        );

        // The `.padding` assertion below proves the contract getter was CALLED.
        // It cannot see an ANCESTOR adding a second gutter. At and above
        // `Responsive.dataTable` this page takes the `_desktopHistory` branch,
        // where the keyed header sits inside `AttendanceContent` — whose inset
        // defaults to the app-wide `isCompact ? 16 : 24` banded on 900, the very
        // scheme `D-401` replaced, and which the page switches off with
        // `horizontalPadding: 0`. Drop that one argument and the header renders
        // at 28 + 24 = 52 while `.padding` still reads a clean 28: green, and
        // wrong. `AttendanceContent`'s `maxWidth` is `kAttendanceMaxWidth`
        // (infinity), so on that branch the block really does reach the window
        // edge and any shortfall is an ancestor's doing.
        //
        // Below 1024 the compact branch centres the same header inside its own
        // deliberate 720 reading cap (and the nav rail claims 72px from 900), so
        // the block legitimately stops short of the edge once the cap binds —
        // the shape `expectReachesRightEdge` is documented to fail. The probe is
        // therefore asked only where the block is uncapped: at or under 720, and
        // on the data-table branch. Nothing is lost by the gap, because
        // `AttendanceContent` does not wrap this page at all below 1024.
        if (width <= _compactCap || width >= Responsive.dataTable) {
          expectReachesRightEdge(tester, leaveHistoryHeaderKey, width);
        }
        expect(
          tester.widget<Padding>(find.byKey(leaveHistoryHeaderKey)).padding,
          want,
          reason: 'header gutter at ${width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
