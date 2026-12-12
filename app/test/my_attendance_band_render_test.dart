import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/models/correction.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/my_attendance_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// `D-401` — MyAttendancePage (`/app/attendance/history`) adopts the W4
// workforce body: 28 across and 24 down on BOTH wide bands, 16/16 on a phone,
// with the block's bottom carrying the body's section gap (16 / 12).
//
// Frames: My attendance `90:138` and DARK `93:1563`, both at 390 — the only
// frames this screen has. The mobile row is therefore the frame-backed one;
// the wide rows are the wave's convention (28 / 24 / 16), which is what the
// route needs because it really does render inside the desktop nav shell.
//
// The widths below are not decorative. This page used to take the shared
// [AttendanceHistoryView]'s default `EdgeInsets.all(AppSpacing.lg)` — a flat
// 16 on every window — and the neighbouring attendance surfaces band on
// `Responsive` (`AttendanceContent`'s `isCompact ? 16 : 24`), which turns over
// at 900. The contract's edges are 600 and 1024, so the two schemes only
// disagree between them: at 700 the old scheme gives a phone's inset and at
// 1000 a desktop's, where the contract asks for 28/24 on both. Drop 700 and
// 1000 and this test can no longer tell the schemes apart.
//
// Lives in its own file rather than in `attendance_views_render_test.dart`:
// that file is shared by several attendance surfaces and other agents are
// editing it in the same wave.
class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi(this.month) : super(_DummyClient());

  final AttendanceMonth month;

  @override
  Future<AttendanceMonth> myMonth(String m) async => month;

  @override
  Future<MyCorrections> myCorrections() async =>
      const MyCorrections(corrections: [], cap: CorrectionCap(used: 0, max: 5));
}

void main() {
  final now = DateTime.now();
  String d(int day) =>
      '${now.year}-${now.month.toString().padLeft(2, '0')}-'
      '${day.toString().padLeft(2, '0')}';

  final month = AttendanceMonth(
    month: '${now.year}-${now.month.toString().padLeft(2, '0')}',
    records: [
      AttendanceRecord(date: d(3), status: 'present'),
      AttendanceRecord(
        date: d(4),
        status: 'late_fined',
        lateFineAmount: '100.00',
      ),
    ],
    summary: const AttendanceSummary(
      presentDays: 1,
      lateDays: 1,
      halfDays: 0,
      recordedDays: 2,
      totalFine: '100.00',
    ),
  );

  Widget host() {
    final state = AppState();
    // No tokens → isAuthenticated false → the notifications poll never arms a
    // timer the 8-frame pump would leave pending at teardown.
    state.updateCurrentUser(
      const AppUser(id: 'me', tenantId: 't1', role: 'user', name: 'Worker'),
    );
    final notifApi = NotificationApi(_DummyClient());
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: state),
        Provider<AttendanceApi>.value(value: _FakeAttendanceApi(month)),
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
        // `home:` (not a pushed route) on purpose — the page folds itself back
        // with `Navigator.pop` at ≥1000 when it CAN pop, which would take the
        // four widest rows off stage before they could be measured.
        home: const MyAttendancePage(),
      ),
    );
  }

  group('D-401 My attendance pads the W4 workforce body, not the nav switch', () {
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

      testWidgets('body pads $expected at ${width.toInt()}w', (tester) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(host());
        // The shell runs an entrance animation and the month fetch resolves on
        // a microtask; one short pump leaves a pending timer that the binding
        // reports as a teardown failure.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner throws nothing and pads
        // nothing, so prove the LOADED month is on stage at THIS width before
        // reading any geometry. Both markers come from the fetched month: the
        // summary card's heading and a calendar cell for a recorded day.
        expect(
          find.descendant(
            of: find.byKey(myAttendanceBodyKey),
            matching: find.text('This month'),
          ),
          findsOneWidget,
          reason:
              'the loaded month summary is not on stage at '
              '${width.toInt()}w',
        );
        expect(
          find.byKey(ValueKey('attendance-day-${d(4)}')),
          findsOneWidget,
          reason: 'no calendar day rendered at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(myAttendanceBodyKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w; '
              'the old flat EdgeInsets.all(16) and the attendance module\'s '
              'isCompact ? 16 : 24 both turn over at 900, not at 600/1024, so '
              'a revert shows up at 700 and 1000 first.',
        );

        // The gutter must be applied exactly ONCE. The shared history view's
        // own ListView padding is zeroed here so the page-level inset is not
        // silently doubled by the widget's `EdgeInsets.all(16)` default.
        expect(
          tester
              .widget<ListView>(
                find.descendant(
                  of: find.byKey(myAttendanceBodyKey),
                  matching: find.byType(ListView),
                ),
              )
              .padding,
          EdgeInsets.zero,
          reason:
              'the scroll view must not add a second gutter at '
              '${width.toInt()}w',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
