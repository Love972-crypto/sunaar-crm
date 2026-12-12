import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// A labelled-fact card: an optional title row, then icon + label + value rows.
///
/// ## Where its geometry comes from (`D-391`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Customer 360**. Desktop `55:316` —
/// *Details* `55:492`, *Consent* `55:532`, *Tasks* `55:542`. Tablet `63:2791` —
/// `63:2851` / `63:2892` / `63:2900`. Mobile `65:1128` — `65:1157` / `65:1174`
/// / `65:1150`. Nine cards, one composition.
///
/// ## It is not [AnvDetailCard]
///
/// That one is r12 at pad 18/20 with a 1px rule between every row and a 16/24
/// Semi Bold title sitting as a direct child. This one has **no rules at all**,
/// a 14/20 Semi Bold title in its own 20/14 header row, and a body of rows at
/// gap 12 that each begin with an 18x18 icon slot. A settings form and a
/// read-only record look alike from a distance and pad differently everywhere
/// it matters.
///
/// ## The mobile band pads twice, and that is drawn
///
/// On desktop and tablet the card frame pads 0 and its `b` section pads 20/16.
/// On mobile the CARD pads 16 and `b` pads another 16/12 inside it, so a row
/// starts **32** from the card edge against 20 on the wider bands. All three
/// mobile cards do it, so it is the band's pattern rather than one frame's
/// slip. Recorded as drawn; `anv_record_card_render_test.dart` says in as many
/// words that changing it is a frame change, not a widget tidying itself up.
class AnvRecordCard extends StatelessWidget {
  const AnvRecordCard({
    super.key,
    required this.rows,
    this.title,
    this.action,
    this.compact = false,
  });

  /// The body's children — normally [AnvRecordRowLine]s, but any widget is
  /// allowed so a screen can drop in its own block (the score explainer, a
  /// chip wrap) without this widget learning about it.
  final List<Widget> rows;

  /// `55:534` — 14/20 Semi Bold on `text/primary`. A card with no title draws
  /// no header row at all, which is what *Details* `55:492` does.
  final String? title;

  /// `55:535` — 13/16 Medium on `text/link`, at the far end of the title row.
  final Widget? action;

  /// The mobile band: the card pads 16 and the sections pad again inside it.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final double padX = compact
        ? AnvComponentGeometry.recordCardBodyPadXMobile
        : AnvComponentGeometry.recordCardBodyPadX;
    final double padY = compact
        ? AnvComponentGeometry.recordCardBodyPadYMobile
        : AnvComponentGeometry.recordCardBodyPadY;
    final double headerPadX = compact
        ? AnvComponentGeometry.recordCardBodyPadXMobile
        : AnvComponentGeometry.recordCardHeaderPadX;
    final double headerPadY = compact
        ? AnvComponentGeometry.recordCardBodyPadYMobile
        : AnvComponentGeometry.recordCardHeaderPadY;

    final Widget inner = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (title != null)
          Padding(
            padding: EdgeInsets.symmetric(
              horizontal: headerPadX,
              vertical: headerPadY,
            ),
            child: Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    title!,
                    style: AnvType.labelMd.copyWith(
                      color: c.textPrimary,
                      fontWeight:
                          FontWeight.values[(AnvComponentGeometry
                                      .recordCardTitleWeight ~/
                                  100) -
                              1],
                    ),
                  ),
                ),
                ?action,
              ],
            ),
          ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: padX, vertical: padY),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (int i = 0; i < rows.length; i++) ...<Widget>[
                if (i > 0)
                  SizedBox(
                    height: compact
                        ? AnvComponentGeometry.recordCardRowGapMobile
                        : AnvComponentGeometry.recordCardRowGap,
                  ),
                rows[i],
              ],
            ],
          ),
        ),
      ],
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.recordCardRadius,
        ),
        border: Border.all(
          color: c.borderSubtle,
          width: AnvComponentGeometry.recordCardBorderWidth,
        ),
      ),
      child: compact
          ? Padding(
              padding: const EdgeInsets.all(
                AnvComponentGeometry.recordCardPadMobile,
              ),
              child: inner,
            )
          : inner,
    );
  }
}

/// One `r` inside an [AnvRecordCard]: an icon slot, a fixed label column and a
/// value that fills.
///
/// The two texts carry **different line heights** — the label is `body/sm`
/// 13/18 Regular on `text/tertiary`, the value `label/sm` 13/16 Medium on
/// `text/primary`. Measured on `288:13801` / `288:13802` rather than levelled
/// to one ramp.
class AnvRecordRowLine extends StatelessWidget {
  const AnvRecordRowLine({
    super.key,
    required this.label,
    required this.value,
    this.icon,
  });

  /// `288:13801` — a FIXED 110 column, so every value in a card starts at the
  /// same x whatever its label says.
  final String label;

  /// `288:13802` — FILL.
  final String value;

  /// `288:13800` is an 18x18 slot at radius 4 with **no fill of its own**; the
  /// icon instance inside it is what draws. A row with no icon keeps the slot's
  /// width so its label still lines up with the rows that have one.
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        SizedBox(
          width: AnvComponentGeometry.recordCardIconSlot,
          height: AnvComponentGeometry.recordCardIconSlot,
          child: icon == null
              ? null
              : Icon(
                  icon,
                  size: AnvComponentGeometry.recordCardIconSlot,
                  color: c.textTertiary,
                ),
        ),
        const SizedBox(width: AnvComponentGeometry.recordCardRowGapX),
        SizedBox(
          width: AnvComponentGeometry.recordCardLabelWidth,
          child: Text(
            label,
            style: AnvType.bodySm.copyWith(color: c.textTertiary),
          ),
        ),
        const SizedBox(width: AnvComponentGeometry.recordCardRowGapX),
        Expanded(
          child: Text(
            value,
            style: AnvType.labelSm.copyWith(color: c.textPrimary),
          ),
        ),
      ],
    );
  }
}

/// The score explainer `288:13819` — a heading and its bullets, indented so
/// they hang under the LABEL column rather than under the icon.
class AnvRecordWhy extends StatelessWidget {
  const AnvRecordWhy({super.key, required this.title, required this.lines});

  final String title;
  final List<String> lines;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Padding(
      padding: const EdgeInsets.only(
        left: AnvComponentGeometry.recordCardWhyPadLeft,
        bottom: AnvComponentGeometry.recordCardWhyPadBottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            title,
            style: AnvType.caption.copyWith(
              color: c.textTertiary,
              fontWeight:
                  FontWeight.values[(AnvComponentGeometry
                              .recordCardWhyTitleWeight ~/
                          100) -
                      1],
            ),
          ),
          for (final String line in lines) ...<Widget>[
            const SizedBox(height: AnvComponentGeometry.recordCardWhyGap),
            Text(line, style: AnvType.caption.copyWith(color: c.textTertiary)),
          ],
        ],
      ),
    );
  }
}
