import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// The **Status chip** — a small labelled pill that states a record's status.
///
/// Measured from component set `11:24` in Figma file `bIRI07j8SI8A8AOzCxHGfg`
/// on 8-Sep-2026 (`D-366`): Success `11:9`, Warning `11:12`, Danger `11:15`,
/// Info `11:18`, Neutral `11:21`.
///
/// ## The dot is not decoration here
///
/// Unlike [AnvNotice], where a sentence always carries the meaning, a chip is
/// often the *only* thing saying what state a row is in — so its label does the
/// work and the tone only reinforces it. The chip therefore never ships without
/// a [label]; there is no icon-only form in the component set and none is
/// offered here.
///
/// ## Neutral is the tone that could not be derived
///
/// Four tones are a `status/<tone>` triplet. Neutral is `bg/hover` +
/// `border/default` + `text/secondary` — no rule would have produced that from
/// the pattern, which is exactly why it was read off the frame rather than
/// inferred.

/// Mirrors the `Tone` variant property, and the legacy `AppChipVariant` member
/// names where they agree, so a migration is close to a rename.
enum AnvChipTone {
  /// `11:9` — specimen label *"Approved"*.
  success,

  /// `11:12` — *"Pending"*.
  warning,

  /// `11:15` — *"Rejected"*.
  danger,

  /// `11:18` — *"In review"*.
  info,

  /// `11:21` — *"Draft"*. The only tone outside the status family.
  neutral,
}

class AnvChip extends StatelessWidget {
  const AnvChip({
    super.key,
    required this.label,
    this.tone = AnvChipTone.neutral,
  });

  /// What the state is, in words. Required and with no default — the specimen
  /// labels in the frames are examples, not copy this component may ship.
  final String label;

  final AnvChipTone tone;

  Color _bg(AnvColors c) => switch (tone) {
    AnvChipTone.success => c.statusSuccessBg,
    AnvChipTone.warning => c.statusWarningBg,
    AnvChipTone.danger => c.statusDangerBg,
    AnvChipTone.info => c.statusInfoBg,
    AnvChipTone.neutral => c.bgHover,
  };

  Color _border(AnvColors c) => switch (tone) {
    AnvChipTone.success => c.statusSuccessBorder,
    AnvChipTone.warning => c.statusWarningBorder,
    AnvChipTone.danger => c.statusDangerBorder,
    AnvChipTone.info => c.statusInfoBorder,
    AnvChipTone.neutral => c.borderDefault,
  };

  Color _ink(AnvColors c) => switch (tone) {
    AnvChipTone.success => c.statusSuccessFg,
    AnvChipTone.warning => c.statusWarningFg,
    AnvChipTone.danger => c.statusDangerFg,
    AnvChipTone.info => c.statusInfoFg,
    AnvChipTone.neutral => c.textSecondary,
  };

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final Color ink = _ink(c);

    // The height is the contract's, but it is a MINIMUM rather than a fixed box:
    // at a large text scale a fixed 24 would clip the label, and a status a
    // reader cannot read is worse than one that grows.
    //
    // DecoratedBox + Padding, NOT Container. Every stroke in this file's
    // component sets is `strokeAlign: INSIDE`, so the frame's 24 INCLUDES the
    // border and its padding is measured from the outer edge. Flutter's
    // Container adds a border's width to its child's inset, which would make
    // this chip 26 — 2px taller than the frame, on every instance. DecoratedBox
    // paints without taking part in layout, which is what an inside stroke does.
    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: AnvComponentGeometry.chipHeight,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: _bg(c),
          border: Border.all(
            color: _border(c),
            width: AnvComponentGeometry.dividerThickness,
          ),
          borderRadius: BorderRadius.circular(AnvComponentGeometry.chipRadius),
        ),
        child: Padding(
          padding: const EdgeInsets.only(
            left: AnvComponentGeometry.chipPadLeft,
            right: AnvComponentGeometry.chipPadRight,
            top: AnvComponentGeometry.chipPadY,
            bottom: AnvComponentGeometry.chipPadY,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: <Widget>[
              ExcludeSemantics(
                child: Container(
                  width: AnvComponentGeometry.chipIndicator,
                  height: AnvComponentGeometry.chipIndicator,
                  decoration: BoxDecoration(color: ink, shape: BoxShape.circle),
                ),
              ),
              const SizedBox(width: AnvComponentGeometry.chipGap),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: AnvType.labelSm.copyWith(color: ink),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
