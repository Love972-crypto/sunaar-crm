import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/pipeline_filters.dart';
import 'package:anvatrix_crm/widgets/pipeline_filters_sheet.dart';
import 'package:anvatrix_crm/pages/app/pipeline_page.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/widgets/brand_loader.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

import 'support/g7_harness.dart';

/// A fake API: one lead in 'lead', everything else empty. Records every
/// moveStage() with its reason (the Day-18 backward-move reason rides here).
class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(super.client);

  final List<({String id, String stage, String? reason})> moves = [];
  String?
  lastAssignedTo; // records assigned_to passed to listStage (filter test)

  @override
  Future<({List<Customer> items, int total})> listStage(
    String stage, {
    int cap = 100,
    String? assignedTo,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
  }) async {
    lastAssignedTo = assignedTo;
    if (stage == 'lead') {
      return (
        items: [
          Customer(
            id: 'c1',
            name: 'Test Lead',
            lifecycleStage: 'lead',
            // 2 days in stage → the aging chip should read "2d in stage" (amber).
            stageEnteredAt: DateTime.now().subtract(const Duration(days: 2)),
          ),
        ],
        total: 1,
      );
    }
    return (items: const <Customer>[], total: 0);
  }

  @override
  Future<Customer> moveStage(String id, String stage, {String? reason}) async {
    moves.add((id: id, stage: stage, reason: reason));
    return Customer(id: id, name: 'Test Lead', lifecycleStage: stage);
  }
}

void main() {
  Widget wrap(CustomerApi api, AppState appState) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        Provider<CustomerApi>.value(value: api),
        // AppShell topbar bell reads these; unauthenticated AppState → no poll timer.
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
      child: MaterialApp(theme: buildAppTheme(), home: const PipelinePage()),
    );
  }

  testWidgets('Pipeline renders all 5 stage columns with the lead, no crash', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = _FakeCustomerApi(ApiClient(AppState()));
    await tester.pumpWidget(wrap(api, AppState()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Lead'), findsWidgets);
    expect(find.text('Opportunity'), findsOneWidget);
    expect(find.text('Won'), findsOneWidget);
    expect(find.text('Test Lead'), findsOneWidget);
    expect(find.text('2d in stage'), findsOneWidget); // Day-19 aging chip
    expect(tester.takeException(), isNull);
  });

  testWidgets('Empty pipeline (all columns 0) renders without crashing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // An API where every stage is empty.
    final api = _EmptyApi(ApiClient(AppState()));
    await tester.pumpWidget(wrap(api, AppState()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.text('No leads in this stage yet'),
      findsWidgets,
    ); // Day-19 T4 copy
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Pipeline loading state shows the branded loader (no overflow), short window',
    (tester) async {
      // The page-load state is now the branded BrandLoader (not grey skeletons).
      await tester.binding.setSurfaceSize(const Size(1280, 380));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _PendingApi(
        ApiClient(AppState()),
      ); // never completes → stays loading
      await tester.pumpWidget(wrap(api, AppState()));
      await tester.pump(); // → loading → BrandLoadingView
      await tester.pump(
        const Duration(milliseconds: 50),
      ); // flush flutter_animate's timer

      expect(find.byType(BrandLoader), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Pipeline FULL column does not overflow on a short window', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1280, 420));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 15 leads in one stage → that column hits the 560 cap; on a 420-tall window
    // the column (~616px) must scroll inside its SingleChildScrollView, not overflow.
    final api = _ManyApi(ApiClient(AppState()));
    await tester.pumpWidget(wrap(api, AppState()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Lead 0'), findsOneWidget);
    expect(
      tester.takeException(),
      isNull,
      reason: 'a tall column must scroll, not overflow, at 420px tall',
    );
  });

  testWidgets('stage-reason dialog keeps Move above the mobile keyboard', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 640);
    addTearDown(() {
      tester.view.resetViewInsets();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final api = _FakeCustomerApi(ApiClient(AppState()));
    await tester.pumpWidget(wrap(api, AppState()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.byTooltip('Move to stage'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move to Lost'));
    await tester.pump(const Duration(milliseconds: 300));

    await tester.tap(find.byType(EditableText).last);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final media = MediaQuery.of(tester.element(find.byType(PipelinePage)));
    expect(media.viewInsets.bottom, 260);
    expect(
      tester.getRect(find.text('Move')).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );
    expect(find.byType(SingleChildScrollView), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Filters (T3): open as an anchored POPOVER on desktop (not a bottom sheet)',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1400, 900);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final api = _FakeCustomerApi(ApiClient(AppState()));
      await tester.pumpWidget(wrap(api, AppState()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      await tester.tap(find.text('Filters'));
      await tester.pumpAndSettle();
      // The filters panel rendered in the popover (its sections are present).
      expect(find.text('ASSIGNED TO'), findsOneWidget);
      expect(find.text('DATE ADDED'), findsOneWidget);
      expect(find.text('Apply filters'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('compact pipeline owns one floating filter trigger', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final api = _FakeCustomerApi(ApiClient(AppState()));
    await tester.pumpWidget(wrap(api, AppState()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    for (final width in [320.0, 360.0, 390.0, 768.0]) {
      tester.view.physicalSize = Size(width, 900);
      tester.binding.handleMetricsChanged();
      await tester.pump();
      expect(find.byType(FilterFab), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.text('Filters'), findsNothing);
      expect(tester.takeException(), isNull);
    }

    await tester.tap(find.byTooltip('Filters'));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('Apply filters'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('pipeline keeps the filter inline at 1024px', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1024, 900);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final api = _FakeCustomerApi(ApiClient(AppState()));
    await tester.pumpWidget(wrap(api, AppState()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.byType(FilterFab), findsNothing);
    expect(find.byType(FloatingActionButton), findsNothing);
    expect(find.text('Filters'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'PipelineFiltersPanel: selecting Me + Apply emits assignedToMe=true (T3)',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetDevicePixelRatio);

      PipelineFilters? applied;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: PipelineFiltersPanel(
                initial: PipelineFilters.none,
                onApply: (f) => applied = f,
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('Me'));
      await tester.pump();
      await tester.tap(find.widgetWithText(FilledButton, 'Apply filters'));
      await tester.pump();

      expect(applied, isNotNull);
      expect(applied!.assignedToMe, isTrue);
      expect(applied!.activeCount, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Perf guard (T5): 500 leads (100/column) render without crashing', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = _BigApi(ApiClient(AppState()));
    await tester.pumpWidget(wrap(api, AppState()));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    // Each column is a bounded, lazily-built ListView, so 500 cards render with no
    // exception or overflow. (Real frame-time perf is validated on a device.)
    expect(tester.takeException(), isNull);
    expect(find.text('Lead'), findsWidgets);
  });

  testWidgets(
    'Pipeline columns are EQUAL height (1-card column == empty columns)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1400, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _FakeCustomerApi(
        ApiClient(AppState()),
      ); // 1 lead in 'lead', 4 empty
      await tester.pumpWidget(wrap(api, AppState()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // Each column's drop zone fills the board height → all 5 are the SAME height
      // (Vipin: a 1-card column must not be shorter than the empty ones).
      final dropZones = find.byType(DragTarget<Customer>);
      expect(dropZones, findsNWidgets(5));
      final h0 = tester.getSize(dropZones.first).height;
      for (var i = 1; i < 5; i++) {
        expect(
          (tester.getSize(dropZones.at(i)).height - h0).abs() < 1.0,
          isTrue,
          reason:
              'every column must be the SAME height (no short/tall unevenness)',
        );
      }
      expect(h0, greaterThan(200), reason: 'columns fill the board height');
      expect(tester.takeException(), isNull);
    },
  );

  // ── the body gutter, one per band (`D-394`) ────────────────────────────────
  //
  // `54:173` pads 28/24, `63:2688` pads 20/24 with **96** reserved below for
  // the filter FAB, and `63:631` pads 16/14. The screen used the app-wide
  // `pageHeaderPadding` above a flat 24 (12 on mobile) below.

  Future<void> pumpPipelineAt(WidgetTester tester, double width) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 1000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      wrap(_FakeCustomerApi(ApiClient(AppState())), AppState()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
  }

  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 20, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets('the pipeline body takes the ${band.gutter} gutter on '
        '${band.name}', (tester) async {
      await pumpPipelineAt(tester, band.width);

      final Padding body = tester.widget<Padding>(find.byKey(pipelineBodyKey));
      final EdgeInsets pad = body.padding as EdgeInsets;
      expect(pad.left, band.gutter);
      expect(pad.right, band.gutter);
      // Only the tablet reserves the FAB's 96; the desktop has no FAB.
      expect(
        pad.bottom,
        band.name == 'tablet' ? 96 : (band.name == 'mobile' ? 14 : 24),
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a board column is 300 wide on both wide bands', (tester) async {
    // `54:184` and its tablet twin are both 300: four of them plus three 16s is
    // 1248 in a 794 tablet body, so the BOARD scrolls rather than the columns
    // narrowing — which is what `300:13636` says in as many words.
    for (final double width in <double>[1280, 834]) {
      await pumpPipelineAt(tester, width);
      final Iterable<SizedBox> columns = tester
          .widgetList<SizedBox>(find.byType(SizedBox))
          .where((SizedBox b) => b.width == 300);
      expect(columns, isNotEmpty, reason: 'no 300-wide column at $width');
      expect(tester.takeException(), isNull);
    }
  });

  // ── G7 reflow (WCAG SC 1.4.10) ─────────────────────────────────────────────
  //
  // Every supported width in `G7.widths` — including the deliberately straddled
  // band edges 599/600 and 1023/1024 — at text scale 1.0 and 1.3.
  //
  // SCOPE, stated so the gap is visible instead of silent: `G7.textScales` also
  // lists **2.0** (SC 1.4.4, 200% text) and this pass does NOT run it. A green
  // result below therefore says nothing whatsoever about the pipeline at 200%
  // text; that needs its own pass.
  const List<double> g7ScalesThisPass = <double>[1.0, 1.3];

  testWidgets('G7 reflow: the pipeline reflows at every supported width', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    // Collected rather than thrown, so one run names every bad combination
    // instead of stopping at the first.
    final report = G7Report();

    for (final double width in G7.widths) {
      for (final double scale in g7ScalesThisPass) {
        tester.view.physicalSize = Size(width, 900);
        tester.binding.handleMetricsChanged();

        // A fresh key per combination: pumping a second tree under the SAME key
        // updates the live one in place, which would keep the previous
        // PipelinePage state (and its finished fetch) and measure a screen that
        // never re-mounted. The new key forces a real mount each time.
        await tester.pumpWidget(
          Builder(
            key: ValueKey<String>('g7-${width.toInt()}-$scale'),
            builder: (context) => MediaQuery(
              // The view's own data (size from physicalSize / dpr 1) with only
              // the text scale overridden.
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(scale)),
              child: wrap(_FakeCustomerApi(ApiClient(AppState())), AppState()),
            ),
          ),
        );
        await tester.pump(); // → loading → BrandLoadingView
        await tester.pump(const Duration(milliseconds: 50)); // flutter_animate
        await tester.pump(); // the fake fetch resolves → the board
        await tester.pump(
          const Duration(milliseconds: 400),
        ); // entrance / AnimatedSwitcher settles, so teardown has no live timer

        final String at = '${width.toInt()}px @ textScale $scale';
        final Object? boom = tester.takeException();
        report.check(boom == null, 'overflow at $at — $boom');

        // Two ways a "clean" run could be worthless, both asserted rather than
        // assumed: a screen that never drew anything, and a text scale that
        // never reached the page.
        report.check(
          find.text('Test Lead').evaluate().isNotEmpty,
          'no lead card rendered at $at — nothing was actually measured',
        );
        final double scaled = MediaQuery.textScalerOf(
          tester.element(find.byType(PipelinePage)),
        ).scale(10);
        report.check(
          (scaled - 10 * scale).abs() < 1e-9,
          'textScale $scale never reached the page at $at '
          '(10px scaled to $scaled)',
        );
      }
    }

    expect(report.passed, isTrue, reason: report.toString());
  });
}

class _EmptyApi extends CustomerApi {
  _EmptyApi(super.client);
  @override
  Future<({List<Customer> items, int total})> listStage(
    String stage, {
    int cap = 100,
    String? assignedTo,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
  }) async => (items: const <Customer>[], total: 0);
}

/// listStage never resolves → PipelinePage stays on its loading skeleton, so a
/// test can assert the SKELETON (not the loaded board) doesn't overflow.
class _PendingApi extends CustomerApi {
  _PendingApi(super.client);
  @override
  Future<({List<Customer> items, int total})> listStage(
    String stage, {
    int cap = 100,
    String? assignedTo,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
  }) => Completer<({List<Customer> items, int total})>().future; // never completes
}

/// 15 leads in the 'lead' stage → that column hits the 560 cap, so a short
/// window must scroll the column rather than overflow it.
class _ManyApi extends CustomerApi {
  _ManyApi(super.client);
  @override
  Future<({List<Customer> items, int total})> listStage(
    String stage, {
    int cap = 100,
    String? assignedTo,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
  }) async {
    if (stage == 'lead') {
      return (
        items: List<Customer>.generate(
          15,
          (i) => Customer(
            id: 'c$i',
            name: 'Lead $i',
            lifecycleStage: 'lead',
            phone: '90000000${i % 10}',
            city: 'City',
          ),
        ),
        total: 15,
      );
    }
    return (items: const <Customer>[], total: 0);
  }
}

/// 100 leads in EVERY stage → 500 cards, to guard against a large-data crash /
/// overflow on the board (Day-19 T5 perf guard).
class _BigApi extends CustomerApi {
  _BigApi(super.client);
  @override
  Future<({List<Customer> items, int total})> listStage(
    String stage, {
    int cap = 100,
    String? assignedTo,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? source,
  }) async {
    return (
      items: List<Customer>.generate(
        100,
        (i) => Customer(
          id: '$stage-$i',
          name: '$stage lead $i',
          lifecycleStage: stage,
          phone: '90000000${i % 10}',
          city: 'City',
          stageEnteredAt: DateTime.now().subtract(Duration(days: i % 6)),
        ),
      ),
      total: 100,
    );
  }
}
