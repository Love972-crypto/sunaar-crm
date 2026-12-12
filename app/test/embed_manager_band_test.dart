import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/embed_manager_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/embed_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/embed_widgets.dart';

import 'support/rendered_gutter.dart';

// W6 — Insight > Embed dashboards (/app/reports/embed) on the measured body
// contract. Frames: Desktop 526:15848 / DARK 526:15941.
//
// Derived from `working_hours_report_band_test.dart` — the same contract, so the
// same ten widths and the same three kinds of assertion. Two tests that should
// agree drift when they are written twice.
//
// What this file pins, and why each assertion is here rather than implied:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive ones: the inset this
//     screen used to inherit bands on 900, so it handed a 700px window a phone's
//     number and a 1000px window a desktop's. Only a width between 600-900 and a
//     width between 901-1023 can tell that scheme apart from the contract's
//     600/1024 edges.
//
//  2. The RENDERED rectangle, horizontally — twice over. Reading a Padding's own
//     `.padding` proves the getter was called; it cannot see an ancestor adding a
//     second inset, and it cannot see where the content inside the block actually
//     sits. So the BLOCK is compared against the rectangle AppShell hands the
//     page (`expectReachesRightEdge`, which pins both edges), and then the
//     CONTENT — the intro card and the first token card, the two things a reader
//     actually looks at — is pinned to the block's edge plus the gutter. The
//     block check catches `horizontalPadding: 0` being dropped from the
//     `AttendanceContent` ancestor; the content check catches an inset added
//     anywhere INSIDE the keyed block, which nothing else in the suite measures.
//
//  3. The RENDERED seam and gap, vertically. The body block's top edge is pinned
//     to the lead block's bottom edge, so a spacer BETWEEN them is caught. That
//     alone is not enough — a spacer put back INSIDE either block is invisible to
//     it — so the gap the reader sees is measured end to end as well, from the
//     intro card's bottom to the first token card's top, and the last card's
//     bottom is pinned to the body block's bottom minus the bottom pad.
//
// Non-vacuity is asserted INSIDE the loop from the token card and its label.
// The page's loading branch draws `BrandLoadingView` and its error branch an
// `AppErrorState`; neither can produce an `EmbedTokenCard`, so a frame that
// never resolved cannot satisfy it.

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

class _FakeEmbedApi extends EmbedApi {
  _FakeEmbedApi() : super(_DummyClient());

  @override
  Future<List<EmbedToken>> list() async => [
    EmbedToken(
      id: 'e1',
      reportKey: 'funnel',
      token: 'tok_abc123def456',
      label: 'Investor deck',
      isActive: true,
      allowedDomains: const [],
      viewCount: 5,
      createdAt: DateTime(2026, 6, 29),
    ),
    EmbedToken(
      id: 'e2',
      reportKey: 'funnel',
      token: 'tok_ghi789jkl012',
      label: 'Board review',
      isActive: false,
      allowedDomains: const [],
      viewCount: 0,
      createdAt: DateTime(2026, 7, 2),
    ),
  ];
}

Widget _wrap({bool dark = false}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Owner',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  final api = _FakeEmbedApi();
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<EmbedApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: EmbedManagerPage(api: api),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

// (width, lead-block inset, body inset, gutterX, padY, gap). Every number is a
// literal rather than a product of the contract's own formula, so a change to
// the formula cannot quietly move the expectation with it. The lead block
// carries the gutter both sides, the body's top pad above the intro card and the
// body's section gap below it; the body repeats the gutter, opens at zero
// because the lead block already spent the top pad, and closes on the bottom
// pad.
const List<(double, EdgeInsets, EdgeInsets, double, double, double)> _bands =
    <(double, EdgeInsets, EdgeInsets, double, double, double)>[
      (
        320,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        16,
        12,
      ),
      (
        390,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        16,
        12,
      ),
      (
        599,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
        16,
        16,
        12,
      ),
      (
        600,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
        16,
      ),
      (
        700,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
        16,
      ),
      (
        834,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
        16,
      ),
      (
        1000,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
        16,
      ),
      (
        1023,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
        16,
      ),
      (
        1024,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
        16,
      ),
      (
        1280,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
        28,
        24,
        16,
      ),
    ];

// The two cards the reader looks at. `EmbedManagerIntro` is the lead block's
// only child; `EmbedTokenCard` is the body's. Both are plain containers with no
// margin of their own, so their left edge IS the block's content edge.
final Finder _intro = find.byType(EmbedManagerIntro);
final Finder _cards = find.byType(EmbedTokenCard);

void _expectLoaded(WidgetTester t, double width) {
  expect(
    _cards,
    findsNWidgets(2),
    reason: 'the token list had not arrived at ${width.toInt()}px',
  );
  expect(
    find.textContaining('Investor deck'),
    findsOneWidget,
    reason: 'the first token had no label at ${width.toInt()}px',
  );
}

void main() {
  testWidgets('Embed dashboards — declared page gutter across ten widths', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    // Collected rather than thrown one at a time, so a scheme that is wrong on
    // several bands names EVERY width it is wrong on — a first-failure loop
    // would die on 600 and never reach 700 or 1000, the two widths that tell
    // the contract's 600/1024 edges apart from the old 900 one.
    final problems = <String>[];

    for (final (width, headerInset, bodyInset, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1400);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      final header = t
          .widget<Padding>(find.byKey(embedManagerHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('lead @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t.widget<Padding>(find.byKey(embedManagerBodyKey)).padding;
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

  testWidgets('Embed dashboards — the block spans the page area, both edges', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1400);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      // Both blocks must span the rectangle AppShell gives the page. If the
      // ancestor gutter is switched back on they are inset twice and this is
      // where it shows, at both edges.
      expectReachesRightEdge(t, embedManagerHeaderKey, width);
      expectReachesRightEdge(t, embedManagerBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Embed dashboards — the gutter the reader actually sees', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, gutterX, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1400);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      // The block rectangle is full-bleed by construction, so it says nothing
      // about where the content sits. These four are the numbers a reader
      // experiences: the card edges against the block edges.
      final headerRect = t.getRect(find.byKey(embedManagerHeaderKey));
      final introRect = t.getRect(_intro);
      expect(
        introRect.left,
        headerRect.left + gutterX,
        reason:
            'the intro card starts at x=${introRect.left} where the lead block '
            'starts at x=${headerRect.left} + $gutterX at ${width.toInt()}px',
      );
      expect(
        introRect.right,
        headerRect.right - gutterX,
        reason: 'intro card right edge at ${width.toInt()}px',
      );

      final bodyRect = t.getRect(find.byKey(embedManagerBodyKey));
      final cardRect = t.getRect(_cards.first);
      expect(
        cardRect.left,
        bodyRect.left + gutterX,
        reason:
            'the first token card starts at x=${cardRect.left} where the body '
            'block starts at x=${bodyRect.left} + $gutterX at '
            '${width.toInt()}px',
      );
      expect(
        cardRect.right,
        bodyRect.right - gutterX,
        reason: 'first token card right edge at ${width.toInt()}px',
      );

      // The two cards are siblings in one column, so they must agree — a card
      // given its own inset would show up here and nowhere else.
      expect(
        t.getRect(_cards.last).left,
        cardRect.left,
        reason: 'the token cards disagree on x at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Embed dashboards — the body meets the lead block with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _, padY, gap) in _bands) {
      t.view.physicalSize = Size(width, 1400);
      await t.pumpWidget(_wrap());
      await _settle(t);
      _expectLoaded(t, width);

      // The scroll view must contribute no vertical pad of its own — that pad
      // now belongs to the two blocks. Its own inset is checked declaratively
      // because a SliverPadding's trailing pad changes the scroll extent and
      // not any rectangle, so no `getRect` can see it.
      final Finder scroller = find.ancestor(
        of: find.byKey(embedManagerHeaderKey),
        matching: find.byType(ListView),
      );
      expect(
        t.widget<ListView>(scroller).padding,
        EdgeInsets.zero,
        reason:
            'the scroll view is adding its own vertical pad at '
            '${width.toInt()}px, on top of the pad the blocks already carry',
      );

      final headerRect = t.getRect(find.byKey(embedManagerHeaderKey));

      // …and its LEADING pad is also visible as a rectangle, so pin that too.
      // The reference is the page's own viewport, not `appShellBodyKey`: the
      // shell puts `_AppBodyContextBar` — the back arrow and the page title —
      // inside that key and above the page's child, so the page area starts 68px
      // lower than the key's rect. That bar is shell chrome, not a page gutter.
      expect(
        headerRect.top,
        t.getRect(scroller).top,
        reason:
            'the lead block starts ${headerRect.top - t.getRect(scroller).top}px '
            'below the top of the page viewport at ${width.toInt()}px, so the '
            'scroll view is adding a leading pad',
      );

      final bodyRect = t.getRect(find.byKey(embedManagerBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'lead block at ${width.toInt()}px, so something sits in the seam '
            'that the declared insets cannot see',
      );

      // The seam alone cannot see a spacer put back INSIDE either block, so
      // measure the gap the reader sees: intro card bottom to first token card
      // top, straight across the seam.
      final introRect = t.getRect(_intro);
      final cardRect = t.getRect(_cards.first);
      expect(
        cardRect.top - introRect.bottom,
        gap,
        reason:
            'the rendered gap between the intro card and the first token card '
            'is ${cardRect.top - introRect.bottom} where the contract asks for '
            '$gap at ${width.toInt()}px',
      );

      // The top pad, measured the same way — from the block edge to the card.
      expect(
        introRect.top - headerRect.top,
        padY,
        reason: 'rendered top pad at ${width.toInt()}px',
      );

      // And the bottom pad. A trailing spacer after the last card would add to
      // the declared bottom pad, and only this sees it.
      expect(
        bodyRect.bottom - t.getRect(_cards.last).bottom,
        padY,
        reason:
            'the body closes ${bodyRect.bottom - t.getRect(_cards.last).bottom}px '
            'below the last card where the contract asks for $padY at '
            '${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Embed dashboards — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, headerInset, bodyInset, gutterX, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1400);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);
      _expectLoaded(t, width);

      expect(
        t.widget<Padding>(find.byKey(embedManagerHeaderKey)).padding,
        headerInset,
        reason: 'lead-block inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(embedManagerBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, embedManagerBodyKey, width);
      expect(
        t.getRect(_cards.first).left,
        t.getRect(find.byKey(embedManagerBodyKey)).left + gutterX,
        reason: 'rendered content edge at ${width.toInt()}px, dark',
      );
      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });
}
