import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/correction.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/correction_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/attendance_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/hrms_visual_golden.dart';

// W4 workforce body contract — `/app/attendance/corrections/:id`
// (Correction request).
//
// The only frames for this screen are Correction request `503:2412` and its
// DARK twin `503:2530`, both at 390, so the MOBILE row is the frame-backed
// one: `body` holds a single `requests` block at x=16, y=16 — gutter 16,
// top pad 16. Above 600 the `workforce*` getters give the wave's 28/24/16,
// convention-backed rather than frame-backed, because the route really does
// render in a desktop window inside the nav shell.
//
// The point of the width list is the BANDING, not the numbers: the page-level
// inset is banded by `anvBandFor` (320–599 / 600–1023 / 1024+), NOT by
// `Responsive`, whose single switch is 900. 599 → 600 is the edge that moves;
// 700 and 1000 are the decisive pair, because those are the two widths where a
// 900-banded scheme gives the opposite answer to the contract. 1023/1024 is not
// a padding edge here (tablet and desktop both pad 28) but is kept as a
// layout-mode edge.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAttendanceApi extends AttendanceApi {
  _FakeAttendanceApi(this.detail) : super(_DummyClient());

  final Correction detail;

  @override
  Future<Correction> correctionById(String id) async => detail;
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

Correction _correction() => Correction.fromJson({
  'id': 'c-1',
  'attendance_record_id': '42',
  'branch_id': 'br-1',
  'final_status': 'pending',
  'reason': 'Left at 6, the terminal logged 5',
  'reason_category': 'forgot_punch_out',
  'attendance_date': '2026-08-14',
  'current_punch_in_at': '2026-08-14T03:56:00Z',
  'current_punch_out_at': '2026-08-14T11:30:00Z',
  'requested_punch_in_at': '2026-08-14T03:56:00Z',
  'requested_punch_out_at': '2026-08-14T13:00:00Z',
  'created_at': '2026-08-14T14:00:00Z',
  'employee_name': 'Ravi Kumar',
  'employee_code': 'E001',
  'branch_name': 'Mohali',
  'department_name': 'Sales',
  'designation_name': 'Executive',
  'pattern_week_count': 0,
});

void main() {
  setUpAll(loadHrmsVisualFonts);

  Widget host() {
    final state = AppState();
    state.setSession(
      user: const AppUser(id: 'me', tenantId: 't1', role: 'user', name: 'Ravi'),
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
        Provider<AttendanceApi>.value(value: _FakeAttendanceApi(_correction())),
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
        home: const CorrectionDetailPage(id: 'c-1'),
      ),
    );
  }

  const cases = <({double width, EdgeInsets gutter})>[
    (width: 320, gutter: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 390, gutter: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 599, gutter: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 600, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 700, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 834, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1000, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1023, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1024, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1280, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  group('CorrectionDetailPage adopts the W4 workforce body contract', () {
    for (final c in cases) {
      final w = c.width;
      testWidgets('page gutter @ ${w.toInt()}px', (tester) async {
        tester.view.physicalSize = Size(w, 900);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(host());
        // BrandLoadingView animates forever — pump timed frames, never
        // pumpAndSettle.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: a page still on its spinner throws nothing and carries no
        // keyed block, so prove the LOADED correction is on screen first.
        expect(
          find.text('Ravi Kumar'),
          findsOneWidget,
          reason: 'correction never loaded @ ${w.toInt()}px',
        );
        expect(
          find.text('Recorded now'),
          findsOneWidget,
          reason: 'correction detail rows absent @ ${w.toInt()}px',
        );

        expect(
          tester.widget<Padding>(find.byKey(correctionDetailGutterKey)).padding,
          c.gutter,
          reason: 'page gutter wrong @ ${w.toInt()}px',
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'CorrectionDetailPage overflowed @ ${w.toInt()}px',
        );
      });
    }
  });
}
