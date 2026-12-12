import 'package:anvatrix_crm/widgets/anv_window_tabs.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the in-page tab strip.
///
/// Measured from Tasks `55:85` — strip `288:14456`, active `288:14457`, resting
/// `288:14459` — and confirmed identical in `289:9228` (dark), `289:13581`
/// (tablet) and `289:14822` (mobile).
void main() {
  Future<void> pump(
    WidgetTester tester, {
    int selected = 0,
    ValueChanged<int>? onSelected,
    double width = 900,
    Brightness brightness = Brightness.light,
    List<int?>? counts,
  }) {
    tester.view.physicalSize = Size(width, 400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    return tester.pumpWidget(
      AnvPreview(
        brightness: brightness,
        size: Size(width, 400),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: AnvWindowTabs(
              tabs: const <String>['Today', 'Overdue', 'Upcoming'],
              selected: selected,
              onSelected: onSelected ?? (_) {},
              counts: counts,
            ),
          ),
        ),
      ),
    );
  }

  TextStyle styleOf(WidgetTester tester, String label) =>
      tester.widget<Text>(find.text(label)).style!;

  testWidgets('the strip is 42 tall, whatever the labels are', (tester) async {
    await pump(tester);
    expect(tester.getSize(find.byType(AnvWindowTabs)).height, 42);
  });

  testWidgets('the active tab is 14 BOLD and the resting ones 14 Medium', (
    tester,
  ) async {
    await pump(tester);
    expect(styleOf(tester, 'Today').fontSize, 14);
    expect(styleOf(tester, 'Today').fontWeight, FontWeight.w700);
    expect(styleOf(tester, 'Overdue').fontWeight, FontWeight.w500);
    // `label/md` is Medium, so only the ACTIVE tab overrides the token.
    expect(AnvType.labelMd.fontWeight, FontWeight.w500);
  });

  testWidgets('the active tab takes nav/active-fg and the rest text/secondary', (
    tester,
  ) async {
    await pump(tester);
    final AnvColors c = tester.element(find.byType(AnvWindowTabs)).anv.colors;
    expect(styleOf(tester, 'Today').color, c.navActiveFg);
    expect(styleOf(tester, 'Overdue').color, c.textSecondary);
    expect(styleOf(tester, 'Upcoming').color, c.textSecondary);
  });

  testWidgets('only the active tab carries the 2.5px underline', (tester) async {
    await pump(tester, selected: 1);
    final AnvColors c = tester.element(find.byType(AnvWindowTabs)).anv.colors;

    BorderSide underlineUnder(String label) {
      final BoxDecoration d =
          tester
                  .widget<DecoratedBox>(
                    find
                        .ancestor(
                          of: find.text(label),
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      return (d.border! as Border).bottom;
    }

    expect(underlineUnder('Overdue').color, c.navActiveFg);
    expect(underlineUnder('Overdue').width, 2.5);
    // Drawn, but transparent — so the label does not shift by 2.5px when a tab
    // becomes active.
    expect(underlineUnder('Today').color, Colors.transparent);
    expect(underlineUnder('Today').width, 2.5);
  });

  testWidgets('the strip rules its own bottom, under every tab', (tester) async {
    await pump(tester);
    final AnvColors c = tester.element(find.byType(AnvWindowTabs)).anv.colors;
    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvWindowTabs),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    final BorderSide rule = (d.border! as Border).bottom;
    expect(rule.color, c.borderSubtle);
    expect(rule.width, 1);
  });

  testWidgets('a tab is padded 14 at the sides and 10 above its label', (
    tester,
  ) async {
    await pump(tester);
    final Rect strip = tester.getRect(find.byType(AnvWindowTabs));
    final Rect label = tester.getRect(find.text('Today'));
    expect(label.left - strip.left, 14);
    expect(label.top - strip.top, 10);
  });

  testWidgets('the tabs sit 4 apart and hug their labels', (tester) async {
    await pump(tester);
    final Rect today = tester.getRect(find.text('Today'));
    final Rect overdue = tester.getRect(find.text('Overdue'));
    // 14 of right pad + 4 of gap + 14 of left pad between the two labels.
    expect(overdue.left - today.right, 14 + 4 + 14);
  });

  testWidgets('the strip scrolls rather than overflowing a narrow slot', (
    tester,
  ) async {
    // Three tabs come to 261 at the frame's own widths, but the test font takes
    // them to 372 — and a 358 slot is what Tasks gives them at 390. A Row would
    // have thrown; this must not.
    await pump(tester, width: 200);
    expect(tester.takeException(), isNull);
    expect(
      find.descendant(
        of: find.byType(AnvWindowTabs),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    // …and the rule still spans the whole slot, not just the scrolled content.
    expect(tester.getSize(find.byType(AnvWindowTabs)).width, 200);
  });

  testWidgets('tapping a resting tab reports its index, once', (tester) async {
    final List<int> taps = <int>[];
    await pump(tester, onSelected: taps.add);
    await tester.tap(find.text('Upcoming'));
    await tester.pump();
    expect(taps, <int>[2]);
  });

  testWidgets('the active tab is announced as selected, the others are not', (
    tester,
  ) async {
    await pump(tester, selected: 2);
    final SemanticsHandle handle = tester.ensureSemantics();
    // Asserted flag by flag rather than with matchesSemantics, which requires
    // declaring every action a node happens to carry — InkWell adds focus, and
    // a test that lists them all breaks on an unrelated Material change.
    bool selectedOf(String label) => tester
        .getSemantics(find.text(label))
        .hasFlag(SemanticsFlag.isSelected);
    expect(selectedOf('Upcoming'), isTrue);
    expect(selectedOf('Today'), isFalse);
    expect(selectedOf('Overdue'), isFalse);
    expect(
      tester.getSemantics(find.text('Upcoming')).hasFlag(SemanticsFlag.isButton),
      isTrue,
    );
    handle.dispose();
  });

  // ── the count badge (`D-389`) ─────────────────────────────────────────────

  testWidgets('a strip with no counts draws no badges at all', (tester) async {
    await pump(tester);
    // Tasks `288:14456` carries none; nothing may appear by default.
    expect(find.text('61'), findsNothing);
    expect(tester.getSize(find.byType(AnvWindowTabs)).height, 42);
  });

  testWidgets('a count badge is 18 tall and rides beside its label', (
    tester,
  ) async {
    await pump(tester, counts: const <int?>[61, 34, 11]);
    expect(find.text('61'), findsOneWidget);
    expect(find.text('34'), findsOneWidget);
    expect(find.text('11'), findsOneWidget);

    // `280:1940` — 18 tall, and the gap to the label is 0: they touch, and the
    // badge's own 6 of padding is the only separation.
    final Rect badge = tester.getRect(
      find.ancestor(
        of: find.text('61'),
        matching: find.byType(DecoratedBox),
      ).first,
    );
    expect(badge.height, 18);
    final Rect label = tester.getRect(find.text('Today'));
    expect(badge.left - label.right, 0);
    // …and the strip is still exactly 42 tall with a badge in it.
    expect(tester.getSize(find.byType(AnvWindowTabs)).height, 42);
  });

  testWidgets('the badge does NOT follow the active tab', (tester) async {
    await pump(tester, counts: const <int?>[61, 34, 11]);
    final AnvColors c = tester.element(find.byType(AnvWindowTabs)).anv.colors;
    // `280:1944` — on the ACTIVE tab the label turns nav/active-fg while the
    // badge stays text/secondary on bg/hover. Two different bindings, read off
    // the node rather than assumed to match.
    expect(styleOf(tester, 'Today').color, c.navActiveFg);
    expect(styleOf(tester, '61').color, c.textSecondary);
    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find.ancestor(
                    of: find.text('61'),
                    matching: find.byType(DecoratedBox),
                  ).first,
                )
                .decoration
            as BoxDecoration;
    expect(d.color, c.bgHover);
  });

  testWidgets('a null entry drops one badge and leaves the others', (
    tester,
  ) async {
    await pump(tester, counts: const <int?>[61, null, 11]);
    expect(find.text('61'), findsOneWidget);
    expect(find.text('11'), findsOneWidget);
    // The middle tab keeps its label and loses only the badge.
    expect(find.text('Overdue'), findsOneWidget);
    expect(find.text('34'), findsNothing);
  });

  testWidgets('it renders in dark without borrowing a light colour', (
    tester,
  ) async {
    await pump(tester, brightness: Brightness.dark);
    final AnvColors dark = tester
        .element(find.byType(AnvWindowTabs))
        .anv
        .colors;
    expect(styleOf(tester, 'Today').color, dark.navActiveFg);
    expect(styleOf(tester, 'Overdue').color, dark.textSecondary);
  });
}
