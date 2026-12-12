import 'package:anvatrix_crm/widgets/anv_stat_tile.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the governed KPI tile.
///
/// Measured from component set `17:33` — Default `17:21`, Attention `17:25`,
/// Empty `17:29`, Positive `3558:41018` — and from the Sales-overview instances
/// `56:508` / `56:512` / `56:516` that lead with the value.
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget tile, {
    double width = 320,
    bool dark = false,
  }) async {
    await tester.pumpWidget(
      AnvPreview(
        brightness: dark ? Brightness.dark : Brightness.light,
        size: const Size(1280, 900),
        child: Center(
          child: SizedBox(width: width, child: tile),
        ),
      ),
    );
    await tester.pump();
  }

  BoxDecoration decorationOf(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find
                    .descendant(
                      of: find.byType(AnvStatTile),
                      matching: find.byType(DecoratedBox),
                    )
                    .first,
              )
              .decoration
          as BoxDecoration;

  testWidgets('the tile is radius 12, pad 20, with a 1px edge', (tester) async {
    await pump(tester, const AnvStatTile(label: 'Today leads', value: '8'));

    final BoxDecoration d = decorationOf(tester);
    expect(d.borderRadius, BorderRadius.circular(12));
    expect((d.border! as Border).top.width, 1);

    final Rect tile = tester.getRect(find.byType(AnvStatTile));
    final Rect label = tester.getRect(find.text('Today leads'));
    expect(label.left - tile.left, 20);
    expect(label.top - tile.top, 20);
  });

  testWidgets('the three lines are 4 apart', (tester) async {
    await pump(
      tester,
      const AnvStatTile(
        label: 'Present today',
        value: '184',
        caption: 'of 212 employees',
      ),
    );

    final Rect label = tester.getRect(find.text('Present today'));
    final Rect value = tester.getRect(find.text('184'));
    final Rect caption = tester.getRect(find.text('of 212 employees'));
    expect(value.top - label.bottom, 4);
    expect(caption.top - value.bottom, 4);
  });

  testWidgets('the three ramps are display/md, label/sm and body/sm', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvStatTile(
        label: 'Present today',
        value: '184',
        caption: 'of 212 employees',
      ),
    );

    final TextStyle label = tester
        .widget<Text>(find.text('Present today'))
        .style!;
    final TextStyle value = tester.widget<Text>(find.text('184')).style!;
    final TextStyle caption = tester
        .widget<Text>(find.text('of 212 employees'))
        .style!;

    expect(value.fontSize, 32);
    expect(value.fontWeight, FontWeight.w700);
    expect(label.fontSize, 13);
    expect(label.fontWeight, FontWeight.w500);
    expect(caption.fontSize, 13);
    expect(caption.fontWeight, FontWeight.w400);
  });

  testWidgets('a tile with no caption draws two lines, not a gap', (
    tester,
  ) async {
    // Twenty-four instances in the file carry only two texts.
    await pump(tester, const AnvStatTile(label: 'Calls made', value: '42'));

    final Rect tile = tester.getRect(find.byType(AnvStatTile));
    final Rect value = tester.getRect(find.text('42'));
    expect(
      tile.bottom - value.bottom,
      20,
      reason: 'the bottom pad, and no more',
    );
  });

  testWidgets(
    'Sales overview leads with the VALUE, the master with the label',
    (tester) async {
      await pump(
        tester,
        const AnvStatTile(
          label: 'Today leads',
          value: '8',
          caption: 'Tap to review',
          valueFirst: true,
        ),
      );
      expect(
        tester.getRect(find.text('8')).top,
        lessThan(tester.getRect(find.text('Today leads')).top),
      );

      await pump(
        tester,
        const AnvStatTile(
          label: 'Today leads',
          value: '8',
          caption: 'Tap to review',
        ),
      );
      expect(
        tester.getRect(find.text('Today leads')).top,
        lessThan(tester.getRect(find.text('8')).top),
      );
    },
  );

  testWidgets('the caption stays last whichever way round the tile reads', (
    tester,
  ) async {
    // `56:508` is value / label / caption — the caption does NOT move with the
    // value, and a flag that reversed all three would put it on top.
    await pump(
      tester,
      const AnvStatTile(
        label: 'Today leads',
        value: '8',
        caption: 'Tap to review',
        valueFirst: true,
      ),
    );
    final Rect caption = tester.getRect(find.text('Tap to review'));
    expect(caption.top, greaterThan(tester.getRect(find.text('8')).top));
    expect(
      caption.top,
      greaterThan(tester.getRect(find.text('Today leads')).top),
    );
  });

  for (final (AnvStatTileState state, String name)
      in const <(AnvStatTileState, String)>[
        (AnvStatTileState.normal, 'normal'),
        (AnvStatTileState.attention, 'attention'),
        (AnvStatTileState.empty, 'empty'),
        (AnvStatTileState.positive, 'positive'),
      ]) {
    testWidgets('the $name state takes its own triplet in both modes', (
      tester,
    ) async {
      for (final bool dark in <bool>[false, true]) {
        await pump(
          tester,
          AnvStatTile(
            label: 'Pending approvals',
            value: '17',
            caption: '4 older than 48h',
            state: state,
          ),
          dark: dark,
        );
        final AnvColors c = tester.element(find.byType(AnvStatTile)).anv.colors;
        final BoxDecoration d = decorationOf(tester);
        final Color value = tester.widget<Text>(find.text('17')).style!.color!;

        switch (state) {
          case AnvStatTileState.normal:
            expect(d.color, c.bgSurface);
            expect(value, c.textPrimary);
          case AnvStatTileState.attention:
            expect(d.color, c.statusWarningBg);
            expect(value, c.statusWarningFg);
          case AnvStatTileState.empty:
            expect(d.color, c.bgSurface);
            expect(value, c.textTertiary);
          case AnvStatTileState.positive:
            expect(d.color, c.statusSuccessBg);
            expect(value, c.statusSuccessFg);
        }

        // The label is `text/secondary` in EVERY state — including the two that
        // tint their value and caption. That is the variants' own binding.
        expect(
          tester.widget<Text>(find.text('Pending approvals')).style!.color,
          c.textSecondary,
        );
      }
    });
  }

  testWidgets('the whole tile is the tap target', (tester) async {
    int taps = 0;
    await pump(
      tester,
      AnvStatTile(
        label: 'Today leads',
        value: '8',
        caption: 'Tap to review',
        onTap: () => taps++,
      ),
    );
    await tester.tap(find.text('Tap to review'));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('a long label ellipsises rather than overflowing a narrow tile', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvStatTile(
        label: 'Recording coverage across every connected device',
        value: '1,248',
        caption: 'Tap to review',
      ),
      width: 180,
    );
    expect(tester.takeException(), isNull);
  });
}
