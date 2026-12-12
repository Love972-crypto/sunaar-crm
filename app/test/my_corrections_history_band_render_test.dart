import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/correction.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/my_corrections_history_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// `D-401` — MyCorrectionsHistoryPage (`/app/attendance/corrections`) adopts the
// W4 workforce body: 28 across and 24 down on BOTH wide bands, 16/16 on a
// phone, with the header's bottom carrying the body's section gap (16 / 12).
//
// Frames: My corrections `90:320` and its DARK twin `93:1730`, both at 390.
// This screen is PHONE-ONLY in Figma, so the mobile row is the frame-backed
// one; the wide rows are the wave's convention (the route really is rendered
// on a desktop window inside the nav shell, so it has to sit at the same
// gutter as every other adopted screen).
//
// The widths below are not decorative. The page used to spend a FLAT
// `EdgeInsets.all(AppSpacing.lg)` — 16 on all four sides at every width — and
// the sibling screens in this family switch on `Responsive`, whose boundary is
// 900. The contract's edges are 600 and 1024, so 700 and 1000 are exactly
// where a 900-banded scheme and this contract disagree: at 700 a `Responsive`
// scheme gives a phone's inset and at 1000 a desktop's, where the contract
// asks for 28/24 on both. Drop 700 and 1000 and this test can no longer tell
// a 900-boundary regression from the real thing.
//
// This file is page-dedicated ON PURPOSE. `test/corrections_render_test.dart`
// covers three correction screens at once and is being edited by other agents
// in the same wave; extending it would have put this wave's band group in a
// file none of us owns.
class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi(this.mine) : super(_DummyClient());

  final MyCorrections mine;

  @override
  Future<MyCorrections> myCorrections() async => mine;
}

Correction _corr() => Correction.fromJson({
  'id': 'c-1',
  'attendance_record_id': '42',
  'branch_id': 'br-1',
  'final_status': 'branch_rejected',
  'reason': 'Left at 6, system logged 5',
  'attendance_date': '2026-06-01',
  'current_punch_out_at': '2026-06-01T11:30:00Z',
  'requested_punch_out_at': '2026-06-01T12:30:00Z',
  'created_at': '2026-06-02T10:00:00Z',
  'branch_admin_note': 'wrong time, fix it',
  'employee_code': 'E001',
  'branch_name': 'Mohali',
  'pattern_week_count': 0,
});

Widget _host() {
  final appState = AppState();
  // currentUser WITHOUT tokens → isAuthenticated false → NotificationsController
  // never arms its 45s poll, so the long pump loop below leaves no pending timer.
  appState.updateCurrentUser(
    const AppUser(id: 'me', tenantId: 't1', role: 'user', name: 'Boss'),
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<AttendanceApi>.value(
        value: _FakeAttendanceApi(
          MyCorrections(
            corrections: [_corr()],
            cap: const CorrectionCap(used: 1, max: 5),
          ),
        ),
      ),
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
      home: const MyCorrectionsHistoryPage(),
    ),
  );
}

void main() {
  group('D-401 My corrections pads the W4 workforce body, not a flat 16', () {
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

      testWidgets('header pads $expected at ${width.toInt()}w', (tester) async {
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

        // Non-vacuity: a page still on its spinner throws nothing and carries no
        // keyed Padding, so prove the LOADED screen is on stage at THIS width
        // before reading any geometry. The title is pinned to the keyed header;
        // the cap line and the request's reason only exist once the fake
        // `myCorrections()` future has landed and been laid out.
        expect(
          find.descendant(
            of: find.byKey(myCorrectionsHistoryHeaderKey),
            matching: find.text('My correction requests'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        expect(
          find.text('1 of 5 used this month'),
          findsOneWidget,
          reason: 'the monthly cap card never loaded at ${width.toInt()}w',
        );
        expect(
          find.textContaining('Left at 6, system logged 5'),
          findsOneWidget,
          reason: 'no correction row rendered at ${width.toInt()}w',
        );

        expect(
          tester
              .widget<Padding>(find.byKey(myCorrectionsHistoryHeaderKey))
              .padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the flat AppSpacing.lg this replaced never moved at all, and a '
              'Responsive-banded regression turns over at 900, not at 600/1024 '
              '— so both show up at 700 and 1000 first.',
        );

        // The contract's promise is that the header and the list body sit at
        // the SAME x. The body spends no top pad (the header already did) and
        // closes the block with the body's own bottom pad.
        expect(
          tester
              .widget<Padding>(find.byKey(myCorrectionsHistoryBodyKey))
              .padding,
          EdgeInsets.fromLTRB(expected.left, 0, expected.right, expected.top),
          reason:
              'the cap card + request list must share the header gutter at '
              '${width.toInt()}w',
        );
        expect(tester.takeException(), isNull);
      });
    }
  });
}
