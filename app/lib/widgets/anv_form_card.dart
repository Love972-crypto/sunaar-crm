import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// The section card a full-page **form** is built from, and the sticky action
/// bar that closes it.
///
/// ## Where the geometry comes from (`D-384`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **New branch Desktop 1280** `528:2405`:
/// Form body `528:2553`, cards `600:21132` (*Branch details*), `600:21204`
/// (*Location & geofence*) and `600:21254` (*Manager & status*), header rows
/// `600:21133` / `600:21205` / `600:21255`, fields rows `600:21135` /
/// `600:21207` / `600:21257`, action bar `528:2577`. Confirmed against
/// **Tablet 834** `4072:11030`, whose cards are the same composition at 730.
///
/// ## Three cards in this codebase, and why this is the third
///
/// | | radius | pad | title | rules |
/// |---|---|---|---|---|
/// | `AnvSection` | 16 | a uniform 20 | `heading/sm` as a direct child | none |
/// | `AnvDetailCard` | 12 | 18/20 | `heading/sm` as a direct child | BETWEEN rows |
/// | this | 12 | **0/20** | `label/md` Semi Bold in a **48-tall row** | one, under the header |
///
/// The inset is the part worth naming: the card pads 20 horizontally and
/// **nothing** vertically, the header row pads another 14/20 inside that, and
/// the fields row pads another 20. So the title and the fields both sit at 40
/// from the card's edge while the rule between them sits at 20. A single
/// `EdgeInsets.all(20)` cannot produce that, and neither can the other two
/// cards.
///
/// ## The mobile band is not a source
///
/// `4072:9484` keeps the desktop's two-column `fields` row at 390, giving each
/// column **101px** to hold a 269px helper sentence — the labels are cut
/// mid-word in the frame's own render. `D-383` measures it, `check-frame-overflow`
/// guards it and **Q-OVF-1 is open with the owner**. Until it is ruled on, this
/// card lays its fields out in **one column below 600**, which is the only
/// buildable reading and what the tablet composition already implies.
class AnvFormCard extends StatelessWidget {
  const AnvFormCard({
    super.key,
    required this.title,
    required this.columns,
    this.leading = const <Widget>[],
    this.trailing = const <Widget>[],
  });

  /// `600:21134` — 14 Semi Bold on `text/primary`. `label/md` is 14/20 MEDIUM,
  /// so this is one of the components that carries a weight override.
  final String title;

  /// One list per column. The frame draws **two**; a card with one column (none
  /// of the three here) simply fills the width.
  final List<List<Widget>> columns;

  /// Full-width blocks **above** the columns, spaced by the same `fieldGap`.
  ///
  /// Undrawn, and deliberately so. The frames draw no map, no place search, no
  /// verify action and no validation panel, but the repository is the authority
  /// on what the product *does* and all four have been on this form since Day 26
  /// (`D-384`). A map squeezed into a 442-wide column would be worse than the
  /// one it replaces, so they span.
  final List<Widget> leading;

  /// Full-width blocks **below** the columns. Same reason as [leading]; this is
  /// where the verify action and its result panel sit, after the fields they
  /// check.
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    // `anvBandFor` is the contract's own edge — mobile is 320..599.
    final bool oneColumn =
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';

    final List<List<Widget>> laid = oneColumn
        ? <List<Widget>>[columns.expand((List<Widget> x) => x).toList()]
        : columns;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(AnvComponentGeometry.formCardRadius),
        border: Border.all(
          color: c.borderSubtle,
          width: AnvComponentGeometry.formCardBorderWidth,
        ),
      ),
      child: Padding(
        // 0 vertically. The header row and the fields row pay for their own.
        padding: const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.formCardPadX,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              // `600:21133` is 48 tall INCLUDING its rule, because the stroke is
              // `INSIDE` and takes no part in Figma's layout — it paints over the
              // last pixel of the bottom padding. A Flutter rule is a real box, so
              // the bottom padding gives that pixel back; a symmetric 14 here
              // would make the header 49 and push every field down one pixel.
              padding: const EdgeInsets.fromLTRB(
                AnvComponentGeometry.formCardHeaderPadX,
                AnvComponentGeometry.formCardHeaderPadY,
                AnvComponentGeometry.formCardHeaderPadX,
                AnvComponentGeometry.formCardHeaderPadY -
                    AnvComponentGeometry.formCardHeaderRuleThickness,
              ),
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AnvType.labelMd.copyWith(
                  color: c.textPrimary,
                  fontWeight: FontWeight
                      .values[(AnvComponentGeometry.formCardTitleWeight ~/ 100) - 1],
                ),
              ),
            ),
            // Inset to the card's own 20, not full-bleed to its edge.
            SizedBox(
              height: AnvComponentGeometry.formCardHeaderRuleThickness,
              child: ColoredBox(color: c.borderSubtle),
            ),
            Padding(
              padding: const EdgeInsets.all(AnvComponentGeometry.formCardFieldsPad),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  for (final Widget w in leading) ...<Widget>[
                    w,
                    const SizedBox(
                      height: AnvComponentGeometry.formCardFieldGap,
                    ),
                  ],
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      for (int i = 0; i < laid.length; i++) ...<Widget>[
                        if (i > 0)
                          const SizedBox(
                            width: AnvComponentGeometry.formCardColumnGap,
                          ),
                        Expanded(child: _column(laid[i])),
                      ],
                    ],
                  ),
                  for (final Widget w in trailing) ...<Widget>[
                    const SizedBox(
                      height: AnvComponentGeometry.formCardFieldGap,
                    ),
                    w,
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _column(List<Widget> fields) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: <Widget>[
      for (int i = 0; i < fields.length; i++) ...<Widget>[
        if (i > 0) const SizedBox(height: AnvComponentGeometry.formCardFieldGap),
        fields[i],
      ],
    ],
  );
}

/// The bar that closes a form: a rule, then the actions pushed to the **end**.
///
/// `528:2577` — 68 tall, pad 14/28, gap 8, `primaryAxisAlignItems: MAX`, a 1px
/// rule on top only. Its first child is a validation sentence that grows to fill
/// the space (*"Branch name and code are required."*) and is **hidden** in every
/// band, so the frame shows what the slot is for without claiming the form is
/// invalid. The bar carries `Cancel` as a Ghost button and `Save branch` as a
/// Primary one; a third, Secondary button is drawn and hidden.
///
/// The mobile and tablet frames draw the same bar (`4072:9734`, `4072:11296`),
/// which is why it is a component rather than three hand-authored rows.
class AnvFormActionBar extends StatelessWidget {
  const AnvFormActionBar({super.key, required this.actions, this.message});

  /// Buttons, in the frame's order: Ghost first, Primary last.
  final List<Widget> actions;

  /// The sentence in the grow slot. Null renders nothing and lets the actions
  /// sit at the end, which is the state every frame draws.
  final Widget? message;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(
          top: BorderSide(
            color: c.borderSubtle,
            width: AnvComponentGeometry.formActionBarRuleThickness,
          ),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.formActionBarPadX,
          vertical: AnvComponentGeometry.formActionBarPadY,
        ),
        child: Row(
          children: <Widget>[
            Expanded(child: message ?? const SizedBox.shrink()),
            for (int i = 0; i < actions.length; i++) ...<Widget>[
              if (i > 0)
                const SizedBox(width: AnvComponentGeometry.formActionBarGap),
              actions[i],
            ],
          ],
        ),
      ),
    );
  }
}
