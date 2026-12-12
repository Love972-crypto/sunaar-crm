import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// The semantic intent of an [AppInlineNotice] — drives its colour family and
/// default icon. Mirrors the `Tone` variant property on the approved Figma
/// component set `Inline notice` (Tone = Info | Success | Warning | Danger).
enum AppInlineNoticeTone {
  /// Neutral explanation, a qualifier on the data below, or a `stale` state.
  /// The default, and the tone `tools/state-homes.json` names for `stale`.
  info,

  /// Something completed, or a reassurance that nothing was lost.
  success,

  /// A caution the reader must act on or account for — a partial result, a
  /// quota being spent, an irreversible step ahead.
  warning,

  /// A failure, or a consequence that cannot be undone.
  danger,
}

/// The ONE shared in-product notice for the whole app — a block that sits
/// **above the content it qualifies** rather than replacing it.
///
/// This is the Dart side of the approved Figma component `Inline notice`, and
/// it is the declared home of four states in `tools/state-homes.json`:
/// `partial`, `partial-page`, `partial-data` and `stale` (`Tone=Info`).
///
/// **Use this, not a hand-rolled Container.** A notice differs from an
/// [AppErrorState] / async state block in one decisive way: the data IS on
/// screen and the notice qualifies it. A block that replaces the content
/// cannot express "showing 41 of 63 people".
///
/// Anatomy follows the component: an `indicator` (a tone icon, so meaning is
/// never carried by colour alone) beside a `copy` column of [title], optional
/// [message], and an optional single [actionLabel] link.
///
/// Theme-token only — no colour literals. Each tone tints a semantic hue and
/// picks an AA-safe ink, lightening toward white in dark mode, exactly as
/// [AppChip] does, so the two never drift.
class AppInlineNotice extends StatelessWidget {
  const AppInlineNotice({
    super.key,
    required this.title,
    this.message,
    this.tone = AppInlineNoticeTone.info,
    this.icon,
    this.actionLabel,
    this.onAction,
    this.dense = false,
  }) : assert(
         (actionLabel == null) == (onAction == null),
         'Pass actionLabel and onAction together, or neither.',
       );

  /// The first line — what is true right now ("Showing 41 of 63 people").
  final String title;

  /// The explanation beneath it — why, and what it means for the reader.
  /// Optional: some notices are a single sentence.
  final String? message;

  /// Colour family + default icon. Defaults to [AppInlineNoticeTone.info].
  final AppInlineNoticeTone tone;

  /// Overrides the tone's default indicator glyph.
  final IconData? icon;

  /// Optional single action ("Retry those branches", "Load the current
  /// version"). Must be passed together with [onAction].
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Tighter padding + type for a notice inside a dialog or a dense panel.
  final bool dense;

  IconData get _defaultIcon => switch (tone) {
    AppInlineNoticeTone.info => Icons.info_outline_rounded,
    AppInlineNoticeTone.success => Icons.check_circle_outline_rounded,
    AppInlineNoticeTone.warning => Icons.warning_amber_rounded,
    AppInlineNoticeTone.danger => Icons.error_outline_rounded,
  };

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final c = _resolve(colors, clay: clayEnabled ? clay : null);

    final double titleSize = dense ? 12.5 : 13.5;
    final double bodySize = dense ? 12 : 13;
    final EdgeInsets padding = EdgeInsets.symmetric(
      horizontal: dense ? AppSpacing.md : AppSpacing.lg,
      vertical: dense ? AppSpacing.sm : AppSpacing.md,
    );

    return Container(
      width: double.infinity,
      padding: padding,
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: c.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // indicator — the glyph carries the meaning alongside the hue (§5.4).
          Icon(icon ?? _defaultIcon, size: dense ? 16 : 18, color: c.fg),
          SizedBox(width: dense ? AppSpacing.sm : AppSpacing.md),
          // copy
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: c.fg,
                    fontSize: titleSize,
                    fontWeight: FontWeight.w700,
                    height: 1.35,
                  ),
                ),
                if (message != null && message!.isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    message!,
                    style: TextStyle(
                      color: c.body,
                      fontSize: bodySize,
                      height: 1.45,
                    ),
                  ),
                ],
                if (actionLabel != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  // A link, not a button: the notice qualifies content, it does
                  // not own the page's primary action.
                  InkWell(
                    onTap: onAction,
                    borderRadius: BorderRadius.circular(AppRadius.sm),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Text(
                        actionLabel!,
                        style: TextStyle(
                          color: c.fg,
                          fontSize: bodySize,
                          fontWeight: FontWeight.w700,
                          height: 1.3,
                          decoration: TextDecoration.underline,
                          decorationColor: c.fg,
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
    );
  }

  /// Resolve the (foreground, body, fill, border) quad for [tone] against the
  /// active [colors] palette — the same idiom [AppChip] uses, so a notice and a
  /// chip of the same tone read as one family.
  _NoticeColors _resolve(AppPalette colors, {HrmsClayTokens? clay}) {
    final bool dark = colors.isDark;

    final (Color accent, Color lightInk) = switch (tone) {
      AppInlineNoticeTone.success => (AppColors.success, AppColors.successInk),
      AppInlineNoticeTone.danger => (AppColors.error, AppColors.errorInk),
      // No shared `warningInk` token exists; derive an AA-safe dark amber the
      // same way AppChip does rather than introduce a colour literal.
      AppInlineNoticeTone.warning => (
        AppColors.warning,
        Color.lerp(AppColors.warning, Colors.black, 0.55)!,
      ),
      AppInlineNoticeTone.info => (AppColors.primary, AppColors.primary),
    };

    final fill =
        clay?.semanticSurface(accent, strong: true) ??
        accent.withValues(alpha: dark ? 0.20 : 0.14);
    final fg =
        clay?.semanticInk(accent, background: fill) ??
        (dark ? Color.lerp(accent, Colors.white, 0.55)! : lightInk);

    return _NoticeColors(
      fg: fg,
      // The explanation reads at normal text weight, not in the tone hue — a
      // full paragraph of amber is harder to read than the sentence is worth.
      body: colors.textSecondary,
      fill: fill,
      border:
          clay?.semanticBorder(accent) ??
          accent.withValues(alpha: dark ? 0.42 : 0.38),
    );
  }
}

/// Resolved colour quad for a notice tone on a given palette.
class _NoticeColors {
  const _NoticeColors({
    required this.fg,
    required this.body,
    required this.fill,
    required this.border,
  });

  final Color fg;
  final Color body;
  final Color fill;
  final Color border;
}
