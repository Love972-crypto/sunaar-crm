import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/models/payroll_group.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/payroll_groups_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/payroll_group_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_inline_notice.dart';
import 'package:anvatrix_crm/widgets/stat_grid.dart';

import 'support/layout_digest.dart';
import 'support/rendered_gutter.dart';

// Money > Payroll groups (/app/payroll-groups) on the measured W4 body contract.
// Frames: Desktop 104:356 / DARK 107:3343, Tablet 107:971, Mobile 107:2434 /
// DARK 107:4165.
//
// What this file pins, and why each assertion is here rather than implied:
//
//  1. The DECLARED inset on both page-level blocks, at ten widths. The edge that
//     moves is 599 -> 600. 700 and 1000 are the decisive ones: the inset this
//     screen used to inherit from the shared content wrapper bands on 900, so it
//     handed a 700px window a phone's inset and a 1000px window a desktop's.
//     Both are wrong against the contract's 600/1024 edges, and only a width
//     between 600-900 and a width between 901-1023 can tell the two apart.
//
//  2. The RENDERED rectangle, horizontally. Reading a Padding's own `.padding`
//     proves the getter was called; it cannot see an ancestor adding a second
//     inset. This page draws inside the shared content wrapper, whose own
//     default is the old scheme, so the page switches it off — and
//     `expectReachesRightEdge` compares BOTH block edges against the rectangle
//     AppShell hands the page, which is what catches the switch being dropped.
//
//  3. The RENDERED seam, vertically. A spacer between the header and the body
//     would be invisible to both assertions above, so the body block's top edge
//     is pinned to the header block's bottom edge.
//
//  4. The CONTENT's rendered position. Both blocks are full-bleed by
//     construction, so an assertion on a block alone cannot see content that has
//     moved inside it. The notice (the header's stretched child) and the insight
//     strip (the body's first child) are pinned to their block's left edge plus
//     the band's gutter, so a stray inner inset shows up here.
//
//  5. A LAYOUT DIGEST at a phone width and a desktop one — every visible string
//     and every keyed block with its rectangle. Assertions 1-4 each pin one
//     number and a screen has hundreds; this pins all of them at once.
//
// Non-vacuity is asserted INSIDE every loop from the insight strip, which the
// page only builds once a page of groups has come back — the loading branch
// (a full-page spinner) cannot draw it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakePayrollGroupApi extends PayrollGroupApi {
  _FakePayrollGroupApi({this.items = const []}) : super(_DummyClient());

  final List<PayrollGroup> items;

  @override
  Future<PayrollGroupPage> listRegistry({
    String? search,
    String? dailyWageBasis,
    bool? epfEnabled,
    bool? esiEnabled,
    bool? isActive,
    int page = 1,
    int limit = 50,
  }) async => PayrollGroupPage(
    items: items,
    page: page,
    limit: limit,
    total: items.length,
  );
}

class _FakeUserApi extends UserApi {
  _FakeUserApi() : super(_DummyClient());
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
  }) async => const UserPage(items: [], page: 1, limit: 200, total: 0);
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi() : super(_DummyClient());
  @override
  Future<BranchPage> list({
    String? search,
    bool? active,
    int page = 1,
    int limit = 100,
  }) async =>
      const BranchPage(items: <Branch>[], page: 1, limit: 100, total: 0);
}

// Fixed timestamps: the card's "Created …" line and the table's CREATED column
// both land in the digest, so a clock-derived date would rot the golden.
final List<PayrollGroup> _groups = <PayrollGroup>[
  PayrollGroup(
    id: 'g1',
    name: 'Factory Workers',
    employeeCount: 12,
    config: const PayrollGroupConfig(
      grossWagesHeads: [
        PayrollHead(key: 'BASIC', name: 'Basic', isPfWage: true),
      ],
      statutory: PayrollStatutory(pfEnabled: true, esiEnabled: true),
    ),
    createdAt: DateTime(2026, 1, 5),
  ),
  PayrollGroup(
    id: 'g2',
    name: 'Office Staff',
    employeeCount: 1,
    createdAt: DateTime(2026, 1, 5),
  ),
];

Widget _wrap({bool dark = false}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Owner'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<PayrollGroupApi>.value(
        value: _FakePayrollGroupApi(items: _groups),
      ),
      Provider<UserApi>.value(value: _FakeUserApi()),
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
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: const PayrollGroupsPage(),
    ),
  );
}

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 50));
  await t.pump(const Duration(milliseconds: 50));
  // The desktop registry runs its own paged fetch after the page's; without
  // this the table band would measure an empty shell.
  await t.pump(const Duration(milliseconds: 400));
}

// (width, gutter, header inset, body inset). The header carries the gutter both
// sides, the body's top pad above the title and the body's section gap below it;
// the body repeats the gutter, opens at zero because the header already spent
// the top pad, and closes on the bottom pad.
const List<(double, double, EdgeInsets, EdgeInsets)> _bands =
    <(double, double, EdgeInsets, EdgeInsets)>[
      (
        320,
        16,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        390,
        16,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        599,
        16,
        EdgeInsets.fromLTRB(16, 16, 16, 12),
        EdgeInsets.fromLTRB(16, 0, 16, 16),
      ),
      (
        600,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        700,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        834,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1000,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1023,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1024,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
      (
        1280,
        28,
        EdgeInsets.fromLTRB(28, 24, 28, 16),
        EdgeInsets.fromLTRB(28, 0, 28, 24),
      ),
    ];

void main() {
  testWidgets('Payroll groups — declared page gutter across ten widths', (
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

    for (final (width, _, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.byType(StatGrid),
        findsOneWidget,
        reason: 'groups had not arrived at ${width.toInt()}px',
      );

      final header = t
          .widget<Padding>(find.byKey(payrollGroupsHeaderKey))
          .padding;
      if (header != headerInset) {
        problems.add('header @ ${width.toInt()}: $header != $headerInset');
      }

      final body = t.widget<Padding>(find.byKey(payrollGroupsBodyKey)).padding;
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

  testWidgets('Payroll groups — the gutter the user sees, both edges', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.byType(StatGrid),
        findsOneWidget,
        reason: 'groups had not arrived at ${width.toInt()}px',
      );

      // Both blocks must span the rectangle AppShell gives the page. If the
      // ancestor gutter is switched back on they are inset twice and this is
      // where it shows, at both edges.
      expectReachesRightEdge(t, payrollGroupsHeaderKey, width);
      expectReachesRightEdge(t, payrollGroupsBodyKey, width);

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll groups — the body meets the header with no seam', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.byType(StatGrid),
        findsOneWidget,
        reason: 'groups had not arrived at ${width.toInt()}px',
      );

      final headerRect = t.getRect(find.byKey(payrollGroupsHeaderKey));
      final bodyRect = t.getRect(find.byKey(payrollGroupsBodyKey));
      expect(
        bodyRect.top,
        headerRect.bottom,
        reason:
            'the body starts ${bodyRect.top - headerRect.bottom}px below the '
            'header at ${width.toInt()}px, so something sits in the seam that '
            'the declared insets cannot see',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll groups — the content the user reads sits at the gutter', (
    t,
  ) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, gutter, _, _) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);

      expect(
        find.byType(StatGrid),
        findsOneWidget,
        reason: 'groups had not arrived at ${width.toInt()}px',
      );

      // A block is full-bleed by construction, so its own rect cannot see
      // content that moved inside it. These two are real things on screen: the
      // header's notice and the body's first section.
      final headerRect = t.getRect(find.byKey(payrollGroupsHeaderKey));
      expect(
        t.getRect(find.byType(AppInlineNotice)).left,
        headerRect.left + gutter,
        reason: 'notice left edge at ${width.toInt()}px',
      );

      final bodyRect = t.getRect(find.byKey(payrollGroupsBodyKey));
      expect(
        t.getRect(find.byType(StatGrid)).left,
        bodyRect.left + gutter,
        reason: 'insight strip left edge at ${width.toInt()}px',
      );

      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px',
      );
    }
  });

  testWidgets('Payroll groups — dark keeps the same geometry', (t) async {
    addTearDown(() {
      t.view.resetPhysicalSize();
      t.view.resetDevicePixelRatio();
    });
    t.view.devicePixelRatio = 1.0;

    for (final (width, _, headerInset, bodyInset) in _bands) {
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap(dark: true));
      await _settle(t);

      expect(
        find.byType(StatGrid),
        findsOneWidget,
        reason: 'groups had not arrived at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(payrollGroupsHeaderKey)).padding,
        headerInset,
        reason: 'header inset at ${width.toInt()}px, dark',
      );
      expect(
        t.widget<Padding>(find.byKey(payrollGroupsBodyKey)).padding,
        bodyInset,
        reason: 'body inset at ${width.toInt()}px, dark',
      );
      expectReachesRightEdge(t, payrollGroupsBodyKey, width);
      expect(
        t.takeException(),
        isNull,
        reason: 'paint/overflow at ${width.toInt()}px, dark',
      );
    }
  });

  // A TEXT SNAPSHOT OF THE WHOLE SCREEN, at a phone width and a desktop one.
  //
  // Every assertion above pins ONE number, and each exists because a verifier
  // proved the previous set could not see a real change. That race does not end:
  // a screen has hundreds of numbers and an assertion has one. This pins all of
  // them at once — every visible string and every keyed block, with the
  // rectangle it occupies — so a spacer, a top pad, an alignment or a content
  // shift shows up as a readable line in a diff instead of slipping through
  // green.
  for (final double width in const <double>[390, 1280]) {
    testWidgets('Payroll groups — layout digest at ${width.toInt()}px', (
      t,
    ) async {
      addTearDown(() {
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      });
      t.view.devicePixelRatio = 1.0;
      t.view.physicalSize = Size(width, 1600);
      await t.pumpWidget(_wrap());
      await _settle(t);

      // Non-vacuity: the digest of a spinner would be a perfectly stable file.
      expect(
        find.byType(StatGrid),
        findsOneWidget,
        reason: 'groups had not arrived at ${width.toInt()}px',
      );

      expectLayoutDigest(t, 'payroll-groups-${width.toInt()}');
      expect(t.takeException(), isNull);
    });
  }
}
