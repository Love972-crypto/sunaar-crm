import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/leave_approval_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

import 'support/hrms_visual_golden.dart';
import 'support/rendered_gutter.dart';

/// `/app/leave/queue` — the W4 workforce body contract (`D-401`).
///
/// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
/// `Responsive` (edge 900). 700 and 1000 are in the width list precisely because
/// they are the two widths where the two schemes disagree: the old code gave 700
/// a phone's inset and 1000 a desktop's.
///
/// Figma Leave approvals Desktop `92:413`, Tablet `93:709` (Content `93:726`),
/// Mobile `96:1545`.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

LeaveRequest _req({
  String id = 'lr-1',
  String userId = 'employee',
  String employeeName = 'Boundary Approver Row',
}) => LeaveRequest.fromJson({
  'id': id,
  'user_id': userId,
  'leave_type_id': 'lt-CL',
  'leave_type_key': 'CL',
  'leave_type_name': 'Casual Leave',
  'status': 'pending',
  'total_days': '1',
  'from_date': '2026-06-12',
  'to_date': '2026-06-12',
  'is_half_day': false,
  'employee_name': employeeName,
  'employee_code': 'E-001',
  'branch_name': 'Head Office',
  'department_name': 'Operations',
  'designation_name': 'Executive',
  'created_at': '2026-06-10T10:00:00Z',
});

class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi({this.rows = const []}) : super(_DummyClient());

  final List<LeaveRequest> rows;

  @override
  Future<PagedResult<LeaveRequest>> queue({
    required int page,
    required int limit,
    String? status,
    bool terminalOnly = false,
    String? branchId,
    String? departmentId,
    String? designationId,
    String? from,
    String? to,
    String? leaveTypeId,
    bool? isHalfDay,
    String? search,
    String? empCode,
    String? name,
  }) async {
    final scoped = rows.where((r) {
      if (status != null && r.status != status) return false;
      if (terminalOnly && !r.isTerminal) return false;
      return true;
    }).toList();
    return PagedResult<LeaveRequest>(scoped, scoped.length);
  }

  @override
  Future<LeaveRequestFilterOptions> approvalFilterOptions({
    String? status,
    bool terminalOnly = false,
    bool excludeSelf = true,
    String? from,
    String? to,
  }) async => LeaveRequestFilterOptions(
    branches: const {'branch-head-office': 'Head Office'},
    departments: const {'department-operations': 'Operations'},
    designations: const {'designation-executive': 'Executive'},
    leaveTypes: const {'lt-CL': 'Casual Leave'},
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
  }) async => const BranchPage(items: [], page: 1, limit: 100, total: 0);
}

Widget _wrap(LeaveApi api) {
  final state = AppState()
    ..setSession(
      user: AppUser(id: 'mgr', tenantId: 't1', role: 'admin', name: 'Boss'),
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
      Provider<LeaveApi>.value(value: api),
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
      home: const HrmsClayScope(child: LeaveApprovalPage()),
    ),
  );
}

void main() {
  setUpAll(loadHrmsVisualFonts);

  // Tablet and desktop are deliberately IDENTICAL here (28/24/28/16); the band
  // edge that moves is 599 -> 600. 700 and 1000 are the disagreement widths
  // against the old `Responsive`-banded (900) scheme.
  const expectedHeaderPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 360, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  // gutterX per band, padY at the bottom — fromLTRB(gutterX, 0, gutterX, padY).
  // Below 1024 the queue body is a card list; at/above it, the table shell. Both
  // must carry the SAME page gutter as the header above them.
  const expectedBodyPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 360, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
  ];

  /// One pump per width, with the loaded-page assertions every band shares.
  /// Each width is its OWN test so a regression names every width it breaks,
  /// not just the first one the loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(_FakeLeaveApi(rows: [_req()])));
    // Entrance animations leave pending timers that fail at teardown.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: a screen stuck on its spinner throws nothing, so prove the
    // LOADED page is on screen before measuring any geometry.
    expect(
      find.text('Leave requests'),
      findsOneWidget,
      reason: 'page header missing at ${width}px',
    );
    expect(
      find.text('Boundary Approver Row'),
      findsOneWidget,
      reason: 'queue row missing at ${width}px — page not loaded',
    );
  }

  group('LeaveApprovalPage — W4 workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(leaveApprovalHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('LeaveApprovalPage — W4 workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // The `.padding` assertions below prove only that the contract getter was
        // called. This proves nothing ABOVE the body block is adding a second
        // gutter — without it, dropping `horizontalPadding: 0` renders 16+16 on a
        // phone and passes. The pending tab is the default, so the keyed body is
        // the pending table (desktop) or the pending card list (compact).
        expectReachesRightEdge(
          tester,
          entry.width >= 1024
              ? const ValueKey<String>('leave-pending-table')
              : const ValueKey<String>('leave-pending'),
          entry.width,
        );

        if (entry.width >= 1024) {
          expect(
            tester
                .widget<AppPagedDataTable<LeaveRequest>>(
                  find.byType(AppPagedDataTable<LeaveRequest>),
                )
                .padding,
            entry.padding,
            reason: 'table shell gutter at ${entry.width}px',
          );
        } else {
          expect(
            tester
                .widget<PagedListView<LeaveRequest>>(
                  find.byType(PagedListView<LeaveRequest>),
                )
                .padding,
            entry.padding,
            reason: 'list gutter at ${entry.width}px',
          );
        }

        expect(tester.takeException(), isNull);
      });
    }
  });
}
