import 'package:anvatrix_crm/widgets/anv_lead_card.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the compact lead card.
///
/// Measured from Lead inbox tablet `63:2593` and mobile `63:550` — avatar
/// `300:14175`, column `63:2595`, rail `63:2599`, score `288:13348`, actions
/// `288:13351` / `288:13353`.
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 700,
    Brightness brightness = Brightness.light,
  }) {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    // MaterialApp OUTSIDE AnvPreview: the round action carries a Tooltip, and a
    // Tooltip needs an Overlay ancestor, which AnvPreview does not provide.
    // MaterialApp(home:) is the re-pumpable host — Overlay(initialEntries:)
    // captures its child on the FIRST build and these cases re-pump.
    // AnvPreview still owns the theme and the MediaQuery inside it.
    return tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        home: AnvPreview(
          brightness: brightness,
          size: Size(width, 600),
          child: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: child),
          ),
        ),
      ),
    );
  }

  Widget card({
    bool compact = false,
    Widget? score,
    List<Widget> actions = const <Widget>[],
    List<Widget> chips = const <Widget>[],
    String meta = '+919845033221 • Bengaluru',
    VoidCallback? onTap,
  }) => AnvLeadCard(
    initials: 'KB',
    name: 'Kavitha Balasubramanian',
    meta: meta,
    chips: chips,
    score: score,
    actions: actions,
    onTap: onTap,
    compact: compact,
  );

  BoxDecoration boxOf(WidgetTester tester) =>
      tester
              .widget<DecoratedBox>(
                find
                    .descendant(
                      of: find.byType(AnvLeadCard),
                      matching: find.byType(DecoratedBox),
                    )
                    .first,
              )
              .decoration
          as BoxDecoration;

  testWidgets('the card is radius 16 — not the 12 every other card uses', (
    tester,
  ) async {
    await pump(tester, card());
    expect(boxOf(tester).borderRadius, BorderRadius.circular(16));
    // Measured on both bands. If this ever becomes 12 it is a frame change, not
    // a rounding to the house value.
    expect(AnvComponentGeometry.detailCardRadius, 12);
  });

  testWidgets('tablet pads 14/16 and mobile a uniform 16', (tester) async {
    await pump(tester, card());
    final Rect cardRect = tester.getRect(find.byType(AnvLeadCard));
    final Rect avatar = tester.getRect(find.text('KB'));
    expect(avatar.top - cardRect.top, 14 + (44 - avatar.height) / 2);

    await pump(tester, card(compact: true));
    final Rect c2 = tester.getRect(find.byType(AnvLeadCard));
    final Rect a2 = tester.getRect(find.text('KB'));
    expect(a2.top - c2.top, 16 + (44 - a2.height) / 2);
  });

  testWidgets('the avatar is a 44 circle on action/primary, not a neutral tile', (
    tester,
  ) async {
    await pump(tester, card());
    final AnvColors c = tester.element(find.byType(AnvLeadCard)).anv.colors;
    final Container avatar = tester.widget<Container>(
      find
          .ancestor(of: find.text('KB'), matching: find.byType(Container))
          .first,
    );
    final BoxDecoration d = avatar.decoration! as BoxDecoration;
    expect(d.color, c.actionPrimaryBg);
    expect(d.shape, BoxShape.circle);
    expect(tester.getSize(find.byType(AnvLeadCard).first).height, greaterThan(44));
    expect(
      tester.widget<Text>(find.text('KB')).style!.color,
      c.actionPrimaryFg,
    );
  });

  testWidgets('name is 14 Semi Bold and the meta line 13 Regular', (
    tester,
  ) async {
    await pump(tester, card());
    final AnvColors c = tester.element(find.byType(AnvLeadCard)).anv.colors;
    final TextStyle name = tester
        .widget<Text>(find.text('Kavitha Balasubramanian'))
        .style!;
    expect(name.fontSize, 14);
    expect(name.fontWeight, FontWeight.w600);
    expect(name.color, c.textPrimary);

    final TextStyle meta = tester
        .widget<Text>(find.text('+919845033221 • Bengaluru'))
        .style!;
    expect(meta.fontSize, 13);
    expect(meta.color, c.textSecondary);
  });

  testWidgets('an empty meta line is omitted, not drawn blank', (tester) async {
    await pump(tester, card(meta: ''));
    expect(find.text(''), findsNothing);
    expect(find.text('Kavitha Balasubramanian'), findsOneWidget);
  });

  testWidgets('the rail stacks at 6 on tablet and 4 on mobile', (tester) async {
    Widget withRail(bool compact) => card(
      compact: compact,
      score: const AnvScoreChip(72),
      actions: <Widget>[
        AnvRoundAction(
          icon: Icons.swap_horiz_rounded,
          tooltip: 'Change stage',
          onPressed: () {},
        ),
      ],
    );

    await pump(tester, withRail(false));
    final Rect score = tester.getRect(find.byType(AnvScoreChip));
    final Rect action = tester.getRect(find.byType(AnvRoundAction));
    expect(action.top - score.bottom, 6);

    await pump(tester, withRail(true));
    final Rect s2 = tester.getRect(find.byType(AnvScoreChip));
    final Rect a2 = tester.getRect(find.byType(AnvRoundAction));
    expect(a2.top - s2.bottom, 4);
  });

  testWidgets('the score chip is a status/success pill at 24 tall', (
    tester,
  ) async {
    await pump(tester, card(score: const AnvScoreChip(72)));
    final AnvColors c = tester.element(find.byType(AnvLeadCard)).anv.colors;
    expect(tester.getSize(find.byType(AnvScoreChip)).height, 24);
    final BoxDecoration d =
        tester
                .widget<Container>(
                  find
                      .descendant(
                        of: find.byType(AnvScoreChip),
                        matching: find.byType(Container),
                      )
                      .first,
                )
                .decoration!
            as BoxDecoration;
    expect(d.color, c.statusSuccessBg);
    expect((d.border! as Border).top.color, c.statusSuccessBorder);
    final TextStyle t = tester.widget<Text>(find.text('72')).style!;
    expect(t.fontSize, 12);
    expect(t.fontWeight, FontWeight.w700);
    expect(t.color, c.statusSuccessFg);
  });

  testWidgets('a round action is 32 square on bg/hover', (tester) async {
    await pump(
      tester,
      card(
        actions: <Widget>[
          AnvRoundAction(
            icon: Icons.chat_rounded,
            tooltip: 'Open WhatsApp conversation',
            onPressed: () {},
          ),
        ],
      ),
    );
    expect(tester.getSize(find.byType(AnvRoundAction)), const Size(32, 32));
    final AnvColors c = tester.element(find.byType(AnvLeadCard)).anv.colors;
    final Material m = tester.widget<Material>(
      find
          .descendant(
            of: find.byType(AnvRoundAction),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(m.color, c.bgHover);
    expect(m.shape, const CircleBorder());
  });

  testWidgets('a card with no score and no actions draws no rail', (
    tester,
  ) async {
    await pump(tester, card());
    expect(find.byType(AnvScoreChip), findsNothing);
    expect(find.byType(AnvRoundAction), findsNothing);

    // Measure the COLUMN, not the text: a Text hugs its glyphs, so its right
    // edge says nothing about how much width the rail took. With no rail the
    // column runs to the card's own 16 of padding.
    Rect columnOf() => tester.getRect(
      find
          .descendant(of: find.byType(AnvLeadCard), matching: find.byType(Expanded))
          .first,
    );
    final Rect bare = columnOf();
    final Rect cardRect = tester.getRect(find.byType(AnvLeadCard));
    expect(cardRect.right - bare.right, 16);

    // …and with a rail it gives that width up.
    await pump(
      tester,
      card(
        score: const AnvScoreChip(72),
        actions: <Widget>[
          AnvRoundAction(
            icon: Icons.chat_rounded,
            tooltip: 'Open WhatsApp conversation',
            onPressed: () {},
          ),
        ],
      ),
    );
    expect(columnOf().width, lessThan(bare.width));
  });

  testWidgets('the whole card is the target when it is tappable', (
    tester,
  ) async {
    int taps = 0;
    await pump(tester, card(onTap: () => taps++));
    await tester.tap(find.byType(AnvLeadCard));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('chips wrap rather than clipping', (tester) async {
    await pump(
      tester,
      card(
        chips: const <Widget>[
          SizedBox(width: 120, height: 28, child: Text('Lead')),
          SizedBox(width: 120, height: 28, child: Text('WhatsApp')),
        ],
      ),
      width: 320,
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(Wrap), findsOneWidget);
  });

  testWidgets('it renders in dark without borrowing a light colour', (
    tester,
  ) async {
    await pump(tester, card(), brightness: Brightness.dark);
    final AnvColors dark = tester.element(find.byType(AnvLeadCard)).anv.colors;
    expect(boxOf(tester).color, dark.bgSurface);
    expect(
      tester.widget<Text>(find.text('Kavitha Balasubramanian')).style!.color,
      dark.textPrimary,
    );
  });
}
