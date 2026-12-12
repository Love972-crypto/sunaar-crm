import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/dashboard_data.dart';
import 'package:anvatrix_crm/widgets/anv_stat_tile.dart';
import 'package:anvatrix_crm/pages/app/dashboard_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/dashboard_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/g7_harness.dart';

class _FakeDashboardApi extends DashboardApi {
  _FakeDashboardApi(super.client);
  @override
  Future<DashboardData> load() async => const DashboardData(
    stageCounts: {'lead': 12, 'won': 3},
    newToday: 2,
    newWeek: 8,
    newMonth: 25,
    tasksDueToday: 1,
    tasks: [DashTask(id: 't1', title: 'Call Ravi', customerName: 'Ravi')],
    recentLeads: [DashLead(id: 'c1', name: 'Aarzoo', stage: 'lead')],
    sourceRoi: [DashSource(source: 'excel_import', count: 20)],
  );
}

/// Two recent leads that BOTH carry a `createdAt` — so each row renders TWO
/// lines (name + "Xd ago"), the tallest Recent-leads content. This is the exact
/// shape that overflowed the fixed-height Recent card by 8px at the wide layout.
class _TimestampedDashboardApi extends DashboardApi {
  _TimestampedDashboardApi(super.client);
  @override
  Future<DashboardData> load() async => DashboardData(
    stageCounts: const {'lead': 0, 'opportunity': 2},
    newToday: 0,
    newWeek: 0,
    newMonth: 2,
    tasksDueToday: 0,
    tasks: const [],
    recentLeads: [
      DashLead(
        id: 'c1',
        name: 'Lovpreet',
        stage: 'opportunity',
        createdAt: DateTime(2026, 6, 27),
      ),
      DashLead(
        id: 'c2',
        name: 'Vipin',
        stage: 'opportunity',
        createdAt: DateTime(2026, 6, 27),
      ),
    ],
    sourceRoi: const [DashSource(source: 'google_sheets', count: 2)],
  );
}

void main() {
  testWidgets(
    'Dashboard renders KPIs + pipeline + tasks from the API (not blank)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 1600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final appState = AppState();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppState>.value(value: appState),
            Provider<DashboardApi>.value(
              value: _FakeDashboardApi(ApiClient(appState)),
            ),
            Provider<NotificationApi>.value(
              value: NotificationApi(ApiClient(appState)),
            ),
            ChangeNotifierProvider<NotificationsController>(
              create: (_) => NotificationsController(
                NotificationApi(ApiClient(appState)),
                appState,
              ),
            ),
            ChangeNotifierProvider<ThemeController>(
              create: (_) => ThemeController.initial(),
            ),
          ],
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const DashboardPage(),
          ),
        ),
      );

      await tester.pump(); // loading
      await tester.pump(); // load() resolves
      await tester.pump(const Duration(milliseconds: 100));

      // `288:13958`: the rail, breadcrumb and H1 all take this route's IA
      // capability label, and `tools/ia-model.json` calls it Sales overview.
      expect(find.text('Sales overview'), findsOneWidget);
      expect(find.text('This month leads'), findsOneWidget);
      expect(find.text('25'), findsWidgets, reason: 'month KPI number missing');
      expect(find.text('Pipeline'), findsOneWidget);
      expect(find.text('Tasks due today'), findsOneWidget);
      expect(find.textContaining('Call Ravi'), findsOneWidget);
      final pipelineSize = tester.getSize(
        find.byKey(const ValueKey('dashboard-pipeline-card')),
      );
      final sourcesSize = tester.getSize(
        find.byKey(const ValueKey('dashboard-sources-card')),
      );
      final tasksSize = tester.getSize(
        find.byKey(const ValueKey('dashboard-tasks-card')),
      );
      final recentSize = tester.getSize(
        find.byKey(const ValueKey('dashboard-recent-card')),
      );
      expect(pipelineSize.width, sourcesSize.width);
      expect(tasksSize.width, recentSize.width);
      expect(pipelineSize.height, sourcesSize.height);
      expect(tasksSize.height, recentSize.height);
      expect(pipelineSize.height, tasksSize.height);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Dashboard stays full-width on a 390px mobile viewport', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(390, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final appState = AppState();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<DashboardApi>.value(
            value: _FakeDashboardApi(ApiClient(appState)),
          ),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const DashboardPage()),
      ),
    );

    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final todayKpiSize = tester.getSize(
      find.byKey(const ValueKey('dashboard-kpi-today')),
    );
    final pipelineSize = tester.getSize(
      find.byKey(const ValueKey('dashboard-pipeline-card')),
    );

    // KPIs are a 2-up grid on mobile now (density directive) → each is ~half
    // width, NOT full-width. The PAGE stays full-width (the pipeline card below
    // proves it), which still guards the original "squished into a narrow left
    // column" regression.
    expect(todayKpiSize.width, greaterThan(150));
    expect(todayKpiSize.width, lessThan(260));
    expect(pipelineSize.width, greaterThan(330));
    expect(find.text('Today leads'), findsOneWidget);
    expect(find.text('Pipeline'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Recent card with two timestamped leads does not overflow at wide layout',
    (tester) async {
      // 1920 wide → each two-column card is >620px → the fixed-height "wide"
      // branch (196) that previously overflowed by 8px with two two-line rows.
      await tester.binding.setSurfaceSize(const Size(1920, 1080));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final appState = AppState();
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppState>.value(value: appState),
            Provider<DashboardApi>.value(
              value: _TimestampedDashboardApi(ApiClient(appState)),
            ),
            Provider<NotificationApi>.value(
              value: NotificationApi(ApiClient(appState)),
            ),
            ChangeNotifierProvider<NotificationsController>(
              create: (_) => NotificationsController(
                NotificationApi(ApiClient(appState)),
                appState,
              ),
            ),
            ChangeNotifierProvider<ThemeController>(
              create: (_) => ThemeController.initial(),
            ),
          ],
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const DashboardPage(),
          ),
        ),
      );

      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      // Both two-line rows render.
      expect(find.text('Lovpreet'), findsOneWidget);
      expect(find.text('Vipin'), findsOneWidget);

      // Font-independent regression guard: the widget-test font has a smaller
      // line-height than real Inter, so the 8px browser overflow does NOT
      // reproduce as a paint exception here. Instead assert the fixed card
      // height is tall enough to hold two two-line lead rows (name + "Xd ago").
      // On real Inter that content is ~192px, so the wide layout must be ≥192 —
      // this fails if the height is ever lowered back toward the 184 that
      // overflowed in production.
      final recentHeight = tester
          .getSize(find.byKey(const ValueKey('dashboard-recent-card')))
          .height;
      expect(
        recentHeight,
        greaterThanOrEqualTo(192.0),
        reason: 'Recent card too short for two timestamped rows → overflow',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Dashboard uses the available width on desktop', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1920, 1080));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final appState = AppState();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<DashboardApi>.value(
            value: _FakeDashboardApi(ApiClient(appState)),
          ),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(theme: buildAppTheme(), home: const DashboardPage()),
      ),
    );

    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    final pipelineSize = tester.getSize(
      find.byKey(const ValueKey('dashboard-pipeline-card')),
    );

    expect(pipelineSize.width, greaterThan(850));
    expect(tester.takeException(), isNull);
  });

  // ── the screen pinned to its frames (`D-393`) ──────────────────────────────

  Future<void> pumpOverviewAt(
    WidgetTester tester,
    double width, {
    double textScale = 1.0,
    Key? rootKey,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, 1400);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final appState = AppState();
    await tester.pumpWidget(
      MultiProvider(
        key: rootKey,
        providers: [
          ChangeNotifierProvider<AppState>.value(value: appState),
          Provider<DashboardApi>.value(
            value: _FakeDashboardApi(ApiClient(appState)),
          ),
          Provider<NotificationApi>.value(
            value: NotificationApi(ApiClient(appState)),
          ),
          ChangeNotifierProvider<NotificationsController>(
            create: (_) => NotificationsController(
              NotificationApi(ApiClient(appState)),
              appState,
            ),
          ),
          ChangeNotifierProvider<ThemeController>(
            create: (_) => ThemeController.initial(),
          ),
        ],
        child: MaterialApp(
          theme: buildAppTheme(),
          // The text scale rides on a MediaQuery wrapper INSIDE the app, so it
          // survives MaterialApp's own MediaQuery.fromView rather than being
          // overwritten by it.
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: const DashboardPage(),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }
  }

  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 20, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets('the overview body takes the ${band.gutter} gutter on '
        '${band.name}', (tester) async {
      await pumpOverviewAt(tester, band.width);

      // `56:503` pads 28/24, `66:1373` pads 20/24 and `600:19445` pads 16/14.
      // The screen used to pick between a flat 12 and a flat 24 on a 700px
      // LayoutBuilder that matches no band in the contract.
      final ListView body = tester.widget<ListView>(
        find.byKey(salesOverviewBodyKey),
      );
      expect((body.padding! as EdgeInsets).left, band.gutter);
      expect(
        (body.padding! as EdgeInsets).top,
        band.name == 'mobile' ? 14 : 24,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the KPI tiles are AnvStatTile and lead with the number', (
    tester,
  ) async {
    await pumpOverviewAt(tester, 1280);

    // All fifteen `Stat tile` instances in the Sales-overview family put the
    // value above the label; the other thirty-nine in the file do not.
    final Iterable<AnvStatTile> tiles = tester.widgetList<AnvStatTile>(
      find.byType(AnvStatTile),
    );
    expect(tiles.length, 3);
    expect(tiles.every((AnvStatTile t) => t.valueFirst), isTrue);
    expect(tiles.map((AnvStatTile t) => t.label), [
      'Today leads',
      'This week leads',
      'This month leads',
    ]);
    expect(find.text('Tap to review'), findsNWidgets(3));
  });

  testWidgets('a KPI tile carries no accent glow or gradient', (tester) async {
    await pumpOverviewAt(tester, 1280);

    // The legacy tile was a `LiquidGlassSurface` with an accent-tinted 34px
    // icon and a coloured shadow. `17:21` is `bg/surface` inside a 1px
    // `border/subtle` and nothing else.
    final Iterable<BoxDecoration> decorations = tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(AnvStatTile).first,
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((DecoratedBox d) => d.decoration)
        .whereType<BoxDecoration>();
    expect(decorations.where((BoxDecoration d) => d.gradient != null), isEmpty);
    expect(
      decorations.where(
        (BoxDecoration d) => (d.boxShadow ?? const <BoxShadow>[]).isNotEmpty,
      ),
      isEmpty,
    );
  });

  testWidgets('the page H1 is the IA capability label, not "Dashboard"', (
    tester,
  ) async {
    await pumpOverviewAt(tester, 1280);
    expect(find.text('Sales overview'), findsOneWidget);
    expect(find.text('Dashboard'), findsNothing);
  });

  // ── G7 reflow — SC 1.4.10 / SC 1.4.4 ───────────────────────────────────────

  testWidgets('the overview reflows without overflow at every G7 width', (
    tester,
  ) async {
    // SCOPE, stated so the omission is visible rather than silent:
    // `G7.textScales` is [1.0, 1.3, 2.0]. This pass exercises 1.0 and 1.3 ONLY.
    // 200% text (SC 1.4.4) is deliberately OUT OF SCOPE here and is therefore
    // NOT proven by a green run of this test. That is why this drives its own
    // loop instead of calling `g7Reflow`, which would iterate all three.
    const List<double> scales = <double>[1.0, 1.3];

    final G7Report report = G7Report();
    for (final double width in G7.widths) {
      for (final double scale in scales) {
        // A distinct root key per case forces a brand-new element tree, so each
        // width/scale is a first render rather than an update of the previous
        // one (a second `pumpWidget` of the same shape would reuse the state).
        await pumpOverviewAt(
          tester,
          width,
          textScale: scale,
          rootKey: ValueKey<String>('g7-${width.toInt()}-$scale'),
        );
        final Object? boom = tester.takeException();
        report.check(
          boom == null,
          'sales-overview: overflow at ${width.toInt()}px, '
          'textScale $scale — $boom',
        );
      }
    }

    // Guard the harness itself: if the loop ever stops running a case the
    // check count says so, rather than a silent green.
    expect(report.checks, G7.widths.length * scales.length);
    expect(report.passed, isTrue, reason: report.toString());
  });
}
