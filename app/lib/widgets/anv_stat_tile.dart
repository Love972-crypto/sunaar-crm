import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// The four states component set `17:33` declares.
enum AnvStatTileState {
  /// `17:21` — `bg/surface` inside `border/subtle`, value on `text/primary`.
  normal,

  /// `17:25` — the whole tile turns `status/warning/*`.
  attention,

  /// `17:29` — the surface of `normal`, but value and caption drop to
  /// `text/tertiary` because there is nothing to read.
  empty,

  /// `3558:41018` — `status/success/*`.
  positive,
}

/// One KPI, on a tile.
///
/// ## Where its geometry comes from (`D-393`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, component set **Stat tile** `17:33` —
/// variants `17:21`, `17:25`, `17:29` and `3558:41018`. **Fifty-four instances**
/// across the file, so this is a shared component rather than one screen's card.
///
/// All four variants are geometrically identical — r12, pad 20, gap 4, a 1px
/// stroke — and differ only in their colour triplet. The label stays
/// `text/secondary` in every state, including the two that tint their value and
/// caption; that is the variants' own binding, not a simplification.
///
/// ## Why `valueFirst` exists
///
/// The master puts the label above the value. Fifteen instances do the
/// opposite, and all fifteen are the Sales-overview family — every band, both
/// modes (`56:508` / `56:512` / `56:516`, `63:3369`…, `66:1378`…, `600:19448`…,
/// `288:16148`…). The other thirty-nine follow the master. Fifteen frames drawn
/// the same way is a decision, not a slip, so the order is a flag.
class AnvStatTile extends StatelessWidget {
  const AnvStatTile({
    super.key,
    required this.label,
    required this.value,
    this.caption,
    this.state = AnvStatTileState.normal,
    this.valueFirst = false,
    this.onTap,
  });

  /// `17:22` — `label/sm` 13/16 Medium on `text/secondary`, in every state.
  final String label;

  /// `17:23` — `display/md` 32/40 Bold. Its colour is the state's.
  final String value;

  /// `17:24` — `body/sm` 13/18 Regular. Absent on the twenty-four instances
  /// that carry only two texts, and the tile then draws two lines.
  final String? caption;

  final AnvStatTileState state;

  /// Sales overview leads with the number; everything else leads with the word.
  final bool valueFirst;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final (
      Color bg,
      Color border,
      Color valueColor,
      Color captionColor,
    ) = switch (state) {
      AnvStatTileState.normal => (
        c.bgSurface,
        c.borderSubtle,
        c.textPrimary,
        c.textTertiary,
      ),
      AnvStatTileState.attention => (
        c.statusWarningBg,
        c.statusWarningBorder,
        c.statusWarningFg,
        c.statusWarningFg,
      ),
      AnvStatTileState.empty => (
        c.bgSurface,
        c.borderSubtle,
        c.textTertiary,
        c.textTertiary,
      ),
      AnvStatTileState.positive => (
        c.statusSuccessBg,
        c.statusSuccessBorder,
        c.statusSuccessFg,
        c.statusSuccessFg,
      ),
    };

    final Widget labelText = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AnvType.labelSm.copyWith(color: c.textSecondary),
    );
    final Widget valueText = Text(
      value,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AnvType.displayMd.copyWith(color: valueColor),
    );

    final Widget body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (valueFirst) valueText else labelText,
        const SizedBox(height: AnvComponentGeometry.statTileGap),
        if (valueFirst) labelText else valueText,
        if (caption != null) ...<Widget>[
          const SizedBox(height: AnvComponentGeometry.statTileGap),
          Text(
            caption!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: AnvType.bodySm.copyWith(color: captionColor),
          ),
        ],
      ],
    );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.statTileRadius,
        ),
        border: Border.all(
          color: border,
          width: AnvComponentGeometry.statTileBorderWidth,
        ),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(
            AnvComponentGeometry.statTileRadius,
          ),
          child: Padding(
            padding: const EdgeInsets.all(AnvComponentGeometry.statTilePad),
            child: body,
          ),
        ),
      ),
    );
  }
}
