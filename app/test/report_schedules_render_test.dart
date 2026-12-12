import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/report_schedules_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/report_schedule_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';

import 'support/rendered_gutter.dart';

// Day 177 — the Scheduled reports admin page: a list of schedules + a create/edit dialog with a
// recipients multi-select. Render tests use FAKE apis (no network).
//
// Second half of this file: `/app/reports/schedules` on the shared W4/W5/W6 body
// contract (`D-401`). The page-level gutter is banded by `anvBandFor` (edges 600
// and 1024), NOT by `Responsive` (edge 900). 700 and 1000 are in the width list
// precisely because that is where the two schemes disagree: the header used to
// take the app-wide compact header inset, which turns over at 900, so a 700px
// window was handed a phone's number and a 1000px window a desktop's — neither
// of them the contract's. The body's inset never moved at any width at all.
//
// Figma file 00 (`bIRI07j8SI8A8AOzCxHGfg`), Insight › Scheduled & shared reports
// — Desktop `105:915` / DARK `107:3939`, Tablet `107:2085`, Mobile `107:3044` /
// DARK `107:4519`.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeScheduleApi extends ReportScheduleApi {
  _FakeScheduleApi(this.items) : super(_DummyClient());
  final List<ReportSchedule> items;
  @override
  Future<List<ReportSchedule>> list() async => items;
}

class _FakeUserApi extends UserApi {
  _FakeUserApi(this.users) : super(_DummyClient());
  final List<ManagedUser> users;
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
  }) async =>
      UserPage(items: users, page: 1, limit: limit, total: users.length);
}

ManagedUser _user(String id, String name) => ManagedUser(
  id: id,
  name: name,
  role: 'user',
  isActive: true,
  isEmailVerified: true,
  isCrmUser: true,
);

ReportSchedule _sched(String id, String key, String cadence) => ReportSchedule(
  id: id,
  reportKey: key,
  cadence: cadence,
  recipientUserIds: const ['u1'],
  format: 'csv',
  isActive: true,
  nextRunAt: DateTime(2026, 7, 1, 9, 0),
  lastRunAt: null,
  lastStatus: null,
);

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(ReportScheduleApi api, UserApi userApi) {
  final state = _adminState();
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
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: ReportSchedulesPage(api: api, userApi: userApi),
    ),
  );
}

void _wide(WidgetTester tester) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(1400, 2000);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('renders schedules + the New schedule action', (tester) async {
    _wide(tester);
    final api = _FakeScheduleApi([
      _sched('s1', 'funnel', 'weekly'),
      _sched('s2', 'sla_breach', 'daily'),
    ]);
    await tester.pumpWidget(
      _host(
        api,
        _FakeUserApi([_user('u1', 'Asha Rao'), _user('u2', 'Bal Singh')]),
      ),
    );
    await _settle(tester);

    expect(find.text('New schedule'), findsOneWidget);
    expect(find.text('Funnel'), findsOneWidget); // schedule card report label
    expect(find.text('SLA breach'), findsOneWidget);
    expect(find.text('Weekly'), findsWidgets); // cadence pill
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty state when there are no schedules', (tester) async {
    _wide(tester);
    await tester.pumpWidget(
      _host(
        _FakeScheduleApi(const []),
        _FakeUserApi([_user('u1', 'Asha Rao')]),
      ),
    );
    await _settle(tester);

    expect(find.text('No scheduled reports'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'New schedule opens the editor dialog with the recipients picker',
    (tester) async {
      _wide(tester);
      await tester.pumpWidget(
        _host(
          _FakeScheduleApi(const []),
          _FakeUserApi([_user('u1', 'Asha Rao'), _user('u2', 'Bal Singh')]),
        ),
      );
      await _settle(tester);

      await tester.tap(find.text('New schedule').first);
      await tester.pumpAndSettle();

      expect(find.text('New scheduled report'), findsOneWidget); // dialog title
      expect(find.text('Create'), findsOneWidget); // save button
      expect(find.text('Asha Rao'), findsWidgets); // a recipient checkbox
      expect(tester.takeException(), isNull);
    },
  );

  for (final width in [320.0, 360.0]) {
    testWidgets(
      'schedule side sheet keeps Create above the keyboard at ${width.toInt()}px',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, 640);
        addTearDown(() {
          tester.view.resetViewInsets();
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(
          _host(
            _FakeScheduleApi(const []),
            _FakeUserApi([_user('u1', 'Asha Rao')]),
          ),
        );
        await _settle(tester);

        await tester.ensureVisible(find.text('New schedule').first);
        await tester.pump();
        await tester.tap(find.text('New schedule').first);
        await tester.pumpAndSettle();
        await tester.tap(find.byType(EditableText).last);
        tester.view.viewInsets = const FakeViewPadding(bottom: 260);
        tester.binding.handleMetricsChanged();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 220));

        expect(
          tester.getRect(find.text('Create')).bottom,
          lessThanOrEqualTo(640 - 260),
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  // ── W6 body contract (`D-401`) ────────────────────────────────────────────
  //
  // Tablet and desktop are deliberately IDENTICAL (28/24/28/16); the only band
  // edge that moves the number is 599 -> 600.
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

  // One pump per width, with the loaded-page assertions every band shares. Each
  // width is its OWN test so a regression names every width it breaks rather
  // than only the first one a loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 1400);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      _host(
        _FakeScheduleApi([
          _sched('s1', 'funnel', 'weekly'),
          _sched('s2', 'sla_breach', 'daily'),
        ]),
        _FakeUserApi([_user('u1', 'Asha Rao'), _user('u2', 'Bal Singh')]),
      ),
    );
    // Timed pumps, never pumpAndSettle: BrandLoadingView carries a repeating
    // animation and the shell's entrance transitions leave pending timers.
    //
    // Non-vacuity is decided INSIDE the loop, from something the loading branch
    // cannot produce. The spinner branch renders BrandLoadingView and nothing
    // else, so a page still loading throws no exception and would measure
    // nothing at all. The 'New schedule' action is NOT a usable witness — the
    // header draws it on the spinner branch too, just disabled. A report label
    // exists only on a card the resolved fetch produced.
    var loaded = false;
    for (var i = 0; i < 8 && !loaded; i++) {
      await tester.pump(const Duration(milliseconds: 120));
      loaded = find.text('Funnel').evaluate().isNotEmpty;
    }
    expect(
      loaded,
      isTrue,
      reason: 'still on the loading branch at ${width}px — nothing to measure',
    );
    expect(
      find.text('SLA breach'),
      findsOneWidget,
      reason: 'second schedule card missing at ${width}px — page not loaded',
    );
  }

  // Adding the phone widths above surfaced a PRE-EXISTING overflow inside the
  // schedule card, which no earlier test could see because every populated-list
  // test ran at 1400px. The action cluster beside the text column — a Switch and
  // two icon buttons — is a fixed 156px, so at 320px the column is ~106px wide,
  // and the cadence pill beside the report title was inflexible: it took more
  // than the whole column, starved the title to ZERO rendered width and still
  // painted an 8.5px overflow stripe. It predates this conversion and was worse
  // before it (the body used to spend 24 a side rather than 16, leaving the card
  // 16px LESS room). Every pill in that row is Flexible now, and AppChip
  // ellipsizes its own label once bounded. These cases pin both halves of that:
  // `takeException` alone would not notice a title rendered at zero width.
  group('ReportSchedulesPage — the card title row cannot overflow', () {
    for (final width in const <double>[320.0, 390.0, 599.0]) {
      testWidgets('title and cadence pill share the row at ${width}px', (
        tester,
      ) async {
        await pumpAt(tester, width);

        final Rect card = tester.getRect(find.byType(AttendanceCard).first);
        final Rect title = tester.getRect(find.text('Funnel'));
        final Rect cadence = tester.getRect(find.text('Weekly'));

        expect(
          title.width,
          greaterThan(0),
          reason:
              'the report title is squeezed to nothing at ${width}px — an '
              'inflexible sibling is taking the whole column',
        );
        expect(
          cadence.right,
          lessThanOrEqualTo(card.right),
          reason: 'the cadence pill paints outside its card at ${width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportSchedulesPage — W6 header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // Reading `.padding` alone proves only that the contract getter was
        // CALLED. An ancestor can add a second gutter that no such assertion
        // can see, so measure the RENDERED block against the rectangle AppShell
        // gives the page first. This page has no max-width cap above the header
        // (the shell's only horizontal inset is the 72px desktop rail on the
        // LEFT, which is inside the reference rect), so the block must span it.
        expectReachesRightEdge(tester, reportSchedulesHeaderKey, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(reportSchedulesHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportSchedulesPage — W6 body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expectReachesRightEdge(tester, reportSchedulesBodyKey, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(reportSchedulesBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        // The gutter moved OFF the scroll view and onto the keyed block, so the
        // ListView must contribute nothing. expectReachesRightEdge above would
        // catch a horizontal inset reappearing there; this pins the vertical
        // one, which no rect comparison of the block alone can see.
        expect(
          tester.widget<ListView>(find.byType(ListView)).padding,
          EdgeInsets.zero,
          reason: 'the scroll view owns no inset at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportSchedulesPage — the gutter the user actually sees', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('first schedule card sits at the gutter at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // The block's `.padding` is an inset only if its CHILD is laid out
        // against both of its edges. The cards used to be stretched by the
        // scroll view; they are stretched by a Column now, and a Column that
        // stopped stretching them would leave every padding assertion above
        // green while the cards shrank to their intrinsic width.
        final Rect block = tester.getRect(find.byKey(reportSchedulesBodyKey));
        final Rect card = tester.getRect(find.byType(AttendanceCard).first);

        expect(
          card.left,
          block.left + entry.padding.left,
          reason: 'card left edge at ${entry.width}px',
        );
        expect(
          card.right,
          block.right - entry.padding.right,
          reason: 'card right edge at ${entry.width}px',
        );

        // The card fills the row whatever the Column does, because the Row
        // inside it takes every pixel it is offered. The notice gap does not —
        // it is the one child with no width of its own, so it is the only thing
        // that can tell a stretching Column from a centring one.
        expect(
          tester.getRect(find.byKey(reportSchedulesNoticeGapKey)).width,
          block.width - entry.padding.horizontal,
          reason:
              'the body Column stopped stretching its children at '
              '${entry.width}px — the cards only look right by accident',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ReportSchedulesPage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body agree at ${entry.width}px', (tester) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(reportSchedulesHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(reportSchedulesBodyKey))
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

        // VERTICAL. A spacer between the header and the body is invisible to
        // every assertion above: a verifier once restored a deleted 16px gap
        // between a header and a body and all forty tests stayed green. The
        // header's bottom inset IS the section gap, so the body must open
        // exactly where the header closes, with nothing in between.
        expect(
          tester.getRect(find.byKey(reportSchedulesBodyKey)).top,
          tester.getRect(find.byKey(reportSchedulesHeaderKey)).bottom,
          reason:
              'the body must start where the header ends at ${entry.width}px — '
              'a spacer between them would double the contract gap',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
