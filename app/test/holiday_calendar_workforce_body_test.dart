import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/holiday_calendar_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/holiday_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

/// `/app/holidays` — the W4 workforce body contract (`D-401`).
///
/// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
/// `Responsive` (edge 900) and NOT by a `LayoutBuilder`'s own `maxWidth`. 700 and
/// 1000 are in the width list precisely because they are the widths where the
/// schemes disagree: the page used to band on the CONTENT width inside AppShell's
/// 72px desktop rail, so a 1000px window measured 928 and the edge moved with the
/// chrome.
///
/// Figma Year calendar Desktop `535:2579`, DARK `535:2779` — `Content` pads
/// 24/28 at gap 16.
///
/// A dedicated file on purpose: `test/day64_render_test.dart` is the shared
/// holiday/leave/attendance render suite and other agents may be editing it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeHolidayApi extends HolidayApi {
  _FakeHolidayApi({this.holidays = const []}) : super(_DummyClient());

  final List<Holiday> holidays;

  @override
  Future<List<Holiday>> list({String? branchId, int? year}) async => holidays;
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

Widget _wrap(HolidayApi api) {
  final state = AppState()
    ..setSession(
      user: AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Boss'),
      accessToken: 'tok',
      refreshToken: 'ref',
    );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<HolidayApi>.value(value: api),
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
      home: const HolidayCalendarPage(),
    ),
  );
}

void main() {
  final year = DateTime.now().year;

  // Tablet and desktop are deliberately IDENTICAL here (28/24/28/16); the band
  // edge that moves is 599 -> 600.
  const expectedHeaderPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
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

  // gutterX per band, padY at the bottom — the header above already spent the
  // body's top pad, so this block opens at 0.
  const expectedBodyPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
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

    await tester.pumpWidget(
      _wrap(
        _FakeHolidayApi(
          holidays: [
            Holiday(
              id: 'h1',
              branchId: null,
              date: '$year-08-15',
              name: 'Boundary Independence Day',
              type: 'gazetted',
              isPaid: true,
            ),
          ],
        ),
      ),
    );
    // Timed pumps — never pumpAndSettle; BrandLoadingView carries a repeating
    // animation and the entrance transitions leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: a screen stuck on its spinner throws nothing, so prove the
    // LOADED page is on screen before measuring any geometry. The title alone
    // is not enough — assert a row that only exists once the fetch resolved.
    expect(
      find.text('Holiday calendar'),
      findsOneWidget,
      reason: 'page header missing at ${width}px',
    );
    expect(
      find.text('Boundary Independence Day'),
      findsWidgets,
      reason: 'holiday row missing at ${width}px — page not loaded',
    );
    expect(
      find.text('Company holidays - 1'),
      findsOneWidget,
      reason: 'company list panel missing at ${width}px — page not loaded',
    );
  }

  group('HolidayCalendarPage — W4 workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(holidayCalendarHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('HolidayCalendarPage — W4 workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // The `.padding` assertion below proves only that the contract getter
        // was CALLED. `AttendanceContent` can add a second gutter above this
        // block that no such assertion can see, so measure the rendered right
        // edge first.
        expectReachesRightEdge(
          tester,
          holidayCalendarBodyKey,
          entry.width,
        );

        expect(
          tester.widget<Padding>(find.byKey(holidayCalendarBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('HolidayCalendarPage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body start at the same x at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(holidayCalendarHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(holidayCalendarBodyKey))
            .padding
            .resolve(TextDirection.ltr);

        expect(
          body.left,
          header.left,
          reason: 'left gutter at ${entry.width}px',
        );
        expect(
          body.right,
          header.right,
          reason: 'right gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
