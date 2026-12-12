import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// One lead, below the data-table band.
///
/// ## Where the geometry comes from (`D-389`)
///
/// Figma file `bIRI07j8SI8A8AOzCxHGfg`, **Lead inbox**: tablet `63:2593` (in the
/// list `300:13939`) and mobile `63:550` (in `302:2333`). Both are the same
/// composition — a 44px avatar, a column of name / *"phone • city"* / chips, and
/// a right-hand rail of score and two round actions.
///
/// ## Radius 16, and that is measured
///
/// Every other card in this system is 12: `detailCard`, `formCard`, `taskItem`,
/// the List shell. This one is **16**, on both bands. Recorded as drawn rather
/// than rounded to the house value — if it is a mistake it is the frame's to
/// correct, not this widget's to hide.
///
/// ## The two bands differ in two numbers
///
/// The card pads 14/16 on tablet and a uniform 16 on mobile, and the rail stacks
/// at gap 6 on tablet against 4 on mobile. Nothing else changes, which is why
/// this takes a [compact] flag rather than two widgets.
class AnvLeadCard extends StatelessWidget {
  const AnvLeadCard({
    super.key,
    required this.initials,
    required this.name,
    required this.meta,
    this.chips = const <Widget>[],
    this.score,
    this.actions = const <Widget>[],
    this.onTap,
    this.compact = false,
  });

  /// `300:14175` — two letters on `action/primary/bg`. The avatar is the filled
  /// brand control, not a neutral tile.
  final String initials;

  /// `63:2595`'s first line — 14/Semi Bold `text/primary`.
  final String name;

  /// *"+919845033221 • Bengaluru"* — 13/Regular `text/secondary`. The frame
  /// joins phone and city with a bullet; the caller composes the string so a
  /// lead with neither renders nothing rather than a stray separator.
  final String meta;

  /// The stage and source chips, `288:13341`.
  final List<Widget> chips;

  /// `288:13348` — the score chip, when the lead has a score.
  final Widget? score;

  /// `288:13351` / `288:13353` — the two 32×32 round actions.
  final List<Widget> actions;

  final VoidCallback? onTap;

  /// Mobile: a uniform 16 pad and a rail gap of 4.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final Widget card = DecoratedBox(
      decoration: BoxDecoration(
        color: c.bgSurface,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.leadCardRadius,
        ),
        border: Border.all(
          color: c.borderSubtle,
          width: AnvComponentGeometry.leadCardBorderWidth,
        ),
      ),
      child: Padding(
        padding: compact
            ? const EdgeInsets.all(AnvComponentGeometry.leadCardPadMobile)
            : const EdgeInsets.symmetric(
                horizontal: AnvComponentGeometry.leadCardPadTabletX,
                vertical: AnvComponentGeometry.leadCardPadTablet,
              ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _Avatar(initials),
            const SizedBox(width: AnvComponentGeometry.leadCardGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AnvType.labelMd.copyWith(
                      color: c.textPrimary,
                      fontWeight: FontWeight.values[
                          (AnvComponentGeometry.leadCardTitleWeight ~/ 100) - 1],
                    ),
                  ),
                  if (meta.isNotEmpty) ...<Widget>[
                    const SizedBox(
                      height: AnvComponentGeometry.leadCardLineGap,
                    ),
                    Text(
                      meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: AnvType.labelSm.copyWith(color: c.textSecondary),
                    ),
                  ],
                  if (chips.isNotEmpty) ...<Widget>[
                    const SizedBox(
                      height: AnvComponentGeometry.leadCardLineGap,
                    ),
                    Wrap(
                      spacing: AnvSpace.s75,
                      runSpacing: AnvSpace.s75,
                      children: chips,
                    ),
                  ],
                ],
              ),
            ),
            if (score != null || actions.isNotEmpty) ...<Widget>[
              const SizedBox(width: AnvComponentGeometry.leadCardGap),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  ?score,
                  for (final Widget a in actions) ...<Widget>[
                    SizedBox(
                      height: compact
                          ? AnvComponentGeometry.leadCardRailGapMobile
                          : AnvComponentGeometry.leadCardRailGapTablet,
                    ),
                    a,
                  ],
                ],
              ),
            ],
          ],
        ),
      ),
    );

    if (onTap == null) return card;
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.leadCardRadius,
        ),
        child: card,
      ),
    );
  }
}

/// `300:14175` — 44×44 of `action/primary/bg` with the lead's initials.
class _Avatar extends StatelessWidget {
  const _Avatar(this.initials);

  final String initials;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Container(
      width: AnvComponentGeometry.leadCardAvatar,
      height: AnvComponentGeometry.leadCardAvatar,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: c.actionPrimaryBg,
        shape: BoxShape.circle,
      ),
      child: Text(
        initials,
        style: AnvType.labelMd.copyWith(
          color: c.actionPrimaryFg,
          fontWeight: FontWeight.values[
              (AnvComponentGeometry.leadCardAvatarWeight ~/ 100) - 1],
        ),
      ),
    );
  }
}

/// `288:13348` — the lead's score, as a `status/success/*` pill.
class AnvScoreChip extends StatelessWidget {
  const AnvScoreChip(this.score, {super.key});

  final int score;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    return Container(
      height: AnvComponentGeometry.leadCardScoreHeight,
      alignment: Alignment.center,
      padding: const EdgeInsets.symmetric(horizontal: AnvSpace.s150),
      decoration: BoxDecoration(
        color: c.statusSuccessBg,
        borderRadius: BorderRadius.circular(
          AnvComponentGeometry.leadCardScoreRadius,
        ),
        border: Border.all(color: c.statusSuccessBorder),
      ),
      child: Text(
        '$score',
        style: AnvType.caption.copyWith(
          color: c.statusSuccessFg,
          fontWeight: FontWeight.values[
              (AnvComponentGeometry.leadCardScoreWeight ~/ 100) - 1],
        ),
      ),
    );
  }
}

/// `288:13351` — one of the card's round actions.
class AnvRoundAction extends StatelessWidget {
  const AnvRoundAction({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onPressed,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    // The SizedBox is OUTERMOST. A Material with a CircleBorder inside an
    // unbounded column expands to fill it — measured at 100000x100000 before
    // this was moved out.
    return SizedBox(
      width: AnvComponentGeometry.leadCardActionSize,
      height: AnvComponentGeometry.leadCardActionSize,
      child: Tooltip(
        message: tooltip,
        child: Material(
          color: c.bgHover,
          shape: const CircleBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Icon(
              icon,
              size: AnvComponentGeometry.menuIcon,
              color: c.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}
