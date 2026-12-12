import 'package:anvatrix_crm/widgets/anv_task_item.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the task item.
///
/// Measured from Tasks tablet `66:1145` (items `66:1191`…, shell `66:1186`) and
/// mobile `65:1060` (`65:1067`, `65:1094`).
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 390,
    Brightness brightness = Brightness.light,
  }) {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    return tester.pumpWidget(
      AnvPreview(
        brightness: brightness,
        size: Size(width, 600),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    );
  }

  Widget item({
    bool done = false,
    bool overdue = false,
    bool busy = false,
    bool boxed = true,
    bool ruled = false,
    String? subtitle = 'Lead: Kavitha Balasubramanian',
    VoidCallback? onToggle,
  }) => AnvTaskItem(
    title: 'Call back Kavitha Balasubramanian',
    subtitle: subtitle,
    meta: 'Call · 29-Aug-2026, 09:30 AM · Created 25-Aug-2026, 10:30 AM',
    done: done,
    overdue: overdue,
    busy: busy,
    boxed: boxed,
    ruled: ruled,
    onToggle: onToggle ?? () {},
  );

  TextStyle styleOf(WidgetTester tester, String text) =>
      tester.widget<Text>(find.text(text)).style!;

  const String kMeta =
      'Call · 29-Aug-2026, 09:30 AM · Created 25-Aug-2026, 10:30 AM';
  const String kTitle = 'Call back Kavitha Balasubramanian';

  testWidgets('the three lines take three different type roles', (tester) async {
    await pump(tester, item());
    expect(styleOf(tester, kTitle).fontSize, 14); // label/md
    expect(styleOf(tester, kTitle).fontWeight, FontWeight.w600);
    expect(styleOf(tester, 'Lead: Kavitha Balasubramanian').fontSize, 12);
    expect(
      styleOf(tester, 'Lead: Kavitha Balasubramanian').fontWeight,
      FontWeight.w600,
    );
    expect(styleOf(tester, kMeta).fontSize, 12);
    expect(styleOf(tester, kMeta).fontWeight, FontWeight.w400);
    // label/md is Medium and caption is Regular, so title and subtitle both
    // override and the resting meta line does not.
    expect(AnvType.labelMd.fontWeight, FontWeight.w500);
    expect(AnvType.caption.fontWeight, FontWeight.w400);
  });

  testWidgets('overdue turns the meta line red and semibold, nothing else', (
    tester,
  ) async {
    await pump(tester, item(overdue: true));
    final AnvColors c = tester.element(find.byType(AnvTaskItem)).anv.colors;
    expect(styleOf(tester, kMeta).color, c.statusDangerFg);
    expect(styleOf(tester, kMeta).fontWeight, FontWeight.w600);
    // "Overdue is carried by the red, semibold meta line alone" — the title and
    // the lead line are untouched, and there is no chip.
    expect(styleOf(tester, kTitle).color, c.textPrimary);
    expect(find.byType(Icon), findsOneWidget); // the toggle, and only it
  });

  testWidgets('overdue uses status/danger/fg — NOT the fill token', (
    tester,
  ) async {
    // In light the two resolve to the same #C02626, so light cannot tell them
    // apart. Dark can: action/danger/bg is 3.26:1 on bg/surface and
    // status/danger/fg is 13.85:1 (`D-388`).
    await pump(tester, item(overdue: true), brightness: Brightness.dark);
    final AnvColors dark = tester.element(find.byType(AnvTaskItem)).anv.colors;
    expect(styleOf(tester, kMeta).color, dark.statusDangerFg);
    expect(styleOf(tester, kMeta).color, isNot(dark.actionDangerBg));
  });

  testWidgets('done strikes the title through and greens the circle', (
    tester,
  ) async {
    await pump(tester, item(done: true));
    final AnvColors c = tester.element(find.byType(AnvTaskItem)).anv.colors;
    expect(styleOf(tester, kTitle).decoration, TextDecoration.lineThrough);
    final Icon icon = tester.widget<Icon>(find.byType(Icon));
    expect(icon.icon, Icons.check_circle_rounded);
    expect(icon.color, c.actionSuccessBg);
  });

  testWidgets('a done AND overdue task is not shown as overdue', (tester) async {
    await pump(tester, item(done: true, overdue: true));
    final AnvColors c = tester.element(find.byType(AnvTaskItem)).anv.colors;
    // Completing a late task ends the lateness; a red line on a struck-through
    // title would be reporting a state the record no longer has.
    expect(styleOf(tester, kMeta).color, c.textSecondary);
    expect(styleOf(tester, kMeta).fontWeight, FontWeight.w400);
  });

  testWidgets('in flight the circle becomes a 22px spinner and stops tapping', (
    tester,
  ) async {
    final List<int> taps = <int>[];
    await pump(tester, item(busy: true, onToggle: () => taps.add(1)));
    expect(find.byType(Icon), findsNothing);
    final Size spinner = tester.getSize(
      find.byType(CircularProgressIndicator),
    );
    expect(spinner.width, 22);
    expect(spinner.height, 22);
    // The slot keeps the circle's 24 so the text below does not jump. Scoped by
    // predicate: an unscoped ancestor search walks out to the harness's own box.
    expect(
      tester.getSize(
        find.descendant(
          of: find.byType(AnvTaskItem),
          matching: find.byWidgetPredicate(
            (Widget w) => w is SizedBox && w.width == 24 && w.height == 24,
          ),
        ),
      ),
      const Size(24, 24),
    );
    await tester.tap(find.byType(CircularProgressIndicator));
    await tester.pump();
    expect(taps, isEmpty);
  });

  testWidgets('tapping the circle toggles once', (tester) async {
    final List<int> taps = <int>[];
    await pump(tester, item(onToggle: () => taps.add(1)));
    await tester.tap(find.byType(Icon));
    await tester.pump();
    expect(taps, <int>[1]);
  });

  testWidgets('a task with no lead drops the line entirely', (tester) async {
    await pump(tester, item(subtitle: null));
    expect(find.textContaining('Lead:'), findsNothing);
    // …and the item gets shorter, rather than keeping an empty slot.
    final double withoutLead = tester.getSize(find.byType(AnvTaskItem)).height;
    await pump(tester, item());
    expect(tester.getSize(find.byType(AnvTaskItem)).height,
        greaterThan(withoutLead));
  });

  testWidgets('boxed is a card at 14 side padding; bare is a row at 16', (
    tester,
  ) async {
    await pump(tester, item());
    Rect box = tester.getRect(find.byType(AnvTaskItem));
    Rect icon = tester.getRect(find.byType(Icon));
    expect(icon.left - box.left, 14);
    final BoxDecoration card =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvTaskItem),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(card.borderRadius, BorderRadius.circular(12));

    await pump(tester, item(boxed: false), width: 800);
    box = tester.getRect(find.byType(AnvTaskItem));
    icon = tester.getRect(find.byType(Icon));
    expect(icon.left - box.left, 16);
    // A bare row carries no card at all.
    expect(
      find.descendant(
        of: find.byType(AnvTaskItem),
        matching: find.byType(DecoratedBox),
      ),
      findsNothing,
    );
  });

  testWidgets('a ruled row draws a 1px bottom rule and no other side', (
    tester,
  ) async {
    await pump(tester, item(boxed: false, ruled: true), width: 800);
    final AnvColors c = tester.element(find.byType(AnvTaskItem)).anv.colors;
    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvTaskItem),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    final Border b = d.border! as Border;
    expect(b.bottom.color, c.borderSubtle);
    expect(b.bottom.width, 1);
    expect(b.top, BorderSide.none);
  });

  testWidgets('the shell rounds its corners and clips its rows to them', (
    tester,
  ) async {
    await pump(
      tester,
      AnvTaskShell(
        children: <Widget>[
          item(boxed: false, ruled: true),
          item(boxed: false),
        ],
      ),
      width: 800,
    );
    final AnvColors c = tester.element(find.byType(AnvTaskShell)).anv.colors;
    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvTaskShell),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(d.borderRadius, BorderRadius.circular(12));
    expect(d.color, c.bgSurface);
    // Without the clip a row's own fill would square off the shell's corners.
    expect(
      find.descendant(
        of: find.byType(AnvTaskShell),
        matching: find.byType(ClipRRect),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the toggle announces what it will do, and its state', (
    tester,
  ) async {
    final SemanticsHandle handle = tester.ensureSemantics();
    await pump(tester, item());
    expect(find.bySemanticsLabel('Complete task'), findsOneWidget);
    await pump(tester, item(done: true));
    expect(find.bySemanticsLabel('Reopen task'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('it renders in dark without borrowing a light colour', (
    tester,
  ) async {
    await pump(tester, item(), brightness: Brightness.dark);
    final AnvColors dark = tester.element(find.byType(AnvTaskItem)).anv.colors;
    expect(styleOf(tester, kTitle).color, dark.textPrimary);
    expect(styleOf(tester, kMeta).color, dark.textSecondary);
  });
}
