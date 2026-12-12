import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/pages/app/custom_reports_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/saved_report_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/rendered_gutter.dart';

// `/app/reports/custom` — the shared workforce body contract (`D-401`).
//
// Figma: Insight > Custom report (builder) Desktop `105:793` / DARK `107:3853`,
// Tablet `107:1947`, Mobile `107:2972` / DARK `107:4465` (File 00
// `bIRI07j8SI8A8AOzCxHGfg`, W6 page `104:2`, as audited 5 Sep 2026).
//
// Tablet and desktop carry the SAME numbers in this wave — 28 across, 24 down,
// gap 16 — and mobile is 16 / 16 / gap 12. So the padding edge that moves is
// 599 -> 600, and **700 and 1000 are the decisive widths**: the page inherited
// `AttendanceContent`'s app-wide two-way switch, whose edge is `Responsive`'s
// 900, so a 700px window took a phone's inset and a 1000px window a desktop's,
// where the contract asks 28 at both. `anvBandFor`'s edges are 600 and 1024.
//
// This screen has NO in-body page title — the AppShell top bar carries "Custom
// reports" — so the leading content block (saved chips + builder card) takes
// the header slot of the contract: it spends the body's top pad above itself
// and the section gap below itself, and the result block under it opens flush
// and spends the bottom pad.
//
// Three things here are deliberately NOT `.padding` reads, because a `.padding`
// read only proves the getter was called:
//
//  * `expectReachesRightEdge` pins both horizontal edges of each block against
//    the rectangle `AppShell` hands the page. Dropping `horizontalPadding: 0`
//    from `AttendanceContent` would render 16 + 16 on a phone with every
//    `.padding` assertion still green.
//  * the seam `body.top == header.bottom`, plus the rendered gap between the
//    builder card's bottom edge and the header block's bottom edge. A spacer
//    put back between the two blocks, or beside the contract's gap, is
//    invisible to any padding assertion.
//  * the rendered top pad and the rendered left/right gutter, measured from the
//    shell's own page rectangle to the first card. That is the number the user
//    actually sees.
//
// A dedicated file on purpose: `test/custom_reports_render_test.dart` is this
// page's behaviour smoke and other agents may be editing it.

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

class _FakeSavedApi extends SavedReportApi {
  _FakeSavedApi() : super(_DummyClient());

  @override
  Future<List<CatalogColumn>> catalog() async => [
    const CatalogColumn(
      key: 'name',
      label: 'Name',
      type: 'text',
      groupable: false,
      ops: ['eq', 'contains'],
      enumVals: null,
    ),
    const CatalogColumn(
      key: 'deal_value',
      label: 'Deal value',
      type: 'number',
      groupable: false,
      ops: ['eq', 'gte', 'lte'],
      enumVals: null,
    ),
  ];

  @override
  Future<List<SavedReport>> list() async => [
    const SavedReport(
      id: 's1',
      name: 'Hot leads',
      columns: ['name'],
      filters: [],
      groupBy: null,
    ),
  ];

  @override
  Future<ReportRunResult> run({
    required List<String> columns,
    required List<ReportFilter> filters,
    String? groupBy,
  }) async => ReportRunResult(
    columns: [
      const CatalogColumn(
        key: 'name',
        label: 'Name',
        type: 'text',
        groupable: false,
        ops: [],
        enumVals: null,
      ),
    ],
    rows: const [
      {'name': 'Asha Rao'},
    ],
    grouped: false,
  );
}

Widget _wrap(SavedReportApi api) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Ada Admin',
      isCrmUser: true,
    ),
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
      Provider<SavedReportApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: CustomReportsPage(api: api),
    ),
  );
}

void main() {
  // Tablet and desktop are deliberately IDENTICAL (28 / 24 / 28 / 16); the edge
  // that moves is 599 -> 600.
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

  // The gutter on both sides, 0 at the top (the block above already spent the
  // body's top pad) and the body's pad at the bottom.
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

  // One pump per width. Each width is its own test so a regression names every
  // width it breaks, not just the first one a loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 3000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap(_FakeSavedApi()));
    // Timed pumps — never pumpAndSettle; the shell's entrance transitions and
    // the nav rail's animated container leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity, asserted from content the LOADING branch cannot produce: a
    // spinner has no card titles and no saved-report chip. A page that never
    // resolved its two futures would otherwise be measured as a blank column
    // and every geometry assertion below would be meaningless.
    expect(
      find.text('Build a report'),
      findsOneWidget,
      reason: 'builder card missing at ${width}px — page still loading',
    );
    expect(
      find.text('Hot leads'),
      findsOneWidget,
      reason: 'saved-report chip missing at ${width}px — catalog never loaded',
    );
    expect(
      find.byKey(customReportsHeaderKey),
      findsOneWidget,
      reason: 'header block missing at ${width}px',
    );
  }

  group('CustomReportsPage — workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // `kAttendanceMaxWidth` is `double.infinity`, so nothing caps this page
        // and the keyed block is expected to span the page rectangle the shell
        // hands it. That is what proves no ANCESTOR adds a second gutter.
        expectReachesRightEdge(tester, customReportsHeaderKey, entry.width);
        expect(
          tester.widget<Padding>(find.byKey(customReportsHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CustomReportsPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expectReachesRightEdge(tester, customReportsBodyKey, entry.width);

        // NOTHING MAY SIT BETWEEN THE TWO BLOCKS. The conversion deleted the
        // flat 16px spacer that used to precede the result card, because the
        // header block's bottom pad IS the section gap now. A padding read
        // cannot see that spacer come back; this can.
        expect(
          tester.getRect(find.byKey(customReportsBodyKey)).top,
          tester.getRect(find.byKey(customReportsHeaderKey)).bottom,
          reason:
              'the body block must start exactly where the header block ends; '
              'a spacer between them would double the section gap the contract '
              'already spends',
        );
        expect(
          tester.widget<Padding>(find.byKey(customReportsBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('CustomReportsPage — the gutter the user actually sees', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('rendered insets at ${entry.width}px', (tester) async {
        await pumpAt(tester, entry.width);

        // Horizontal reference: the rectangle `AppShell` hands the page (inset
        // by the collapsed rail once the desktop shell is active).
        final page = tester.getRect(find.byKey(appShellBodyKey));
        // Vertical reference: the page's OWN scroll viewport. `appShellBodyKey`
        // wraps the shell's in-body context bar (this route sets `title` and
        // `showBack`, so the bar is ~82px of shell chrome), and measuring the
        // top pad from there would be measuring the shell, not the contract.
        final viewport = tester.getRect(find.byKey(customReportsScrollKey));
        final saved = tester.getRect(find.byKey(customReportsSavedCardKey));
        final builder = tester.getRect(find.byKey(customReportsBuilderCardKey));
        final header = tester.getRect(find.byKey(customReportsHeaderKey));
        final gutterX = entry.padding.left;
        final padTop = entry.padding.top;
        final gap = entry.padding.bottom;

        // Horizontal: measured from the shell's page rectangle to the card, so
        // this is the number on screen rather than the number declared.
        expect(
          saved.left - page.left,
          gutterX,
          reason: 'rendered left gutter at ${entry.width}px',
        );
        expect(
          page.right - saved.right,
          gutterX,
          reason: 'rendered right gutter at ${entry.width}px',
        );
        expect(
          builder.left - page.left,
          gutterX,
          reason: 'builder card left gutter at ${entry.width}px',
        );
        expect(
          page.right - builder.right,
          gutterX,
          reason: 'builder card right gutter at ${entry.width}px',
        );

        // Vertical: the first card sits exactly the contract's top pad below
        // the page rectangle's top edge. This is what catches a scroll-view top
        // inset stacking on the block's own.
        expect(
          saved.top - viewport.top,
          padTop,
          reason:
              'the first card sits ${saved.top - viewport.top}px below the '
              'page body at ${entry.width}px where the contract spends '
              '$padTop; something above the header block is spending vertical '
              'space',
        );

        // The header block's bottom pad IS the section gap, and nothing else
        // may live in that space: the builder card is the block's last child.
        expect(
          header.bottom - builder.bottom,
          gap,
          reason:
              'the gap under the builder card renders as '
              '${header.bottom - builder.bottom} at ${entry.width}px where the '
              'contract spends $gap',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The conversion moved one value that is NOT inside the keyed gutters: the
  // scroll view used to open with a 16px top pad and close with a 32px tail.
  // Both are gone — the header block owns the top pad, the body block the
  // bottom one — so the `ListView` must now spend nothing. A stray inset there
  // would stack on the contract's and no padding assertion above would see it.
  group('CustomReportsPage — the scroll view spends nothing of its own', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('scroll padding at ${entry.width}px is zero', (tester) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<ListView>(find.byKey(customReportsScrollKey)).padding,
          EdgeInsets.zero,
          reason: 'scroll-view padding at ${entry.width}px',
        );

        final viewportTop = tester
            .getRect(find.byKey(customReportsScrollKey))
            .top;
        final headerTop = tester
            .getRect(find.byKey(customReportsHeaderKey))
            .top;
        expect(
          headerTop,
          viewportTop,
          reason:
              'the header block starts ${headerTop - viewportTop}px below the '
              'scroll view at ${entry.width}px, so something above it is '
              'spending vertical space the contract does not allow',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The result card only exists after a run, so the body block's flush top edge
  // and the seam beneath the builder are proved on a populated page too — once
  // on each side of the 600 edge.
  group('CustomReportsPage — the body block once a report has run', () {
    for (final entry in const <({double width, double gap})>[
      (width: 390, gap: 12),
      (width: 1024, gap: 16),
    ]) {
      testWidgets('result card is flush with the body block at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        await tester.tap(find.widgetWithText(FilterChip, 'Deal value'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        await tester.tap(find.text('Run'));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 60));
        }

        // Non-vacuity for THIS group: the run produced a row the builder alone
        // cannot render.
        expect(
          find.text('Asha Rao'),
          findsOneWidget,
          reason: 'the report did not run at ${entry.width}px',
        );

        final header = tester.getRect(find.byKey(customReportsHeaderKey));
        final body = tester.getRect(find.byKey(customReportsBodyKey));
        final builder = tester.getRect(find.byKey(customReportsBuilderCardKey));
        final result = tester.getRect(find.byKey(customReportsResultCardKey));

        expectReachesRightEdge(tester, customReportsBodyKey, entry.width);
        expect(
          body.top,
          header.bottom,
          reason: 'seam between the two blocks at ${entry.width}px',
        );
        expect(
          header.bottom - builder.bottom,
          entry.gap,
          reason:
              'the space between the builder card and the result card renders '
              'as ${header.bottom - builder.bottom} at ${entry.width}px where '
              'the contract spends ${entry.gap}',
        );
        expect(
          result.top,
          body.top,
          reason:
              'the body block opens flush, so the result card must start at '
              'its top edge at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });
}
