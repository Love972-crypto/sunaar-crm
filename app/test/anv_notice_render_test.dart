import 'package:anvatrix_crm/widgets/anv_notice.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the Inline notice (`136:202`).
///
/// Like the state block's, every number compared here is read from
/// `AnvComponentGeometry`, so a hand-authored value in `anv_notice.dart` fails
/// and a re-measurement moves both sides together.
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    Brightness brightness = Brightness.light,
  }) => tester.pumpWidget(
    AnvPreview(
      brightness: brightness,
      child: Center(child: child),
    ),
  );

  /// DecoratedBox + Padding, not Container: the stroke is `strokeAlign: INSIDE`
  /// on all four variants, and Container's border would add 2px per axis.
  BoxDecoration box(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find
                    .descendant(
                      of: find.byType(AnvNotice),
                      matching: find.byType(DecoratedBox),
                    )
                    .first,
              )
              .decoration
          as BoxDecoration;

  EdgeInsets pad(WidgetTester tester) =>
      tester
              .widget<Padding>(
                find
                    .descendant(
                      of: find.byType(AnvNotice),
                      matching: find.byType(Padding),
                    )
                    .first,
              )
              .padding
          as EdgeInsets;

  /// The 8px dot — now the only Container in the tree.
  Container dot(WidgetTester tester) => tester.widget<Container>(
    find
        .descendant(
          of: find.byType(AnvNotice),
          matching: find.byType(Container),
        )
        .first,
  );

  testWidgets('all four tones render in both modes without throwing', (
    tester,
  ) async {
    expect(AnvNoticeTone.values.length, 4);
    for (final Brightness b in Brightness.values) {
      for (final AnvNoticeTone t in AnvNoticeTone.values) {
        await pump(
          tester,
          AnvNotice(
            tone: t,
            title: 'Title ${t.name}',
            message: 'A second line for ${t.name}.',
            actionLabel: 'Do it',
            onAction: () {},
          ),
          brightness: b,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: '${t.name} threw in ${b.name}',
        );
      }
    }
  });

  testWidgets('each tone takes its own bg, border and ink — all three', (
    tester,
  ) async {
    final AnvColors c = AnvTokens.forBrightness(Brightness.light).colors;
    final Map<AnvNoticeTone, List<Color>> expected =
        <AnvNoticeTone, List<Color>>{
          AnvNoticeTone.info: <Color>[
            c.statusInfoBg,
            c.statusInfoBorder,
            c.statusInfoFg,
          ],
          AnvNoticeTone.success: <Color>[
            c.statusSuccessBg,
            c.statusSuccessBorder,
            c.statusSuccessFg,
          ],
          AnvNoticeTone.warning: <Color>[
            c.statusWarningBg,
            c.statusWarningBorder,
            c.statusWarningFg,
          ],
          AnvNoticeTone.danger: <Color>[
            c.statusDangerBg,
            c.statusDangerBorder,
            c.statusDangerFg,
          ],
        };
    expect(expected.length, AnvNoticeTone.values.length);

    for (final MapEntry<AnvNoticeTone, List<Color>> e in expected.entries) {
      await pump(tester, AnvNotice(tone: e.key, title: 'T', message: 'M'));
      final BoxDecoration deco = box(tester);
      expect(deco.color, e.value[0], reason: '${e.key.name} background');
      expect(
        (deco.border! as Border).top.color,
        e.value[1],
        reason: '${e.key.name} border',
      );

      final BoxDecoration d = dot(tester).decoration! as BoxDecoration;
      expect(d.color, e.value[2], reason: '${e.key.name} dot');
      expect(d.shape, BoxShape.circle);

      // Title AND message take the same ink — there is no separate body colour
      // in this component, which is measured rather than simplified.
      for (final String s in <String>['T', 'M']) {
        expect(
          tester.widget<Text>(find.text(s)).style!.color,
          e.value[2],
          reason: '${e.key.name} "$s" ink',
        );
      }
    }
  });

  testWidgets('geometry comes from the contract', (tester) async {
    await pump(tester, const AnvNotice(title: 'T'));

    expect(
      pad(tester),
      const EdgeInsets.symmetric(
        horizontal: AnvComponentGeometry.noticePadX,
        vertical: AnvComponentGeometry.noticePadY,
      ),
    );
    expect(
      box(tester).borderRadius,
      BorderRadius.circular(AnvComponentGeometry.noticeRadius),
    );

    final Size d = tester.getSize(
      find
          .descendant(
            of: find.byType(AnvNotice),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(d.width, AnvComponentGeometry.noticeIndicator);
    expect(d.height, AnvComponentGeometry.noticeIndicator);

    // The dot sits on the first line, not on the box top. Asserted by looking
    // for the inset among the notice's own Paddings rather than by walking up
    // from the dot: `find.ancestor(of: <an indexed finder>)` throws a RangeError,
    // which is how this assertion failed the first time it ran.
    final Iterable<Padding> pads = tester.widgetList<Padding>(
      find.descendant(
        of: find.byType(AnvNotice),
        matching: find.byType(Padding),
      ),
    );
    expect(
      pads.any(
        (Padding p) =>
            p.padding ==
            const EdgeInsets.only(
              top: AnvComponentGeometry.noticeIndicatorTopInset,
            ),
      ),
      isTrue,
      reason: 'the indicator is not inset onto the first line',
    );
  });

  testWidgets('the type ramp is the measured one, not the state block one', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvNotice(
        title: 'Showing 41 of 63',
        message: 'Two branches did not respond.',
        // action added below in its own case
      ),
    );
    // 14/Medium title, 13/Regular message — label/md and body/sm.
    final TextStyle t = tester
        .widget<Text>(find.text('Showing 41 of 63'))
        .style!;
    expect(t.fontSize, AnvType.labelMd.fontSize);
    expect(t.fontWeight, AnvType.labelMd.fontWeight);

    final TextStyle m = tester
        .widget<Text>(find.text('Two branches did not respond.'))
        .style!;
    expect(m.fontSize, AnvType.bodySm.fontSize);
    expect(m.fontWeight, AnvType.bodySm.fontWeight);
  });

  testWidgets('the action is a real control, and is not underlined', (
    tester,
  ) async {
    int taps = 0;
    await pump(
      tester,
      AnvNotice(
        tone: AnvNoticeTone.warning,
        title: 'T',
        actionLabel: 'Retry those branches',
        onAction: () => taps++,
      ),
    );

    final TextStyle a = tester
        .widget<Text>(find.text('Retry those branches'))
        .style!;
    // textDecoration reads NONE on all four action nodes in 136:202.
    expect(a.decoration, anyOf(isNull, TextDecoration.none));
    expect(a.fontSize, AnvType.labelSm.fontSize);

    await tester.tap(find.text('Retry those branches'));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets(
    'the tone is spoken, so it survives for a reader who cannot see it',
    (tester) async {
      await pump(
        tester,
        const AnvNotice(
          tone: AnvNoticeTone.danger,
          title: '2 people were skipped',
        ),
      );
      expect(
        tester.getSemantics(find.byType(AnvNotice)).label,
        contains('Error'),
      );
      expect(
        tester.getSemantics(find.byType(AnvNotice)).label,
        contains('2 people were skipped'),
      );
    },
  );

  testWidgets('an action needs both halves, and the assert says so', (
    tester,
  ) async {
    expect(
      () => AnvNotice(title: 'T', actionLabel: 'Only a label'),
      throwsAssertionError,
    );
    expect(() => AnvNotice(title: 'T', onAction: () {}), throwsAssertionError);
  });

  testWidgets('the component ships no copy of its own', (tester) async {
    await pump(tester, const AnvNotice(title: 'Two rows were skipped'));
    expect(find.text('Two rows were skipped'), findsOneWidget);
    // The frames' specimen strings must not appear anywhere.
    expect(find.textContaining('41 of 63'), findsNothing);
    expect(find.textContaining('09:12 AM'), findsNothing);
    expect(find.byType(Text), findsOneWidget);
  });
}
