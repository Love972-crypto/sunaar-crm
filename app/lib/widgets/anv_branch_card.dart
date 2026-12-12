import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

import 'anv_chip.dart';

/// The contract stores both weights as numbers because the Type collection
/// carries `label/md` at Medium and `caption` at Regular, and the frame draws
/// Semi Bold and Bold. Index is weight/100 − 1 in [FontWeight.values].
FontWeight _weight(int w) => FontWeight.values[(w ~/ 100) - 1];

/// The Branches list below 1024 — a card, where its two sibling list screens
/// are rows.
///
/// ## Where its geometry comes from (`D-380`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Branches Mobile 390** `65:1205`:
/// list `600:6801`, card `600:6802`, tile `600:6803`, title row `600:6806`,
/// meta chips `600:6809` / `600:6811`, subtitle `600:6813`, chips `600:6815` /
/// `600:6818`, chevron `600:6821`.
///
/// ## Why it is a card when Departments and Designations are rows
///
/// Because its own frame draws one, and its own code already did. The
/// disagreement is **between sibling screens**, not between a frame and the
/// repository, and the owner ruled that a frame is the visual authority for its
/// own surface (`D-379` §1). The three list screens will not match one another.
///
/// ## Its chip is a fourth pill geometry, and that is recorded debt
///
/// 20 tall at pad 2/6 with a 12px glyph, a `border/default` stroke and a
/// 12/**Bold** label. Not `AnvTableTag` (2/8, no glyph, Semi Bold), not
/// `AnvMetaChip` (24, 4/10/4/8, no border, Medium), not [AnvChip] (24, a dot,
/// 13/Medium). Four geometries for two jobs is queued for reconciliation
/// (`D-379` §2); this is built as measured so the screen matches its frame in
/// the meantime.
class AnvBranchCard extends StatelessWidget {
  const AnvBranchCard({
    super.key,
    required this.title,
    required this.icon,
    this.meta = const <Widget>[],
    this.subtitle,
    this.chips = const <Widget>[],
    this.onTap,
  });

  /// `600:6807` — 14/Semi Bold `text/primary`.
  final String title;

  /// The glyph inside the 44×44 tile. The tile is filled `bg/selected` and the
  /// glyph is `text/link` — a tinted tile, unlike the record row's bare glyph.
  final IconData icon;

  /// Sits to the right of the title on the same row, at gap 6. The frame puts
  /// the `Default` and code chips here (`600:6809`, `600:6811`).
  final List<Widget> meta;

  /// `600:6813` — *"Bengaluru • Mgr: Priya Ramachandran"*, 13/Regular on
  /// `text/tertiary`. Omitted when there is nothing to say.
  final String? subtitle;

  /// [AnvBranchChip]s, wrapped rather than clipped.
  final List<Widget> chips;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;

    final Widget body = Padding(
      padding: const EdgeInsets.all(AnvComponentGeometry.branchCardPad),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          DecoratedBox(
            decoration: BoxDecoration(
              color: c.bgSelected,
              borderRadius: BorderRadius.circular(
                AnvComponentGeometry.branchCardTileRadius,
              ),
            ),
            child: SizedBox(
              width: AnvComponentGeometry.branchCardTile,
              height: AnvComponentGeometry.branchCardTile,
              child: Center(
                child: Icon(
                  icon,
                  size: AnvComponentGeometry.branchCardTileIcon,
                  color: c.textLink,
                ),
              ),
            ),
          ),
          const SizedBox(width: AnvComponentGeometry.branchCardGap),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Flexible(
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: AnvType.labelMd.copyWith(
                          color: c.textPrimary,
                          fontWeight: _weight(
                            AnvComponentGeometry.branchCardTitleWeight,
                          ),
                        ),
                      ),
                    ),
                    // `Flexible`, not a raw child: every meta chip took its
                    // natural width, so a 12-character branch code at 320px and
                    // 130% text overran the row by 42px with nothing able to
                    // shrink. `AnvBranchChip` already ellipsizes its own label,
                    // so constraining it here degrades to a clipped code rather
                    // than a broken row (`D-398`, found by the G7 sweep).
                    //
                    // `fit: FlexFit.loose` matters: a tight fit would make the
                    // chips share the free space with the title at EVERY width,
                    // not only where it is scarce.
                    for (final Widget m in meta) ...<Widget>[
                      const SizedBox(
                        width: AnvComponentGeometry.branchCardMetaGap,
                      ),
                      Flexible(child: m),
                    ],
                  ],
                ),
                if (subtitle != null) ...<Widget>[
                  const SizedBox(
                    height: AnvComponentGeometry.branchCardContentGap,
                  ),
                  Text(
                    subtitle!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: AnvType.bodySm.copyWith(color: c.textTertiary),
                  ),
                ],
                if (chips.isNotEmpty) ...<Widget>[
                  const SizedBox(
                    height: AnvComponentGeometry.branchCardContentGap,
                  ),
                  Wrap(
                    spacing: AnvComponentGeometry.branchCardChipsGap,
                    runSpacing: AnvComponentGeometry.branchCardContentGap,
                    children: chips,
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AnvComponentGeometry.branchCardGap),
          // `600:6821` — the affordance that says this card OPENS something.
          // Its row sibling has a three-dot menu instead, because that one edits
          // in place and this one navigates.
          Icon(
            Icons.chevron_right_rounded,
            size: AnvComponentGeometry.branchCardChevron,
            color: c.textSecondary,
          ),
        ],
      ),
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.branchCardRadius,
        ),
        border: Border.all(color: c.borderSubtle),
      ),
      child: onTap == null
          ? body
          : Material(
              type: MaterialType.transparency,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(
                  AnvComponentGeometry.branchCardRadius,
                ),
                child: body,
              ),
            ),
    );
  }
}

/// A chip inside an [AnvBranchCard].
///
/// `600:6815` and `600:6818` for metadata — `bg/hover` on a `border/default`
/// stroke — and `600:6809` / `600:6811` for state, which is the **same box** at
/// a status tone. That a status chip appears here at the metadata geometry,
/// rather than at `11:24`'s, is part of the debt `D-379` §2 queued.
class AnvBranchChip extends StatelessWidget {
  const AnvBranchChip({super.key, required this.label, this.icon, this.tone});

  final String label;
  final IconData? icon;

  /// Null for metadata. A tone paints the box from that status triplet, which
  /// is what `600:6809` (`chip · Default`, `status/info`) does.
  final AnvChipTone? tone;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final (Color bg, Color border, Color fg) = switch (tone) {
      null => (c.bgHover, c.borderDefault, c.textSecondary),
      AnvChipTone.success => (
        c.statusSuccessBg,
        c.statusSuccessBorder,
        c.statusSuccessFg,
      ),
      AnvChipTone.warning => (
        c.statusWarningBg,
        c.statusWarningBorder,
        c.statusWarningFg,
      ),
      AnvChipTone.danger => (
        c.statusDangerBg,
        c.statusDangerBorder,
        c.statusDangerFg,
      ),
      AnvChipTone.info => (c.statusInfoBg, c.statusInfoBorder, c.statusInfoFg),
      AnvChipTone.neutral => (c.bgHover, c.borderDefault, c.textSecondary),
    };

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.branchChipRadius,
        ),
        border: Border.all(color: border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: AnvComponentGeometry.branchChipPadX,
          vertical: AnvComponentGeometry.branchChipPadY,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (icon != null) ...<Widget>[
              Icon(icon, size: AnvComponentGeometry.branchChipIcon, color: fg),
              const SizedBox(width: AnvComponentGeometry.branchChipGap),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AnvType.caption.copyWith(
                  color: fg,
                  fontWeight: _weight(
                    AnvComponentGeometry.branchChipTextWeight,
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
