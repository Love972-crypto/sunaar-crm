import 'package:anvatrix_crm/widgets/anv_chip.dart';
import 'package:anvatrix_crm/widgets/anv_record_row.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the compact list row.
///
/// Measured from Departments Mobile 390 `67:1941` — list `600:7197`, active row
/// `600:7198`, inactive row `600:7265`, icon `600:7199`, chips `600:7205` and
/// `600:7208`, menu `600:7211` — and confirmed against Tablet 834 `66:1690`.
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 390,
    Brightness brightness = Brightness.light,
  }) {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    return tester.pumpWidget(
      AnvPreview(
        brightness: brightness,
        size: Size(width, 844),
        child: Align(alignment: Alignment.topLeft, child: child),
      ),
    );
  }

  BoxDecoration decorationOf(WidgetTester tester, Type of) =>
      tester
              .widget<DecoratedBox>(
                find
                    .descendant(of: find.byType(of), matching: find.byType(DecoratedBox))
                    .first,
              )
              .decoration
          as BoxDecoration;

  // ── the row is a row, not a card ──────────────────────────────────────────

  testWidgets('it is full-bleed with a BOTTOM rule and no radius', (
    tester,
  ) async {
    await pump(tester, const AnvRecordRow(title: 'Customer Success'));

    expect(tester.getSize(find.byType(AnvRecordRow)).width, 390);

    final BoxDecoration d = decorationOf(tester, AnvRecordRow);
    // `Record card (mobile)` 15:67 is 342 at radius 12 with a border on four
    // sides. This is neither — 600:7198 has strokeTop/Right/Left 0.
    expect(d.borderRadius, isNull);
    final Border b = d.border! as Border;
    expect(b.bottom.width, 1);
    expect(b.top, BorderSide.none);
    expect(b.left, BorderSide.none);
    expect(b.right, BorderSide.none);
  });

  testWidgets('the title is 14 and the leading glyph is 22', (tester) async {
    await pump(
      tester,
      const AnvRecordRow(
        title: 'Customer Success',
        icon: Icons.account_tree_rounded,
      ),
    );
    expect(
      tester.widget<Text>(find.text('Customer Success')).style!.fontSize,
      14,
    );
    final Icon i = tester.widget<Icon>(
      find.byIcon(Icons.account_tree_rounded),
    );
    expect(i.size, 22);
    // The box AND the glyph, because a SizedBox alone would hide a wrong size.
    expect(tester.getSize(find.byIcon(Icons.account_tree_rounded)).width, 22);

    // 600:7198 is padded 12/16 — NOT a uniform 16 — so the glyph's own corner
    // is the cheapest place to measure both paddings at once.
    final Rect glyph = tester.getRect(find.byIcon(Icons.account_tree_rounded));
    final Rect row = tester.getRect(find.byType(AnvRecordRow));
    expect(glyph.left - row.left, 16);
    expect(glyph.top - row.top, 12);
    // And the title clears the glyph by the row's gap of 12.
    expect(
      tester.getRect(find.text('Customer Success')).left - glyph.right,
      closeTo(12, 0.5),
    );
  });

  testWidgets('a muted row dims its title AND its glyph', (tester) async {
    await pump(
      tester,
      const AnvRecordRow(
        title: 'Legacy Support',
        icon: Icons.account_tree_outlined,
        muted: true,
      ),
    );
    final BuildContext ctx = tester.element(find.byType(AnvRecordRow));
    final AnvColors c = ctx.anv.colors;
    // 600:7269 — the inactive name is text/secondary, not text/primary.
    expect(tester.widget<Text>(find.text('Legacy Support')).style!.color,
        c.textSecondary);
    expect(
      tester.widget<Icon>(find.byIcon(Icons.account_tree_outlined)).color,
      c.textTertiary,
    );
  });

  testWidgets('an active row paints its glyph text/link', (tester) async {
    await pump(
      tester,
      const AnvRecordRow(
        title: 'Customer Success',
        icon: Icons.account_tree_rounded,
      ),
    );
    final BuildContext ctx = tester.element(find.byType(AnvRecordRow));
    expect(
      tester.widget<Icon>(find.byIcon(Icons.account_tree_rounded)).color,
      ctx.anv.colors.textLink,
    );
  });

  testWidgets('a row with no subtitle is SHORTER — the frame varies by content', (
    tester,
  ) async {
    await pump(tester, const AnvRecordRow(title: 'A'));
    final double bare = tester.getSize(find.byType(AnvRecordRow)).height;

    await pump(
      tester,
      const AnvRecordRow(title: 'A', subtitle: 'Head: Meera Nair'),
    );
    final double withHead = tester.getSize(find.byType(AnvRecordRow)).height;

    // 600:7198 is 128, 600:7265 is 78 — the rows are 128/128/104/98/78 because
    // the head line and the chips are conditional, not because of a fixed size.
    expect(withHead, greaterThan(bare));
  });

  testWidgets('the row is tappable only when it is given a target', (
    tester,
  ) async {
    await pump(tester, const AnvRecordRow(title: 'A'));
    expect(find.byType(InkWell), findsNothing);

    int taps = 0;
    await pump(tester, AnvRecordRow(title: 'A', onTap: () => taps++));
    await tester.tap(find.text('A'));
    expect(taps, 1);
  });

  testWidgets('the trailing slot holds the row menu', (tester) async {
    await pump(
      tester,
      const AnvRecordRow(
        title: 'A',
        trailing: Icon(Icons.more_vert_rounded, size: 20),
      ),
    );
    expect(find.byIcon(Icons.more_vert_rounded), findsOneWidget);
  });

  // ── the meta chip is a third thing ────────────────────────────────────────

  testWidgets('a meta chip is 24 tall with a 12px glyph and NO border', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvMetaChip(label: 'Bengaluru', icon: Icons.apartment_rounded),
    );

    expect(tester.getSize(find.byType(AnvMetaChip)).height, 24);
    final BoxDecoration d = decorationOf(tester, AnvMetaChip);
    // 600:7205 has zero strokes. The Status chip beside it, 600:7270, has one —
    // which is exactly how the two were told apart.
    expect(d.border, isNull);
    expect(tester.widget<Icon>(find.byIcon(Icons.apartment_rounded)).size, 12);
    expect(
      tester.widget<Text>(find.text('Bengaluru')).style!.fontSize,
      12,
    );
  });

  testWidgets('a meta chip carries NO status dot — that is the chip\'s job', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvMetaChip(label: 'Bengaluru', icon: Icons.apartment_rounded),
    );
    expect(find.byType(AnvMetaChip), findsOneWidget); // it IS rendered
    // AnvChip's 8px indicator has no counterpart here.
    final Iterable<Size> boxes = tester
        .widgetList<SizedBox>(find.byType(SizedBox))
        .map((SizedBox s) => Size(s.width ?? 0, s.height ?? 0));
    expect(boxes.any((Size s) => s.width == 8 && s.height == 8), isFalse);
  });

  testWidgets('a meta chip without a glyph is just a label', (tester) async {
    await pump(tester, const AnvMetaChip(label: '38 employees'));
    expect(tester.getSize(find.byType(AnvMetaChip)).height, 24);
    expect(find.byType(Icon), findsNothing);
  });

  testWidgets('the chips wrap rather than clip', (tester) async {
    await pump(
      tester,
      const SizedBox(
        width: 390,
        child: AnvRecordRow(
          title: 'Customer Success',
          chips: <Widget>[
            AnvMetaChip(label: 'Bengaluru — Koramangala'),
            AnvMetaChip(label: '38 employees'),
            AnvMetaChip(label: 'Another long metadata value'),
          ],
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(Wrap), findsOneWidget);
    expect(find.byType(AnvMetaChip), findsNWidgets(3));
  });

  // ── the state chip still belongs beside the title ─────────────────────────

  testWidgets('the Inactive chip sits beside the title, as 600:7270 does', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvRecordRow(
        title: 'Legacy Support',
        muted: true,
        titleTrailing: <Widget>[AnvChip(label: 'Inactive')],
      ),
    );
    final Rect title = tester.getRect(find.text('Legacy Support'));
    final Rect chip = tester.getRect(find.byType(AnvChip));
    expect(chip.left, greaterThan(title.left));
    // Same line, not stacked under it.
    expect(chip.center.dy, closeTo(title.center.dy, 4));
  });

  testWidgets('it renders in dark without borrowing a light colour', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvRecordRow(title: 'A', chips: <Widget>[AnvMetaChip(label: 'B')]),
      brightness: Brightness.dark,
    );
    final BuildContext ctx = tester.element(find.byType(AnvRecordRow));
    final AnvColors dark = ctx.anv.colors;
    expect(decorationOf(tester, AnvRecordRow).color, dark.bgSurface);
    expect(decorationOf(tester, AnvMetaChip).color, dark.bgHover);
  });
}
