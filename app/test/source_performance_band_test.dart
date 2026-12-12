import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/source_performance_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/source_performance_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';

import 'support/rendered_gutter.dart';

// W6 — Insight > Source performance (/app/reports/source-performance) on the
// measured body contract. Frames: Desktop 510:1949 / DARK 510:2098.
//
// Derived from test/working_hours_report_band_test.dart so the two files cannot
// drift: the band table, the ten widths and the three kinds of assertion are the
// same shape. This screen does NOT use hr_report_scaffold — it owns its own
// header and body — so the keys live on the page itself.
//
// What this file pins, and why each assertion is here rather than implied:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive ones: the padding this
//     screen used to carry bands on 900, so it handed a 700px window a phone's
//     inset and a 1000px window a desktop's. Both are wrong against the
//     contract's 600/1024 edges, and only a width between 600-900 and a width
//     between 901-1023 can tell the two schemes apart.
//
//  2. The RENDERED rectangle of each block, both edges, against the rectangle
//     AppShell hands the page. Reading a Padding's own `.padding` proves the
//     getter was called; it cannot see an ancestor adding a second inset.
//
//  3. The RENDERED rectangle of the CONTENT. Both keyed blocks are full-bleed by
//     construction, so every assertion above is satisfied by a page that draws
//     its title and its cards somewhere else entirely. The title block's own
//     content, the first KPI tile and the full-width by-source card are where the
//     gutter is actually experienced, so their left and right edges are pinned to
//     block edge +/- the contract gutter.
//
//  4. The RENDERED seam and the RENDERED gap. The body block's top edge is pinned
//     to the title block's bottom edge, which catches a spacer BETWEEN them; and
//     the distance from the title content's bottom to the first KPI tile's top is
//     pinned to the contract gap, which catches a spacer put back INSIDE either
//     block where the seam alone cannot see it.
//
// Non-vacuity is asserted INSIDE every loop from a real row's source label, which
// only exists once the report has come back — the loading branch draws
// BrandLoadingView and cannot produce it.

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

class _FakeSourceApi extends SourcePerformanceApi {
  _FakeSourceApi() : super(_DummyClient());

  @override
  Future<SourcePerfReport> fetch({
    required String from,
    required String to,
  }) async => const SourcePerfReport(
    rows: [
      SourcePerfRow(
        source: 'web_form',
        leads: 12,
        won: 3,
        conversion: 25,
        wonValue: 150000,
      ),
    ],
    totals: SourcePerfTotals(
      leads: 12,
      won: 3,
      conversion: 25,
      wonValue: 150000,
    ),
    hasDealValues: true,
    from: '2026-04-01',
    to: '2026-06-29',
  );
}

AppState _adminState() {
  final state = AppState();
  state.setSession(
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
  return state;
}

Widget _wrap({bool dark = false}) {
  final state = _adminState();
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotifs(notificationApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: SourcePerformancePage(api: _FakeSourceApi()),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

// (width, header inset, body inset, gutter, gap). The header carries the gutter
// both sides, the body's top pad above the title and the body's section gap
// below it; the body repeats the gutter, opens at zero because the title already
// spent the top pad, and closes on the bottom pad.
const List<(double, EdgeInsets, EdgeInsets, double, double)> _bands =
    <(double, EdgeInsets, EdgeInsets, double, double)>[
      (
        320,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        12,
      ),
      (
        390,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        12,
      ),
      (
        599,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        12,
      ),
      (
        600,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        16,
      ),
      (
        700,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        16,
      ),
      (
        834,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        16,
      ),
      (
        1000,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        16,
      ),
      (
        1023,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        16,
      ),
      (
        1024,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        16,
      ),
      (
        1280,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        16,
      ),
    ];

// A real row's label. The loading branch cannot draw it, so finding it proves the
// frame under measurement is the loaded one.
const String _loadedRowLabel = 'Website';

void main() {
  testWidgets('Source performance — declared page gutter across ten widths', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on — a first-failure loop
    // would die on 600 and never reach 700 or 1000, the two widths that tell the
    // contract's 600/1024 edges apart from the old 900 one.
    final problems = <String>[];

    for (final (width, headerInset, bodyInset, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.text(_loadedRowLabel),
        findsOneWidget,
        reason: 'the report had not arrived at ${width.toInt()}px',
      );

      final header = t
          .widget<Padding>(find.byKey(sourcePerformanceHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t
          .widget<Padding>(find.byKey(sourcePerformanceBodyKey))
          .padding;
      if (body != bodyInset) {
        problems.add('body @ ${width.toInt()}: $body != $bodyInset');
      }

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }

    expect(
      problems,
      isEmpty,
      reason:
          'page gutter must be 16/16/16/12 + 16/0/16/16 below 600 and '
          '28/24/28/16 + 28/0/28/24 from 600 up, on all ten widths',
    );
  });

  testWidgets('Source performance — the blocks span the page area, both edges', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.text(_loadedRowLabel),
        findsOneWidget,
        reason: 'the report had not arrived at ${width.toInt()}px',
      );

      // Both blocks must span the rectangle AppShell gives the page. An ancestor
      // that insets one of them — or one of their edges — shows up here and
      // nowhere else.
      expectReachesRightEdge(t, sourcePerformanceHeaderKey, width);
      expectReachesRightEdge(t, sourcePerformanceBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Source performance — the gutter the user actually sees', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, gutter, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.text(_loadedRowLabel),
        findsOneWidget,
        reason: 'the report had not arrived at ${width.toInt()}px',
      );

      final headerRect = t.getRect(find.byKey(sourcePerformanceHeaderKey));
      final bodyRect = t.getRect(find.byKey(sourcePerformanceBodyKey));

      // The title block is full-bleed; this is where the title itself starts.
      final titleRect = t.getRect(
        find.byKey(sourcePerformanceHeaderContentKey),
      );
      expect(
        titleRect.left,
        headerRect.left + gutter,
        reason: 'title starts at the wrong x at ${width.toInt()}px',
      );
      expect(
        titleRect.right,
        headerRect.right - gutter,
        reason: 'title ends at the wrong x at ${width.toInt()}px',
      );

      // The first KPI tile the user reads, and the full-width by-source card
      // under it: the same gutter, measured on the drawn thing.
      final kpiRect = t.getRect(find.byType(AttendanceStatCard).first);
      expect(
        kpiRect.left,
        bodyRect.left + gutter,
        reason: 'first KPI tile starts at the wrong x at ${width.toInt()}px',
      );

      final cardRect = t.getRect(find.byType(AttendanceCard));
      expect(
        cardRect.left,
        bodyRect.left + gutter,
        reason: 'by-source card starts at the wrong x at ${width.toInt()}px',
      );
      expect(
        cardRect.right,
        bodyRect.right - gutter,
        reason: 'by-source card ends at the wrong x at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Source performance — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _, gap) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.text(_loadedRowLabel),
        findsOneWidget,
        reason: 'the report had not arrived at ${width.toInt()}px',
      );

      final headerRect = t.getRect(find.byKey(sourcePerformanceHeaderKey));
      final bodyRect = t.getRect(find.byKey(sourcePerformanceBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      // The gap the user sees between the title and the first section. The seam
      // above is blind to a spacer put back INSIDE either block; this is not.
      final titleRect = t.getRect(
        find.byKey(sourcePerformanceHeaderContentKey),
      );
      final kpiRect = t.getRect(find.byType(AttendanceStatCard).first);
      expect(
        titleRect.top,
        headerRect.top + (width < 600 ? 16.0 : 24.0),
        reason: 'top pad above the title at ${width.toInt()}px',
      );
      expect(
        kpiRect.top - titleRect.bottom,
        gap,
        reason:
            'the drawn gap from the title to the first KPI tile is '
            '${kpiRect.top - titleRect.bottom}px, not $gap, at '
            '${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Source performance — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset, gutter, _) in _bands) {
      t.view.physicalSize = Size(width, 1000);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);

      expect(
        find.text(_loadedRowLabel),
        findsOneWidget,
        reason: 'the report had not arrived at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(sourcePerformanceHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(sourcePerformanceBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, sourcePerformanceBodyKey, width);
      expect(
        t.getRect(find.byType(AttendanceCard)).left,
        t.getRect(find.byKey(sourcePerformanceBodyKey)).left + gutter,
        reason:
            'by-source card starts at the wrong x at ${width.toInt()}px, '
            'dark',
      );
      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });
}
