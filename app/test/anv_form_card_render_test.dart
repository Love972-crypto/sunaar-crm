import 'package:anvatrix_crm/widgets/anv_form_card.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the form section card and its action bar.
///
/// Measured from New branch `528:2405` — cards `600:21132` / `600:21204` /
/// `600:21254`, header rows `600:21133` etc, fields rows `600:21135` etc, action
/// bar `528:2577` — and confirmed against Tablet 834 `4072:11030`.
///
/// NOT measured from the mobile band: `4072:9484` keeps the desktop's two-column
/// fields row at 390 and its helper sentences overflow by up to 169px (`D-383`,
/// Q-OVF-1).
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 900,
    Brightness brightness = Brightness.light,
  }) {
    tester.view.physicalSize = Size(width, 1200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    return tester.pumpWidget(
      AnvPreview(
        brightness: brightness,
        size: Size(width, 1200),
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: width, child: child),
        ),
      ),
    );
  }

  Widget card({List<List<Widget>>? columns}) => AnvFormCard(
    title: 'Branch details',
    columns:
        columns ??
        const <List<Widget>>[
          <Widget>[
            SizedBox(height: 66, child: Text('Branch name')),
            SizedBox(height: 66, child: Text('Branch code')),
          ],
          <Widget>[
            SizedBox(height: 66, child: Text('City')),
            SizedBox(height: 66, child: Text('State')),
          ],
        ],
  );

  BoxDecoration cardBox(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find
                    .descendant(
                      of: find.byType(AnvFormCard),
                      matching: find.byType(DecoratedBox),
                    )
                    .first,
              )
              .decoration
          as BoxDecoration;

  // ── the card ──────────────────────────────────────────────────────────────

  testWidgets('it is a card at radius 12 with a 1px border on four sides', (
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

  testWidgets('the title is 14 SEMI BOLD — label/md is Medium, so it overrides', (
    tester,
  ) async {
    await pump(tester, card());
    final TextStyle s = tester.widget<Text>(find.text('Branch details')).style!;
    expect(s.fontSize, 14);
    expect(s.fontWeight, FontWeight.w600);
    // The token itself is Medium. If the override were dropped this would be w500.
    expect(AnvType.labelMd.fontWeight, FontWeight.w500);
  });

  testWidgets('the title sits at 40 from the card edge but the rule at 20', (
    tester,
  ) async {
    await pump(tester, card());
    final Rect cardRect = tester.getRect(find.byType(AnvFormCard));
    final Rect title = tester.getRect(find.text('Branch details'));
    // 20 (card) + 20 (header row). A uniform EdgeInsets.all(20) gives 20.
    expect(title.left - cardRect.left, 40);
    expect(title.top - cardRect.top, 14);

    final Rect rule = tester.getRect(
      find.descendant(
        of: find.byType(AnvFormCard),
        matching: find.byType(ColoredBox),
      ),
    );
    // The rule is inset to the card's own 20 — NOT full-bleed, and NOT at 40.
    expect(rule.left - cardRect.left, 20);
    expect(cardRect.right - rule.right, 20);
    expect(rule.height, 1);
  });

  testWidgets('the header row is 48 tall including its rule', (tester) async {
    await pump(tester, card());
    final Rect cardRect = tester.getRect(find.byType(AnvFormCard));
    final Rect rule = tester.getRect(
      find.descendant(
        of: find.byType(AnvFormCard),
        matching: find.byType(ColoredBox),
      ),
    );
    // 600:21133 is 48 tall and the rule is its bottom border, so the rule's top
    // lands at 48 - 1 from the card's top.
    expect(rule.top - cardRect.top, 47);
  });

  testWidgets('the fields are padded 20 inside the card, so 40 from its edge', (
    tester,
  ) async {
    await pump(tester, card());
    final Rect cardRect = tester.getRect(find.byType(AnvFormCard));
    final Rect first = tester.getRect(find.text('Branch name'));
    final Rect rule = tester.getRect(
      find.descendant(
        of: find.byType(AnvFormCard),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(first.left - cardRect.left, 40);
    expect(first.top - rule.bottom, 20);
  });

  testWidgets('two columns sit side by side at gap 20 above 600', (tester) async {
    await pump(tester, card());
    final Rect left = tester.getRect(find.text('Branch name'));
    final Rect right = tester.getRect(find.text('City'));
    expect(right.top, left.top); // same row
    // The columns are Expanded, so measure the gap between the column blocks.
    final Rect leftCol = tester.getRect(find.text('Branch code'));
    expect(right.left - leftCol.left, greaterThan(0));
    final Rect cardRect = tester.getRect(find.byType(AnvFormCard));
    final double inner = cardRect.width - 2 * 40;
    final double col = (inner - 20) / 2;
    expect(right.left - cardRect.left, closeTo(40 + col + 20, 0.5));
  });

  testWidgets('fields down a column are spaced 16, not the column gap 20', (
    tester,
  ) async {
    await pump(tester, card());
    final Rect a = tester.getRect(find.text('Branch name'));
    final Rect b = tester.getRect(find.text('Branch code'));
    // The fixtures are 66 tall; 600:21136 spaces them 16 apart.
    expect(b.top - a.bottom, 16);
  });

  testWidgets('below 600 the columns become ONE, in the frame order', (
    tester,
  ) async {
    await pump(tester, card(), width: 390);
    final Rect name = tester.getRect(find.text('Branch name'));
    final Rect code = tester.getRect(find.text('Branch code'));
    final Rect city = tester.getRect(find.text('City'));
    // 4072:9484 keeps two 101px columns here and its helpers overflow by 169px
    // (D-383 Q-OVF-1). One column is the only buildable reading.
    expect(code.left, name.left);
    expect(city.left, name.left);
    expect(city.top, greaterThan(code.top));
    // …and the second column's fields follow the first column's, not interleaved.
    expect(city.top - code.bottom, 16);
  });

  testWidgets('at 600 exactly it is still two columns — the band edge is 600', (
    tester,
  ) async {
    await pump(tester, card(), width: 600);
    final Rect name = tester.getRect(find.text('Branch name'));
    final Rect city = tester.getRect(find.text('City'));
    expect(city.top, name.top);
  });

  testWidgets('it renders in dark without borrowing a light colour', (
    tester,
  ) async {
    await pump(tester, card(), brightness: Brightness.dark);
    final AnvColors dark = tester.element(find.byType(AnvFormCard)).anv.colors;
    expect(cardBox(tester).color, dark.bgSurface);
    expect(
      tester.widget<Text>(find.text('Branch details')).style!.color,
      dark.textPrimary,
    );
  });

  testWidgets('leading spans the full width above the columns at gap 16', (
    tester,
  ) async {
    await pump(
      tester,
      AnvFormCard(
        title: 'Location & geofence',
        leading: const <Widget>[SizedBox(height: 220, child: Text('MAP'))],
        columns: const <List<Widget>>[
          <Widget>[SizedBox(height: 66, child: Text('Latitude'))],
          <Widget>[SizedBox(height: 66, child: Text('Geofence radius'))],
        ],
      ),
    );
    final Rect cardRect = tester.getRect(find.byType(AnvFormCard));
    final Rect map = tester.getRect(find.text('MAP'));
    final Rect lat = tester.getRect(find.text('Latitude'));
    final Rect radius = tester.getRect(find.text('Geofence radius'));

    // The frames draw no map (D-384). It spans BOTH columns rather than sitting
    // in one 442-wide half.
    expect(map.left - cardRect.left, 40);
    expect(radius.left, greaterThan(map.left));
    expect(lat.top - map.bottom, 16);
  });

  testWidgets('trailing sits BELOW the columns, not beside them', (
    tester,
  ) async {
    await pump(
      tester,
      AnvFormCard(
        title: 'Branch details',
        trailing: const <Widget>[SizedBox(height: 40, child: Text('Verify address'))],
        columns: const <List<Widget>>[
          <Widget>[SizedBox(height: 66, child: Text('Branch name'))],
          <Widget>[SizedBox(height: 66, child: Text('City'))],
        ],
      ),
    );
    final Rect name = tester.getRect(find.text('Branch name'));
    final Rect verify = tester.getRect(find.text('Verify address'));
    expect(verify.top - name.bottom, 16);
    expect(verify.left, name.left);
  });

  testWidgets('a card with neither slot draws no stray gap', (tester) async {
    await pump(tester, card());
    final Rect cardRect = tester.getRect(find.byType(AnvFormCard));
    final Rect last = tester.getRect(find.text('State'));
    // 20 of fields pad, and nothing else. An unguarded leading/trailing loop
    // would add a 16 gap here.
    expect(cardRect.bottom - last.bottom, 20);
  });

  // ── the action bar ────────────────────────────────────────────────────────

  testWidgets('the action bar rules its TOP only, and pads 14/28', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvFormActionBar(
        actions: <Widget>[SizedBox(height: 40, width: 79, child: Text('Cancel'))],
      ),
    );
    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvFormActionBar),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    final Border b = d.border! as Border;
    expect(b.top.width, 1);
    expect(b.bottom, BorderSide.none);
    expect(b.left, BorderSide.none);

    final Rect bar = tester.getRect(find.byType(AnvFormActionBar));
    final Rect cancel = tester.getRect(find.text('Cancel'));
    expect(bar.right - cancel.right, 28);
    // 528:2577 is 68 tall: 14 + a 40-tall button + 14. Its 1px stroke is INSIDE,
    // so it paints over the first pixel of the top padding rather than adding to
    // it — a DecoratedBox border does the same, and a Container's would not.
    expect(cancel.top - bar.top, 14);
    expect(bar.height, 68);
  });

  testWidgets('the actions are pushed to the END, in the order given', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvFormActionBar(
        actions: <Widget>[
          SizedBox(height: 40, width: 79, child: Text('Cancel')),
          SizedBox(height: 40, width: 116, child: Text('Save branch')),
        ],
      ),
    );
    final Rect bar = tester.getRect(find.byType(AnvFormActionBar));
    final Rect cancel = tester.getRect(find.text('Cancel'));
    final Rect save = tester.getRect(find.text('Save branch'));
    // 528:2577 is primaryAxisAlignItems MAX with Ghost first, Primary last.
    expect(save.left, greaterThan(cancel.left));
    expect(bar.right - save.right, 28);
    expect(cancel.left, greaterThan(bar.left + bar.width / 2));
  });

  testWidgets('the message slot grows and leaves the actions where they were', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvFormActionBar(
        message: Text('Branch name and code are required.'),
        actions: <Widget>[
          SizedBox(height: 40, width: 116, child: Text('Save branch')),
        ],
      ),
    );
    final Rect bar = tester.getRect(find.byType(AnvFormActionBar));
    final Rect msg = tester.getRect(
      find.text('Branch name and code are required.'),
    );
    final Rect save = tester.getRect(find.text('Save branch'));
    expect(msg.left - bar.left, 28);
    expect(bar.right - save.right, 28);
    expect(save.left, greaterThan(msg.left));
  });

  testWidgets('the action bar gap is 8', (tester) async {
    await pump(
      tester,
      const AnvFormActionBar(
        actions: <Widget>[
          SizedBox(height: 40, width: 79, child: ColoredBox(color: Color(0xFF000001))),
          SizedBox(height: 40, width: 116, child: ColoredBox(color: Color(0xFF000002))),
        ],
      ),
    );
    Rect action(double width) => tester.getRect(
      find.descendant(
        of: find.byType(AnvFormActionBar),
        matching: find.byWidgetPredicate(
          (Widget w) => w is SizedBox && w.width == width,
        ),
      ),
    );
    // Scoped to the bar: an unscoped byType(SizedBox) picks the harness's own box.
    expect(action(116).left - action(79).right, closeTo(8, 0.5));
  });
}
