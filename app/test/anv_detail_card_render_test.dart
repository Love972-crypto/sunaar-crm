import 'package:anvatrix_crm/widgets/anv_detail_card.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the read-only detail card.
///
/// Measured from Branch detail `532:2846` — cards `600:21288` / `600:21313`,
/// rows `600:21290` (with a helper) and `600:21321` (without) — and NOT from
/// `Section card` `17:34`, which has zero instances anywhere (`D-381`).
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 480,
    Brightness brightness = Brightness.light,
  }) {
    tester.view.physicalSize = Size(width, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    return tester.pumpWidget(
      AnvPreview(
        brightness: brightness,
        size: Size(width, 900),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    );
  }

  BoxDecoration cardBox(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find
                    .descendant(
                      of: find.byType(AnvDetailCard),
                      matching: find.byType(DecoratedBox),
                    )
                    .first,
              )
              .decoration
          as BoxDecoration;

  /// The rules INSIDE the card. AnvPreview paints its own ColoredBox for the
  /// canvas, so an unscoped byType finder counts that too.
  Finder rules() => find.descendant(
    of: find.byType(AnvDetailCard),
    matching: find.byType(ColoredBox),
  );

  Widget card({List<Widget>? rows, Widget? trailing}) => AnvDetailCard(
    title: 'Branch info',
    trailing: trailing,
    rows:
        rows ??
        const <Widget>[
          AnvDetailRow(
            label: 'Branch code',
            helper: 'Cannot be changed once people are assigned.',
            value: Text('BLR-IND'),
          ),
          AnvDetailRow(label: 'Timezone', value: Text('Asia/Kolkata')),
        ],
  );

  // ── the card ──────────────────────────────────────────────────────────────

  testWidgets('it is a card at radius 12 with a border on four sides', (
    tester,
  ) async {
    await pump(tester, card());
    final BoxDecoration d = cardBox(tester);
    expect(d.borderRadius, BorderRadius.circular(12));
    final Border b = d.border! as Border;
    expect(b.top.width, 1);
    expect(b.bottom.width, 1);
    expect(b.left.width, 1);
    expect(b.right.width, 1);
  });

  testWidgets('the title is 16/24 Semi Bold, straight off the token', (
    tester,
  ) async {
    await pump(tester, card());
    final TextStyle s = tester.widget<Text>(find.text('Branch info')).style!;
    // `heading/sm` is 16/24 Semi Bold, so the title needs no weight override —
    // the one component in this track that overrides nothing.
    expect(s.fontSize, 16);
    expect(s.fontWeight, FontWeight.w600);
  });

  testWidgets('the card is padded 18/20 — not a uniform 20', (tester) async {
    await pump(tester, card());
    final Rect cardRect = tester.getRect(find.byType(AnvDetailCard));
    final Rect title = tester.getRect(find.text('Branch info'));
    expect(title.left - cardRect.left, 20);
    expect(title.top - cardRect.top, 18);
  });

  testWidgets('a rule sits BETWEEN rows and never after the last', (
    tester,
  ) async {
    await pump(tester, card());
    // Two rows → exactly one rule. A trailing one would draw a line under the
    // last field and above nothing.
    expect(rules(), findsOneWidget);

    await pump(
      tester,
      card(
        rows: const <Widget>[
          AnvDetailRow(label: 'One', value: Text('1')),
          AnvDetailRow(label: 'Two', value: Text('2')),
          AnvDetailRow(label: 'Three', value: Text('3')),
        ],
      ),
    );
    expect(rules(), findsNWidgets(2));
  });

  testWidgets('a single row draws no rule at all', (tester) async {
    await pump(
      tester,
      card(
        rows: const <Widget>[AnvDetailRow(label: 'Only', value: Text('1'))],
      ),
    );
    expect(find.text('Only'), findsOneWidget); // it IS rendered
    expect(rules(), findsNothing);
  });

  testWidgets('the trailing slot sits on the title line', (tester) async {
    await pump(tester, card(trailing: const Text('ACTIVE')));
    final Rect title = tester.getRect(find.text('Branch info'));
    final Rect t = tester.getRect(find.text('ACTIVE'));
    expect(t.left, greaterThan(title.left));
    expect(t.center.dy, closeTo(title.center.dy, 4));
  });

  // ── the row ───────────────────────────────────────────────────────────────

  testWidgets('a row with a helper is TALLER than one without', (tester) async {
    await pump(
      tester,
      card(
        rows: const <Widget>[
          AnvDetailRow(label: 'A', value: Text('1')),
        ],
      ),
    );
    final double bare = tester.getSize(find.byType(AnvDetailRow)).height;

    await pump(
      tester,
      card(
        rows: const <Widget>[
          AnvDetailRow(label: 'A', helper: 'Why this matters.', value: Text('1')),
        ],
      ),
    );
    final double withHelper = tester.getSize(find.byType(AnvDetailRow)).height;

    // 600:21290 is 62 and 600:21321 is 44 — the difference is the helper, not a
    // fixed height.
    expect(withHelper, greaterThan(bare));
  });

  testWidgets('the label, helper and value each take their own token', (
    tester,
  ) async {
    await pump(tester, card());
    final BuildContext ctx = tester.element(find.byType(AnvDetailCard));
    final AnvColors c = ctx.anv.colors;

    final TextStyle label = tester.widget<Text>(find.text('Branch code')).style!;
    expect(label.fontSize, 14); // label/md
    expect(label.color, c.textPrimary);

    final TextStyle helper = tester
        .widget<Text>(find.text('Cannot be changed once people are assigned.'))
        .style!;
    expect(helper.fontSize, 12); // caption
    expect(helper.color, c.textSecondary);
  });

  testWidgets('the value inherits caption/text-secondary without being told', (
    tester,
  ) async {
    await pump(tester, card());
    // The value is a Widget, not a String, because some fields carry a chip.
    // A bare Text must still land on the right token.
    final TextStyle resolved = DefaultTextStyle.of(
      tester.element(find.text('BLR-IND')),
    ).style;
    final AnvColors c = tester
        .element(find.byType(AnvDetailCard))
        .anv
        .colors;
    expect(resolved.fontSize, 12);
    expect(resolved.color, c.textSecondary);
  });

  testWidgets('the row is padded 12 top and bottom and nothing at the sides', (
    tester,
  ) async {
    await pump(tester, card());
    final Rect row = tester.getRect(find.byType(AnvDetailRow).first);
    final Rect label = tester.getRect(find.text('Branch code'));
    // 600:21290's pad is 12/0 — the card already pays for the side inset, so a
    // uniform 12 here would inset the label twice.
    expect(label.top - row.top, 12);
    expect(label.left - row.left, 0);
  });

  testWidgets('it renders in dark without borrowing a light colour', (
    tester,
  ) async {
    await pump(tester, card(), brightness: Brightness.dark);
    final AnvColors dark = tester
        .element(find.byType(AnvDetailCard))
        .anv
        .colors;
    expect(cardBox(tester).color, dark.bgSurface);
    expect(
      tester.widget<Text>(find.text('Branch info')).style!.color,
      dark.textPrimary,
    );
  });
}
