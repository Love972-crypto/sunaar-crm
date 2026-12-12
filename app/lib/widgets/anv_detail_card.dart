import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// A read-only record's fields, on a card.
///
/// ## Where its geometry comes from (`D-382`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Branch detail Desktop 1280**
/// `532:2846`: sections `532:3047`, cards `600:21288` (*Branch info*) and
/// `600:21313` (*Location & geofence*), rows `600:21290` / `600:21296` /
/// `600:21321`, dividers as 1px `RECTANGLE`s at the card's inner width.
/// Confirmed against **Tablet 834** `4072:11363`, whose cards are the same
/// composition at 381 — its rows are taller (78 against 62) only because the
/// same label and value wrap in a narrower card.
///
/// ## It is not `Section card` `17:34`, and that is not a divergence
///
/// The governed card puts its title in a **56-tall header band** at pad 16/20
/// above a **full-bleed** divider, with a content slot at gap 8. This one
/// carries its title as a direct child at pad 18/20 gap 12, and insets its
/// dividers to the content.
///
/// That looked like something to settle until the file was counted: **`17:34`
/// has zero instances anywhere**, and so do `Menu` `34:70` and `List item`
/// `35:108` (`D-381`). The governed card is not a rule these frames broke — it
/// is a component no frame in any wave has ever used.
///
/// ## Every type value lands on a token
///
/// `heading/sm` 16/24 Semi Bold for the title, `label/md` 14/20 Medium for the
/// label, `caption` 12/16 Regular for the helper and the value. First component
/// in this track that needs **no weight override at all**.
class AnvDetailCard extends StatelessWidget {
  const AnvDetailCard({
    super.key,
    required this.title,
    required this.rows,
    this.trailing,
  });

  /// `600:21289` — 16/24 Semi Bold on `text/primary`.
  final String title;

  /// [AnvDetailRow]s. A 1px rule is drawn **between** them and never after the
  /// last, which is what `600:21288`'s alternating children do.
  final List<Widget> rows;

  /// Sits on the title line. The frames draw nothing here; the screen's own
  /// status chip and actions go in it (`D-382`).
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.detailCardRadius,
        ),
        border: Border.all(color: c.borderSubtle),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.detailCardPadX,
          vertical: AnvComponentGeometry.detailCardPadY,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Row(
              children: <Widget>[
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AnvType.headingSm.copyWith(color: c.textPrimary),
                  ),
                ),
                if (trailing != null) ...<Widget>[
                  const SizedBox(width: AnvComponentGeometry.detailCardGap),
                  trailing!,
                ],
              ],
            ),
            for (int i = 0; i < rows.length; i++) ...<Widget>[
              const SizedBox(height: AnvComponentGeometry.detailCardGap),
              if (i > 0) ...<Widget>[
                // The rule sits BETWEEN rows. A trailing one would draw a line
                // under the last field and above nothing.
                SizedBox(
                  height: AnvComponentGeometry.detailCardDividerThickness,
                  child: ColoredBox(color: c.borderSubtle),
                ),
                const SizedBox(height: AnvComponentGeometry.detailCardGap),
              ],
              rows[i],
            ],
          ],
        ),
      ),
    );
  }
}

/// One field inside an [AnvDetailCard]: a label, an optional sentence of help,
/// and the value.
///
/// `600:21290` — HORIZONTAL at gap 12, padded 12 top and bottom and nothing at
/// the sides, because the card already pays for that. The left block is a
/// `VERTICAL` at gap 2; the value sits opposite it.
///
/// The frame's rows are **62** tall with a helper and **44** without
/// (`600:21321`), which falls out of the content rather than being set.
class AnvDetailRow extends StatelessWidget {
  const AnvDetailRow({
    super.key,
    required this.label,
    required this.value,
    this.helper,
  });

  /// 14/20 Medium on `text/primary`.
  final String label;

  /// 12/16 Regular on `text/secondary`. A widget rather than a string, because
  /// some fields carry a chip or a link where the frames draw plain text.
  final Widget value;

  /// The sentence under the label — *"Cannot be changed once people are
  /// assigned."* Omitted entirely when there is none, which is what makes a row
  /// 44 instead of 62.
  final String? helper;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(
        vertical: AnvComponentGeometry.detailCardRowPadY,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  label,
                  style: AnvType.labelMd.copyWith(color: c.textPrimary),
                ),
                if (helper != null) ...<Widget>[
                  const SizedBox(
                    height: AnvComponentGeometry.detailCardLabelGap,
                  ),
                  Text(
                    helper!,
                    style: AnvType.caption.copyWith(color: c.textSecondary),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AnvComponentGeometry.detailCardRowGap),
          DefaultTextStyle.merge(
            style: AnvType.caption.copyWith(color: c.textSecondary),
            textAlign: TextAlign.end,
            child: value,
          ),
        ],
      ),
    );
  }
}
