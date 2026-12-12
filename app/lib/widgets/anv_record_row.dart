import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// The contract stores the two weights as numbers because the Type collection
/// carries `label/md` at Medium and `caption` at Regular, and these are 500 and
/// 500 respectively — measured, not chosen. 500 is index 4 in
/// [FontWeight.values], which runs w100…w900.
FontWeight _weight(int w) => FontWeight.values[(w ~/ 100) - 1];

/// What a list becomes below 1024 — a full-bleed row, not a floating card.
///
/// ## Where its geometry comes from (`D-376`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Departments Mobile 390** `67:1941`:
/// list `600:7197`, active row `600:7198`, inactive row `600:7265`, icon slot
/// `600:7199`, meta chips `600:7205` and `600:7208`, row menu `600:7211`.
/// Confirmed against **Tablet 834** `66:1690`, whose rows are the same
/// composition at 786 — which is why one widget serves both compact bands.
///
/// ## It is not `Record card (mobile)` `15:67`, and nothing had to give way
///
/// `15:67` is a **card**: 342 wide, radius 12, a border on four sides, 16
/// padding, and label/value pairs (*"Emp code / EMP-04182"*). This is a
/// **list row**: the full band width, no radius, a **bottom divider only**,
/// 12/16 padding, and chips. Two components for two jobs. That makes it a
/// different case from `D-373` §2, where a screen frame and a governed row
/// disagreed about the same thing.
///
/// ## Three metadata shapes, and one frame row uses all three
///
/// `600:7265` carries a `Status chip` instance for *state*, a meta chip for
/// *metadata*, and its table sibling carries a 20-tall tag for the same
/// metadata in a cell. So:
///
/// * [AnvChip] — state. 24 tall, an 8px dot, a border, 13/Medium.
/// * `AnvTableTag` — metadata in a table cell. 20 tall, no glyph.
/// * [AnvMetaChip] — metadata in a row. 24 tall, a **12px glyph** where the
///   chip has its dot, no border, 12/Medium.
class AnvRecordRow extends StatelessWidget {
  const AnvRecordRow({
    super.key,
    required this.title,
    this.icon,
    this.titleTrailing = const <Widget>[],
    this.subtitle,
    this.chips = const <Widget>[],
    this.trailing,
    this.onTap,
    this.muted = false,
  });

  /// The record's name. `600:7202` — 14/Medium, `text/primary`, or
  /// `text/secondary` when [muted].
  final String title;

  /// The 22×22 leading glyph. The frame's slot carries **no fill and no
  /// border** — it is a glyph, not a tile, which is why this takes an icon
  /// rather than a widget.
  ///
  /// **The inactive row's slot `600:7266` is EMPTY in the frame.** The shipped
  /// screen draws a muted glyph there, and an empty 22×22 frame reads as an
  /// oversight rather than a decision, so a caller may pass one. Recorded in
  /// `D-376` rather than silently followed either way.
  final IconData? icon;

  /// Sits beside the title, spaced by the name row's own gap of 8.
  ///
  /// A LIST because the frames put up to two there: Designations `289:13985`
  /// carries a level chip, and `289:14075` carries `Inactive` in the same slot.
  /// The frames never draw both at once — their inactive fixture has no level —
  /// but the data allows it, so the screen may pass both (`D-377`).
  final List<Widget> titleTrailing;

  /// `600:7203` — *"Head: Meera Nair"*. Omitted entirely when there is none,
  /// which is why the frame's rows are 128, 104, 98 and 78 tall.
  final String? subtitle;

  /// [AnvMetaChip]s, wrapped rather than clipped.
  final List<Widget> chips;

  /// The row menu. `600:7211` is 20×20 of three 3px dots.
  final Widget? trailing;

  final VoidCallback? onTap;

  /// An inactive record: the title drops to `text/secondary` (`600:7269`).
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;

    final Widget row = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AnvComponentGeometry.recordRowPadX,
        vertical: AnvComponentGeometry.recordRowPadY,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: AnvComponentGeometry.recordRowIcon,
            height: AnvComponentGeometry.recordRowIcon,
            child: icon == null
                ? null
                : Icon(
                    icon,
                    size: AnvComponentGeometry.recordRowIcon,
                    color: muted ? c.textTertiary : c.textLink,
                  ),
          ),
          const SizedBox(width: AnvComponentGeometry.recordRowGap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: AnvType.labelMd.copyWith(
                          color: muted ? c.textSecondary : c.textPrimary,
                          fontWeight: _weight(
                            AnvComponentGeometry.recordRowTitleWeight,
                          ),
                        ),
                      ),
                    ),
                    for (final Widget t in titleTrailing) ...<Widget>[
                      const SizedBox(
                        width: AnvComponentGeometry.recordRowChipGap,
                      ),
                      t,
                    ],
                  ],
                ),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(height: AnvComponentGeometry.recordRowMainGap),
                  Text(
                    subtitle!,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AnvType.bodySm.copyWith(color: c.textSecondary),
                  ),
                ],
                if (chips.isNotEmpty) ...<Widget>[
                  const SizedBox(height: AnvComponentGeometry.recordRowMainGap),
                  Wrap(
                    spacing: AnvComponentGeometry.recordRowChipGap,
                    runSpacing: AnvComponentGeometry.recordRowMainGap,
                    children: chips,
                  ),
                ],
              ],
            ),
          ),
          if (trailing != null) ...<Widget>[
            const SizedBox(width: AnvComponentGeometry.recordRowGap),
            trailing!,
          ],
        ],
      ),
    );

    return DecoratedBox(
      // A bottom rule, not a card. `600:7198` has strokeTop/Right/Left 0 and
      // strokeBottom 1, and the list `600:7197` sets itemSpacing 0 — so the
      // rows meet, and the divider is the only thing between them.
      decoration: BoxDecoration(
        color: c.bgSurface,
        border: Border(
          bottom: BorderSide(
            color: c.borderSubtle,
            width: AnvComponentGeometry.recordRowDividerThickness,
          ),
        ),
      ),
      child: onTap == null
          ? row
          : Material(
              type: MaterialType.transparency,
              child: InkWell(onTap: onTap, child: row),
            ),
    );
  }
}

/// A piece of metadata inside an [AnvRecordRow] — a branch, a headcount.
///
/// `600:7205` and `600:7208`: 24 tall at radius 999, padded 4/10/4/8 with a gap
/// of 6, filled `bg/hover` with **no border**, carrying a 12×12 glyph and a
/// 12/Medium `text/secondary` label.
///
/// It is deliberately not [AnvChip]: that one carries **state**, so it has an
/// 8px dot where this has a glyph, a border where this has none, and a 13/Medium
/// label. One frame row uses both, which is how the distinction was read.
class AnvMetaChip extends StatelessWidget {
  const AnvMetaChip({super.key, required this.label, this.icon});

  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgHover,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.metaChipRadius,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(
          AnvComponentGeometry.metaChipPadLeft,
          AnvComponentGeometry.metaChipPadY,
          AnvComponentGeometry.metaChipPadRight,
          AnvComponentGeometry.metaChipPadY,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(
                icon,
                size: AnvComponentGeometry.metaChipIcon,
                color: c.textTertiary,
              ),
              const SizedBox(width: AnvComponentGeometry.metaChipGap),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AnvType.caption.copyWith(
                  color: c.textSecondary,
                  fontWeight: _weight(
                    AnvComponentGeometry.metaChipTextWeight,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
