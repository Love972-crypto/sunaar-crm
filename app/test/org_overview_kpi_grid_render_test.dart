import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/hr_overview.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/org_overview_widgets.dart';

// D193 tablet layout guard for the MANAGER Organisation overview KPI grid.
//
// The 10" tablet PORTRAIT band (~768px logical) is the gap this locks down: the
// page uses the mobile bottom nav there (≤900) but must NOT collapse the KPI
// cards to a phone 2-up — it should use the width with a 3-up tablet grid.
//
// `OrgOverviewKpiGrid` renders 4 `AttendanceStatCard`s through the shared
// `StatGrid`, whose column count is driven by its OWN content width (a
// `LayoutBuilder`), NOT the raw screen width. The page wraps it in
// `AttendanceContent` uses the full operational workspace with responsive 16px
// compact / 24px desktop gutters, so the grid sees:
//   360  -> 328 content  -> < 600  -> mobileCols  = 2
//   768  -> 736 content  -> >= 600 -> tabletCols  = 3
//   1024 -> 976 content  -> >= 900 -> desktopCols = 4
//   1280 -> 1232 content -> >= 900 -> desktopCols = 4
//
// We assert the ACTUAL rendered column count by grouping the tiles that share
// the first row's top edge — the real proof the width is used, not just that the
// widget builds.

const _overview = HrOverview(headcount: 42, present: 30, onLeave: 4, notYet: 8);

Widget _wrap() {
  return MaterialApp(
    theme: buildAppTheme(),
    home: const Scaffold(
      // Mirror the real page: a full-width scroll body -> AttendanceContent
      // (responsive operational gutters) -> the KPI grid. This reproduces
      // the exact content width measured on the live Organisation overview.
      body: SingleChildScrollView(
        child: AttendanceContent(
          child: OrgOverviewKpiGrid(overview: _overview),
        ),
      ),
    ),
  );
}

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

/// The number of KPI tiles sharing the top-most row's `dy` == the grid's column
/// count for a 4-tile grid (2 -> 2, 3 -> 3, 4 -> 4). Uses the rendered geometry
/// so it fails loudly if `StatGrid` ever regresses to phone columns on a tablet.
int _columnsInFirstRow(WidgetTester t) {
  final tiles = t.widgetList<AttendanceStatCard>(
    find.byType(AttendanceStatCard),
  );
  expect(
    tiles,
    hasLength(4),
    reason: 'the KPI grid should render 4 stat cards',
  );
  final tops = <double>[
    for (final tile in tiles) t.getTopLeft(find.byWidget(tile)).dy,
  ];
  final firstRowTop = tops.reduce((a, b) => a < b ? a : b);
  return tops.where((dy) => (dy - firstRowTop).abs() < 0.5).length;
}

void main() {
  testWidgets('phone 360: KPI grid is 2 columns (no wasted-width regression)', (
    t,
  ) async {
    _size(t, 360, 1200);
    await t.pumpWidget(_wrap());
    await t.pump();
    expect(_columnsInFirstRow(t), 2, reason: 'a phone must stay 2-up');
    expect(t.takeException(), isNull);
  });

  testWidgets('tablet portrait 768: KPI grid is 3 columns (uses the width)', (
    t,
  ) async {
    _size(t, 768, 1200);
    await t.pumpWidget(_wrap());
    await t.pump();
    // THE D193 assertion: a 10" tablet in portrait must NOT get the phone 2-up.
    expect(
      _columnsInFirstRow(t),
      3,
      reason: 'tablet portrait must be 3-up, not phone 2-up',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('tablet landscape / small desktop 1024: KPI grid is 4 columns', (
    t,
  ) async {
    _size(t, 1024, 1200);
    await t.pumpWidget(_wrap());
    await t.pump();
    expect(
      _columnsInFirstRow(t),
      4,
      reason: '>=900 content width is the 4-up desktop grid',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('desktop 1280: KPI grid is 4 columns, no overflow', (t) async {
    _size(t, 1280, 1200);
    await t.pumpWidget(_wrap());
    await t.pump();
    expect(_columnsInFirstRow(t), 4);
    expect(
      t.takeException(),
      isNull,
      reason: 'desktop KPI grid overflowed/threw',
    );
  });
}
