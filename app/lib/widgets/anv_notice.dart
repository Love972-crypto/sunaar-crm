import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// The **Inline notice** — the block that sits *above* the content it qualifies
/// rather than replacing it.
///
/// Measured from component set `136:202` in Figma file `bIRI07j8SI8A8AOzCxHGfg`
/// on 8-Sep-2026 (`D-365`): Warning `136:178`, Danger `136:186`, Info `136:194`,
/// Success `136:201`. The four are geometrically identical; only the tone
/// triplet changes.
///
/// ## Why this is not the state block
///
/// [AnvStateBlock] replaces the content — it is what a screen shows when there
/// is nothing to show. A notice qualifies content that **is on screen**, which
/// is why it can say *"Showing 41 of 63 people"* and a block never could.
/// `D-199` recorded the cost of confusing them: an OFFLINE frame drew a state
/// block reading *"Showing the last data we had"* above a table with no rows —
/// copy promising cached data on a screen that drew none.
///
/// It is the declared home of `partial`, `partial-page`, `partial-data` and
/// `stale` (Tone=Info) in `tools/state-homes.json` — eighteen declarations
/// across wave W2 alone.
///
/// ## The indicator is a dot, and the tone is spoken
///
/// The frames draw an **8px dot** in the tone's foreground, not a glyph. The
/// legacy `AppInlineNotice` draws an icon and its comment gives the reason —
/// *"so meaning is never carried by colour alone"*. That rationale is sound and
/// the frames still win on appearance, because the meaning here is not carried
/// by colour at all: every variant leads with a **sentence** that says what is
/// true. What the icon was reaching for is served better by [Semantics] — the
/// tone is announced in words to a screen reader, which no glyph does.
///
/// ## What was left behind
///
/// `dense` is not carried. The legacy widget offers it; **0 of its 31 call
/// sites pass it**, and the component set has no dense variant, so it would be
/// an unapproved treatment with no caller.

/// Which tone to draw. Mirrors the `Tone` variant property exactly, and the
/// legacy `AppInlineNoticeTone` member names, so a migration is a rename.
enum AnvNoticeTone {
  /// The default, and the tone `state-homes.json` names for `stale`.
  /// Specimen: *"This is a snapshot from 09:12 AM"*.
  info,

  /// Something completed, or a reassurance that nothing was lost.
  /// Specimen: *"All 63 rows loaded"*. The one tone drawn with no action.
  success,

  /// A caution the reader must act on. Specimen: *"Showing 41 of 63 people"*.
  warning,

  /// A failure, or a consequence that cannot be undone.
  /// Specimen: *"2 people were skipped and are not in this run"*.
  danger,
}

class AnvNotice extends StatelessWidget {
  const AnvNotice({
    super.key,
    required this.title,
    this.message,
    this.tone = AnvNoticeTone.info,
    this.actionLabel,
    this.onAction,
  }) : assert(
         (actionLabel == null) == (onAction == null),
         'Pass actionLabel and onAction together, or neither.',
       );

  /// The first line — what is true right now. Required, and with no default:
  /// the specimen strings in the frames are examples, not copy this component
  /// may put on a screen (`D-236`).
  final String title;

  /// The explanation beneath it. Optional — some notices are one sentence.
  final String? message;

  final AnvNoticeTone tone;

  /// A single action, drawn as a text link rather than a button. Must be passed
  /// together with [onAction]; the assert holds the pair.
  final String? actionLabel;
  final VoidCallback? onAction;

  /// The word a screen reader hears before the title, so the tone survives for
  /// a reader who cannot see the dot.
  String get _spokenTone => switch (tone) {
    AnvNoticeTone.info => 'Note',
    AnvNoticeTone.success => 'Success',
    AnvNoticeTone.warning => 'Warning',
    AnvNoticeTone.danger => 'Error',
  };

  Color _bg(AnvColors c) => switch (tone) {
    AnvNoticeTone.info => c.statusInfoBg,
    AnvNoticeTone.success => c.statusSuccessBg,
    AnvNoticeTone.warning => c.statusWarningBg,
    AnvNoticeTone.danger => c.statusDangerBg,
  };

  Color _border(AnvColors c) => switch (tone) {
    AnvNoticeTone.info => c.statusInfoBorder,
    AnvNoticeTone.success => c.statusSuccessBorder,
    AnvNoticeTone.warning => c.statusWarningBorder,
    AnvNoticeTone.danger => c.statusDangerBorder,
  };

  /// Title, message and action all take this. There is no separate body ink in
  /// this component — measured, not simplified.
  Color _ink(AnvColors c) => switch (tone) {
    AnvNoticeTone.info => c.statusInfoFg,
    AnvNoticeTone.success => c.statusSuccessFg,
    AnvNoticeTone.warning => c.statusWarningFg,
    AnvNoticeTone.danger => c.statusDangerFg,
  };

  @override
  Widget build(BuildContext context) {
    final AnvColors c = context.anv.colors;
    final Color ink = _ink(c);
    final bool hasMessage = message != null && message!.isNotEmpty;
    final bool hasAction = actionLabel != null && onAction != null;

    return Semantics(
      container: true,
      label: '$_spokenTone. $title',
      // DecoratedBox + Padding, NOT Container. The stroke on all four variants
      // is `strokeAlign: INSIDE`, so the frame's box includes the border and the
      // padding is measured from the outer edge; Flutter's Container would add
      // the border to the inset and make every notice 2px larger than drawn.
      child: SizedBox(
        width: double.infinity,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: _bg(c),
            border: Border.all(
              color: _border(c),
              width: AnvComponentGeometry.dividerThickness,
            ),
            borderRadius: BorderRadius.circular(
              AnvComponentGeometry.noticeRadius,
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: AnvComponentGeometry.noticePadX,
              vertical: AnvComponentGeometry.noticePadY,
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                // The dot is decoration; the sentence beside it carries the meaning,
                // and the tone reaches assistive tech through the Semantics label
                // above rather than through this shape.
                ExcludeSemantics(
                  child: Padding(
                    padding: const EdgeInsets.only(
                      top: AnvComponentGeometry.noticeIndicatorTopInset,
                    ),
                    child: Container(
                      width: AnvComponentGeometry.noticeIndicator,
                      height: AnvComponentGeometry.noticeIndicator,
                      decoration: BoxDecoration(
                        color: ink,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: AnvComponentGeometry.noticeGap),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(title, style: AnvType.labelMd.copyWith(color: ink)),
                      if (hasMessage) ...<Widget>[
                        const SizedBox(
                          height: AnvComponentGeometry.noticeCopyGap,
                        ),
                        Text(
                          message!,
                          style: AnvType.bodySm.copyWith(color: ink),
                        ),
                      ],
                      if (hasAction) ...<Widget>[
                        const SizedBox(
                          height: AnvComponentGeometry.noticeCopyGap,
                        ),
                        // Drawn as plain text, not a button and NOT underlined:
                        // textDecoration reads NONE on all four action nodes, and
                        // the only thing separating the action from the message is
                        // weight — Medium 13/16 against Regular 13/18, in the same
                        // ink. That is a thin affordance and it is recorded in
                        // `D-365` rather than "improved" here, because inventing an
                        // underline would be a visual decision taken in code.
                        //
                        // What is added is behaviour the frame cannot express: a
                        // real tap target, keyboard focus, and a button role, so it
                        // is reachable even where it is not obvious.
                        //
                        // The Material is transparent and exists only so InkWell
                        // has an ancestor. Without it the component throws "No
                        // Material widget found" anywhere outside a Scaffold —
                        // which the first test run did, and which would otherwise
                        // have made this widget quietly depend on whatever screen
                        // happened to host it.
                        Semantics(
                          button: true,
                          child: Material(
                            type: MaterialType.transparency,
                            child: InkWell(
                              onTap: onAction,
                              child: Text(
                                actionLabel!,
                                style: AnvType.labelSm.copyWith(color: ink),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
