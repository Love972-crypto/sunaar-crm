import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/custom_field_def.dart';
import 'package:anvatrix_crm/models/customer.dart';
import 'package:anvatrix_crm/models/stage_event.dart';
import 'package:anvatrix_crm/models/task.dart';
import 'package:anvatrix_crm/pages/app/customer_detail_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/widgets/anv_record_card.dart';
import 'package:anvatrix_crm/widgets/app_side_sheet.dart';

import 'support/g7_harness.dart';

/// A fake API that returns one fully-populated lead detail. The values matter:
/// score + lifecycleStage + temperature are all non-null so the colourful
/// StatBox Row in the header actually builds — that Row is what used to throw
/// "BoxConstraints forces an infinite height" before it was wrapped in an
/// IntrinsicHeight. (Regression guard for the side-sheet open crash.)
class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(super.client, {required this.detail});

  final CustomerDetail detail;

  @override
  Future<CustomerDetail> getDetail(String id) async => detail;

  @override
  Future<List<CustomFieldDef>> fetchFieldDefs() async => const [];
}

class _DisposeProbe extends StatefulWidget {
  const _DisposeProbe({required this.child, required this.onDispose});

  final Widget child;
  final VoidCallback onDispose;

  @override
  State<_DisposeProbe> createState() => _DisposeProbeState();
}

class _DisposeProbeState extends State<_DisposeProbe> {
  @override
  void dispose() {
    widget.onDispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

CustomerDetail _detail({
  int? score,
  String? temperature,
  String? gender,
  DateTime? dob,
  DateTime? doa,
  String? maritalStatus,
}) => CustomerDetail(
  customer: Customer(
    id: 'c1',
    name: 'Anita Sharma',
    email: 'anita@example.com',
    phone: '+919876543210',
    city: 'Pune',
    lifecycleStage: 'opportunity',
    score: score,
    // The explainer only draws when the server sent a breakdown; without one
    // `scoreReasons` is empty and `_scoreWhy` correctly renders nothing.
    scoreBreakdown: score == null
        ? null
        : const <String, dynamic>{
            'components': <String, dynamic>{
              'recency': <String, dynamic>{'points': 20},
              'source': <String, dynamic>{'points': 14},
            },
          },
    temperature: temperature,
    notes: 'Interested in a 3BHK near Baner.',
    gender: gender,
    dob: dob,
    doa: doa,
    maritalStatus: maritalStatus,
  ),
  tasks: const [
    Task(id: 't1', title: 'Call back about the 3BHK', type: 'call'),
  ],
  history: [
    StageEvent(
      reason: 'Qualified after site visit',
      changedAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    ),
  ],
);

void main() {
  Widget wrap(
    CustomerApi api, {
    VoidCallback? onChanged,
    double textScale = 1.0,
    int initialTabIndex = 0,
  }) {
    final Widget page = CustomerDetailPage(
      id: 'c1',
      inSheet: true,
      onChanged: onChanged,
      initialTabIndex: initialTabIndex,
    );
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: AppState()),
        ChangeNotifierProvider<LoadingController>(
          create: (_) => LoadingController(),
        ),
        Provider<CustomerApi>.value(value: api),
      ],
      child: MaterialApp(
        theme: buildAppTheme(),
        // MaterialApp re-inserts its own MediaQuery from the view, so an OUTER
        // MediaQuery would be thrown away. The scale has to be applied below it.
        home: Builder(
          builder: (context) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: page,
          ),
        ),
      ),
    );
  }

  testWidgets(
    'Customer detail opens in a sheet-width frame without an infinite-height crash',
    (tester) async {
      // 432 px wide = the exact narrow side-sheet width from the crash report,
      // where the header Row sat under an unbounded-height scroll view.
      await tester.binding.setSurfaceSize(const Size(432, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _FakeCustomerApi(
        ApiClient(AppState()),
        detail: _detail(score: 82, temperature: 'warm'),
      );
      await tester.pumpWidget(wrap(api));
      await tester.pump(); // resolve the getDetail future
      await tester.pump(const Duration(milliseconds: 50));

      // The crash manifested during layout, so the decisive assertion is that
      // no exception was thrown while building the header.
      expect(tester.takeException(), isNull);
      // And the colourful stat boxes actually rendered. (These labels also
      // appear in the Profile tab, so assert "at least one", not "exactly one".)
      expect(find.text('Anita Sharma'), findsWidgets);
      expect(
        find.text('Lead score'),
        findsWidgets,
      ); // D166 renamed 'AI score' → 'Lead score'
      expect(find.text('Stage'), findsWidgets);
      expect(find.text('Temp.'), findsWidgets);
    },
  );

  testWidgets(
    'Customer detail with null score/temperature still renders (no crash)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(480, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final api = _FakeCustomerApi(
        ApiClient(AppState()),
        detail: _detail(score: null, temperature: null),
      );
      await tester.pumpWidget(wrap(api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(tester.takeException(), isNull);
      // The header still renders with the null-value fallbacks in place.
      expect(find.text('Anita Sharma'), findsWidgets);
      expect(
        find.text('Lead score'),
        findsWidgets,
      ); // D166 renamed 'AI score' → 'Lead score'
    },
  );

  testWidgets('Personal card shows gender/DOB/marital/anniversary when set', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(480, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final api = _FakeCustomerApi(
      ApiClient(AppState()),
      detail: _detail(
        score: 70,
        gender: 'male',
        dob: DateTime(2000, 12, 31),
        doa: DateTime(2025, 1, 1),
        maritalStatus: 'married',
      ),
    );
    await tester.pumpWidget(wrap(api));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('Gender'), findsOneWidget);
    expect(find.text('Male'), findsWidgets);
    expect(find.text('Date of birth'), findsOneWidget);
    expect(find.text('31-Dec-2000'), findsOneWidget);
    expect(find.text('Marital status'), findsOneWidget);
    expect(find.text('Married'), findsWidgets);
    expect(find.text('Anniversary'), findsOneWidget);
    expect(find.text('01-Jan-2025'), findsOneWidget);
  });

  testWidgets(
    'detail page accepts an onChanged callback and renders (B wiring)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(480, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      var called = 0;
      final api = _FakeCustomerApi(
        ApiClient(AppState()),
        detail: _detail(score: 50),
      );
      await tester.pumpWidget(wrap(api, onChanged: () => called++));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      // The new onChanged param doesn't break the tree; it's not auto-fired on a
      // plain view (only on an in-sheet edit/task success).
      expect(tester.takeException(), isNull);
      expect(called, 0);
      expect(find.text('Anita Sharma'), findsWidgets);
    },
  );

  testWidgets('add-task sheet keeps its submit action above the keyboard', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(() {
      tester.view.resetViewInsets();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final api = _FakeCustomerApi(
      ApiClient(AppState()),
      detail: _detail(score: 50),
    );
    await tester.pumpWidget(wrap(api));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    expect(find.text('Add task'), findsOneWidget);
    await tester.tap(find.text('Add task').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.byType(EditableText).last);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final submit = find.text('Add task').last;
    final media = MediaQuery.of(
      tester.element(find.byType(CustomerDetailPage)),
    );
    expect(
      tester.getRect(submit).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );
    expect(find.byType(SingleChildScrollView), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'WhatsApp from the detail sheet closes the sheet before pushing chat',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final appState = AppState();
      final api = _FakeCustomerApi(
        ApiClient(appState),
        detail: _detail(score: 82, temperature: 'warm'),
      );
      var sheetDisposed = false;
      var chatBuiltAfterSheetDisposed = false;
      late final GoRouter router;
      router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => Scaffold(
              body: Center(
                child: FilledButton(
                  onPressed: () => showAppSideSheet<void>(
                    context,
                    child: _DisposeProbe(
                      onDispose: () => sheetDisposed = true,
                      child: const CustomerDetailPage(id: 'c1', inSheet: true),
                    ),
                  ),
                  child: const Text('Open lead'),
                ),
              ),
            ),
          ),
          GoRoute(
            path: '/app/leads/:id/conversation',
            builder: (context, state) {
              chatBuiltAfterSheetDisposed = sheetDisposed;
              return const Scaffold(body: Text('Conversation route'));
            },
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppState>.value(value: appState),
            Provider<CustomerApi>.value(value: api),
          ],
          child: MaterialApp.router(
            theme: buildAppTheme(),
            routerConfig: router,
          ),
        ),
      );

      await tester.tap(find.text('Open lead'));
      await tester.pumpAndSettle();
      await tester.pump();
      expect(find.text('WhatsApp'), findsOneWidget);

      await tester.tap(find.text('WhatsApp'));
      await tester.pumpAndSettle();

      expect(sheetDisposed, isTrue);
      expect(chatBuiltAfterSheetDisposed, isTrue);
      expect(find.text('Conversation route'), findsOneWidget);
      expect(find.byTooltip('Close'), findsNothing);
    },
  );

  // ── Customer 360 on the record card (`D-391`) ──────────────────────────────
  //
  // `55:489` pads 28/20/28/24 at gap 16, `63:2849` pads 20/20/20/24 at gap 16
  // and `65:1149` pads 16/14 at gap 12. The profile tab used a flat
  // `EdgeInsets.all(24)` on every band.

  Future<void> pumpAt(
    WidgetTester tester,
    double width, {
    double textScale = 1.0,
    CustomerDetail? detail,
    int tabIndex = 0,
    double viewHeight = 1400,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = Size(width, viewHeight);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final api = _FakeCustomerApi(
      ApiClient(AppState()),
      detail: detail ?? _detail(score: 82, temperature: 'warm'),
    );
    await tester.pumpWidget(
      wrap(api, textScale: textScale, initialTabIndex: tabIndex),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
  }

  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 20, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets(
      'the profile body takes the ${band.gutter} gutter on ${band.name}',
      (tester) async {
        await pumpAt(tester, band.width);

        final ListView body = tester.widget<ListView>(
          find.byKey(customer360BodyKey),
        );
        expect((body.padding! as EdgeInsets).left, band.gutter);
        expect((body.padding! as EdgeInsets).right, band.gutter);
        expect(
          (body.padding! as EdgeInsets).top,
          band.name == 'mobile' ? 14 : 20,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('the facts are on AnvRecordCard, not the legacy shadowed box', (
    tester,
  ) async {
    await pumpAt(tester, 1280);

    // The old card was a Container with `AppShadow.sm` in light mode. The
    // frames draw a 1px `border/subtle` on both bands and no elevation on
    // either, so the shadow was an invention the contract never carried.
    expect(find.byType(AnvRecordCard), findsWidgets);
    expect(find.byType(AnvRecordRowLine), findsWidgets);
    expect(find.text('Phone'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the card takes the compact flag from the band, not the sheet', (
    tester,
  ) async {
    // The page opens inside a side sheet as well as at its own route, and
    // `AppSideSheet` does not override MediaQuery — so a sheet-width window on
    // a desktop is still the desktop band, and must keep the desktop card.
    // 700 is the decisive one: the contract calls 600-1023 TABLET while
    // `Responsive.tablet` is 900, so `context.isCompact` says compact there and
    // the contract says it is not. 1280 and 390 alone cannot tell the two apart.
    for (final (double width, bool compact) in const <(double, bool)>[
      (1280, false),
      (700, false),
      (390, true),
    ]) {
      await pumpAt(tester, width);
      final AnvRecordCard card = tester.widget<AnvRecordCard>(
        find.byType(AnvRecordCard).first,
      );
      expect(
        card.compact,
        compact,
        reason:
            'at ${width.toInt()} the card should '
            '${compact ? '' : 'not '}be compact',
      );
    }
  });

  testWidgets('the score explainer is 12/Semi Bold, not the old 11px', (
    tester,
  ) async {
    await pumpAt(tester, 1280);

    // 11 is a size the type scale does not carry at all; `288:13820` is
    // `caption` 12/16 at Semi Bold on `text/tertiary`.
    expect(find.byType(AnvRecordWhy), findsOneWidget);
    final TextStyle head = tester
        .widget<Text>(find.text('Why this score?'))
        .style!;
    expect(head.fontSize, 12);
    expect(head.fontWeight, FontWeight.w600);
  });

  testWidgets('every value in a card starts at the same x', (tester) async {
    await pumpAt(tester, 1280);

    // The whole point of the FIXED 110 label column, on the real screen and
    // not just in the widget test: "Temperature" and "City" are very different
    // lengths and both sit in the first card.
    Rect valueOf(String text) => tester.getRect(
      find.descendant(
        of: find.byType(AnvRecordRowLine),
        matching: find.text(text),
      ),
    );
    // Scoped to the card: the header's own StatBox row prints "Warm" too, and
    // an unscoped finder would compare a card value with a header chip.
    expect(valueOf('Pune').left, valueOf('Warm').left);
  });

  // ── G7 reflow — SC 1.4.10 ─────────────────────────────────────────────────
  //
  // Every width in `G7.widths` (320 … 2560, with 599/600 and 1023/1024
  // straddling the band edges) at text scale 1.0 and 1.3.
  //
  // 2.0 IS DELIBERATELY NOT RUN. `G7.textScales` carries it and this pass skips
  // it on purpose — 200% is out of scope here, so a green run below says nothing
  // whatsoever about SC 1.4.4 at 200% on this screen. The omission is written
  // down rather than hidden inside a shorter list.
  const List<double> reflowScales = <double>[1.0, 1.3];

  // The fullest profile the fakes can produce: score (so the header score chip
  // and the "Why this score?" explainer draw) plus every personal field (so the
  // second card exists). An empty screen cannot overflow.
  CustomerDetail fullDetail() => _detail(
    score: 82,
    temperature: 'warm',
    gender: 'male',
    dob: DateTime(2000, 12, 31),
    doa: DateTime(2025, 1, 1),
    maritalStatus: 'married',
  );

  // `TabBarView` builds its pages on demand, so pumping the screen once only
  // ever lays out the Profile tab — a green run there says nothing about the
  // other three. `initialTabIndex` is the page's own seam for opening straight
  // onto a tab, so each one gets its own fresh tree rather than a tap that would
  // miss an off-screen label on the scrollable TabBar at 320px.
  //
  // Calls (index 3) is NOT covered: `CallsTab` resolves a `CallLogApi` from the
  // provider tree and this file's fakes do not supply one. Adding that fake is
  // real work, not a one-liner, so it is left undone and said out loud here
  // rather than quietly folded into a "the screen reflows" claim.
  for (final (int index, String tab) in const <(int, String)>[
    (0, 'Profile'),
    (1, 'Tasks'),
    (2, 'History'),
  ]) {
    testWidgets(
      'G7 reflow — customer 360 $tab tab at every width, textScale 1.0 and 1.3',
      (tester) async {
        final report = G7Report();

        for (final double width in G7.widths) {
          for (final double scale in reflowScales) {
            // Unmount first. Flutter reports a RenderFlex overflow ONCE per
            // render object lifetime, and re-pumping the same widget types
            // reuses those render objects — so without this teardown an
            // overflow at 375px could be swallowed because the same Row already
            // reported at 320px. Verified by deliberately breaking it: with the
            // teardown a 100px probe reports at BOTH scales, without it only the
            // first.
            await tester.pumpWidget(const SizedBox.shrink());
            await pumpAt(
              tester,
              width,
              textScale: scale,
              detail: fullDetail(),
              tabIndex: index,
              // A REALISTIC height, not the 1400 the older tests use. The page
              // body is a non-scrollable Column (header + TabBar + Expanded), so
              // a 1400-tall 320px "phone" leaves so much vertical room that a
              // vertical overflow could never show. 640/900 are the heights the
              // supported widths actually ship at.
              viewHeight: width < 600 ? 640 : 900,
            );
            // The sheet chrome animates its keyboard padding (AnimatedPadding,
            // 180ms) and the tab indicator settles; pump past both so the
            // binding does not fail teardown with "A Timer is still pending".
            await tester.pump(const Duration(milliseconds: 200));
            await tester.pump(const Duration(milliseconds: 200));

            final Object? boom = tester.takeException();
            report.check(
              boom == null,
              'customer-360 $tab: overflow at ${width.toInt()}px, '
              'textScale $scale — $boom',
            );
          }
        }

        // Sanity: the tab really was built, so a green report is a real pass and
        // not an empty tree that could not overflow.
        expect(find.text('Anita Sharma'), findsWidgets);
        expect(
          find.text(switch (index) {
            0 => 'Phone', // profile card's first row
            1 => 'Add task', // tasks tab's own button
            _ => 'Lead created', // history tab's terminal timeline row
          }),
          findsWidgets,
          reason: 'the $tab tab did not actually render its own content',
        );
        expect(report.checks, G7.widths.length * reflowScales.length);
        expect(report.passed, isTrue, reason: report.toString());
      },
    );
  }
}
