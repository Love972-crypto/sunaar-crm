import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/leave_request.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/leave_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/leave_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// `D-401` — LeaveDetailPage (`/app/leave/:id`) adopts the W4 workforce body:
// 28 across and 24 down on BOTH wide bands, 16/16 on a phone, with the block's
// bottom carrying the body's section gap (16 / 12).
//
// Frames: Leave request detail `90:521`, DARK `93:1870`, plus the REJECTED
// pair `554:16840` / `554:16898` — all at 390. This screen is PHONE-ONLY in
// Figma, so the mobile row is the frame-backed one; the wide rows are the
// wave's convention (the route really is rendered on a desktop window inside
// the nav shell, so it has to sit at the same gutter as every other adopted
// screen).
//
// The widths below are not decorative. The page used to spend a FLAT
// `EdgeInsets.all(AppSpacing.lg)` — 16 on all four sides at every width — and
// the sibling screens in this family switch on `Responsive`, whose boundary is
// 900. The contract's edges are 600 and 1024, so **700 and 1000** are exactly
// where a 900-banded scheme and this contract disagree: at 700 a `Responsive`
// scheme gives a phone's inset and at 1000 a desktop's, where the contract
// asks for 28/24 on both. Drop 700 and 1000 and this test can no longer tell a
// 900-boundary regression from the real thing. 1023/1024 is not a padding edge
// here (tablet and desktop are both 28) but is kept as a layout-mode edge.
//
// This file is page-dedicated ON PURPOSE. `test/leave_render_test.dart` covers
// four leave screens at once and is being edited by other agents in the same
// wave; extending it would have put this wave's band group in a file none of
// us owns.
class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeLeaveApi extends LeaveApi {
  _FakeLeaveApi(this.detail) : super(_DummyClient());

  final LeaveRequest detail;

  @override
  Future<LeaveRequest> requestById(String id) async => detail;
}

LeaveRequest _req() => LeaveRequest.fromJson({
  'id': 'lr-1',
  'user_id': 'emp',
  'leave_type_id': 'lt-CL',
  'leave_type_key': 'CL',
  'leave_type_name': 'Casual Leave',
  'status': 'pending',
  'total_days': '1',
  'from_date': '2026-06-12',
  'to_date': '2026-06-12',
  'is_half_day': false,
  'reason': 'Family function at home',
  'rejected_reason': null,
  'employee_name': 'An Employee',
  'employee_code': 'E001',
  'branch_name': 'Mohali',
  'department_name': null,
  'designation_name': null,
  'created_at': '2026-06-10T10:00:00Z',
});

Widget _host() {
  final appState = AppState();
  // currentUser WITHOUT tokens → isAuthenticated false → NotificationsController
  // never arms its 45s poll, so the long pump loop below leaves no pending
  // timer. The id is NOT the request's `user_id`, so the viewer is an APPROVER
  // and the pending row renders its Approve/Reject block.
  appState.updateCurrentUser(
    const AppUser(id: 'mgr', tenantId: 't1', role: 'admin', name: 'Boss'),
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<LeaveApi>.value(value: _FakeLeaveApi(_req())),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, appState),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      home: const HrmsClayScope(child: LeaveDetailPage(id: 'lr-1')),
    ),
  );
}

void main() {
  group('D-401 Leave detail pads the W4 workforce body, not a flat 16', () {
    for (final band in const <({double width, EdgeInsets expected})>[
      (width: 320, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 390, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 599, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 600, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 700, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 834, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1000, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1023, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1024, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1280, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    ]) {
      final double width = band.width;
      final EdgeInsets expected = band.expected;

      testWidgets('page gutter pads $expected at ${width.toInt()}w', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host());
        // The shell runs an entrance animation and the page opens on
        // BrandLoadingView; one short pump leaves both unfinished.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner (or on the 404 empty state)
        // throws nothing and carries no keyed Padding, so prove the LOADED
        // screen is on stage at THIS width before reading any geometry. The
        // employee name and the Days row only exist once the fake
        // `requestById()` future has landed and been laid out, and the
        // Approve/Reject pair only renders for an approver on a pending row.
        expect(
          find.descendant(
            of: find.byKey(leaveDetailGutterKey),
            matching: find.text('An Employee'),
          ),
          findsOneWidget,
          reason: 'the keyed page gutter is not on stage at ${width.toInt()}w',
        );
        expect(
          find.text('1 day'),
          findsOneWidget,
          reason: 'the Days row never loaded at ${width.toInt()}w',
        );
        expect(
          find.text('Family function at home'),
          findsOneWidget,
          reason: 'the Reason row never loaded at ${width.toInt()}w',
        );
        expect(
          find.text('Approve'),
          findsOneWidget,
          reason: 'the approver action block is missing at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(leaveDetailGutterKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the flat AppSpacing.lg this replaced never moved at all, and a '
              'Responsive-banded regression turns over at 900, not at 600/1024 '
              '— so both show up at 700 and 1000 first.',
        );

        // This page has exactly ONE body block, so nothing follows the keyed
        // gutter for its section gap to separate. The scroll view carries the
        // remainder (`workforcePadY - workforceGap`) so the card still closes
        // at the body's own bottom pad — 16 on a phone, 24 wide — which is what
        // the flat inset used to give. Without it the contract would quietly
        // shave 4/8px off the bottom of every leave request.
        expect(
          tester
              .widget<ListView>(
                find.ancestor(
                  of: find.byKey(leaveDetailGutterKey),
                  matching: find.byType(ListView),
                ),
              )
              .padding,
          EdgeInsets.only(bottom: expected.top - expected.bottom),
          reason:
              'the scroll must close the block at the body bottom pad at '
              '${width.toInt()}w',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
