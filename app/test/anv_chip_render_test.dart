import 'package:anvatrix_crm/widgets/anv_chip.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the Status chip (`11:24`).
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    Brightness brightness = Brightness.light,
    double textScale = 1,
  }) => tester.pumpWidget(
    AnvPreview(
      brightness: brightness,
      child: Center(
        child: MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
          child: child,
        ),
      ),
    ),
  );

  /// The painted box. A DecoratedBox rather than a Container, because every
  /// stroke in this file's component sets is `strokeAlign: INSIDE` and
  /// Container's border would add 2px to the measured height.
  BoxDecoration box(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find
                    .descendant(
                      of: find.byType(AnvChip),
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
                      of: find.byType(AnvChip),
                      matching: find.byType(Padding),
                    )
                    .first,
              )
              .padding
          as EdgeInsets;

  Container dot(WidgetTester tester) => tester.widget<Container>(
    find
        .descendant(of: find.byType(AnvChip), matching: find.byType(Container))
        .first,
  );

  testWidgets('all five tones render in both modes without throwing', (
    tester,
  ) async {
    expect(AnvChipTone.values.length, 5);
    for (final Brightness b in Brightness.values) {
      for (final AnvChipTone t in AnvChipTone.values) {
        await pump(
          tester,
          AnvChip(label: t.name, tone: t),
          brightness: b,
        );
        expect(
          tester.takeException(),
          isNull,
          reason: '${t.name} in ${b.name}',
        );
      }
    }
  });

  testWidgets('each tone takes its own bg, border and ink', (tester) async {
    final AnvColors c = AnvTokens.forBrightness(Brightness.light).colors;
    final Map<AnvChipTone, List<Color>> expected = <AnvChipTone, List<Color>>{
      AnvChipTone.success: <Color>[
        c.statusSuccessBg,
        c.statusSuccessBorder,
        c.statusSuccessFg,
      ],
      AnvChipTone.warning: <Color>[
        c.statusWarningBg,
        c.statusWarningBorder,
        c.statusWarningFg,
      ],
      AnvChipTone.danger: <Color>[
        c.statusDangerBg,
        c.statusDangerBorder,
        c.statusDangerFg,
      ],
      AnvChipTone.info: <Color>[
        c.statusInfoBg,
        c.statusInfoBorder,
        c.statusInfoFg,
      ],
      // The one that could not be derived from the status pattern.
      AnvChipTone.neutral: <Color>[c.bgHover, c.borderDefault, c.textSecondary],
    };
    expect(expected.length, AnvChipTone.values.length);

    for (final MapEntry<AnvChipTone, List<Color>> e in expected.entries) {
      await pump(tester, AnvChip(label: 'L', tone: e.key));
      final BoxDecoration d = box(tester);
      expect(d.color, e.value[0], reason: '${e.key.name} bg');
      expect(
        (d.border! as Border).top.color,
        e.value[1],
        reason: '${e.key.name} border',
      );
      expect(
        (dot(tester).decoration! as BoxDecoration).color,
        e.value[2],
        reason: '${e.key.name} dot',
      );
      expect(
        tester.widget<Text>(find.text('L')).style!.color,
        e.value[2],
        reason: '${e.key.name} label',
      );
    }
  });

  testWidgets('geometry comes from the contract', (tester) async {
    await pump(tester, const AnvChip(label: 'Completed'));

    expect(
      pad(tester),
      const EdgeInsets.only(
        left: AnvComponentGeometry.chipPadLeft,
        right: AnvComponentGeometry.chipPadRight,
        top: AnvComponentGeometry.chipPadY,
        bottom: AnvComponentGeometry.chipPadY,
      ),
    );
    expect(
      box(tester).borderRadius,
      BorderRadius.circular(AnvComponentGeometry.chipRadius),
    );

    final Size d = tester.getSize(
      find
          .descendant(
            of: find.byType(AnvChip),
            matching: find.byType(Container),
          )
          .first,
    );
    expect(d.width, AnvComponentGeometry.chipIndicator);
    expect(d.height, AnvComponentGeometry.chipIndicator);

    expect(
      tester.getSize(find.byType(AnvChip)).height,
      AnvComponentGeometry.chipHeight,
    );
    expect(
      tester.widget<Text>(find.text('Completed')).style!.fontSize,
      AnvType.labelSm.fontSize,
    );
  });

  testWidgets(
    'the height is a floor, not a ceiling — it grows with text scale',
    (tester) async {
      await pump(tester, const AnvChip(label: 'Completed'), textScale: 2);
      expect(tester.takeException(), isNull);
      expect(
        tester.getSize(find.byType(AnvChip)).height,
        greaterThan(AnvComponentGeometry.chipHeight),
        reason: 'a fixed 24 would have clipped the label at 2x',
      );
    },
  );

  testWidgets('the floor holds when the content is SMALLER than the contract', (
    tester,
  ) async {
    // At 1x the padding and label already total 24, so `minHeight` changes
    // nothing and removing it went undetected by every other case here. Below
    // 1x the content shrinks under the contract height and the floor is the
    // only thing holding it.
    await pump(tester, const AnvChip(label: 'Done'), textScale: 0.8);
    expect(
      tester.getSize(find.byType(AnvChip)).height,
      AnvComponentGeometry.chipHeight,
      reason: 'the chip shrank below the contract height',
    );
  });

  testWidgets('a long label ellipsises rather than overflowing', (
    tester,
  ) async {
    await pump(
      tester,
      const SizedBox(
        width: 120,
        child: Align(
          alignment: Alignment.centerLeft,
          child: AnvChip(
            label: 'A status label far longer than the chip it is inside',
            tone: AnvChipTone.info,
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    final Text t = tester.widget<Text>(find.textContaining('A status label'));
    expect(t.overflow, TextOverflow.ellipsis);
    expect(t.maxLines, 1);
  });

  testWidgets('the component ships no copy of its own', (tester) async {
    await pump(
      tester,
      const AnvChip(label: 'Completed', tone: AnvChipTone.success),
    );
    expect(find.text('Completed'), findsOneWidget);
    // The frames' specimen labels must not appear.
    for (final String s in <String>[
      'Approved',
      'Pending',
      'Rejected',
      'In review',
      'Draft',
    ]) {
      expect(find.text(s), findsNothing, reason: 'specimen "$s" leaked');
    }
  });
}
