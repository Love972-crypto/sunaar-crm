import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// The semantic intent of an [AppChip] — drives its colour family. Pair the
/// colour with an [AppChip.icon] so meaning is never carried by colour alone
/// ("Never encode meaning in color alone — pair with icon/label").
enum AppChipVariant {
  /// Positive / done / active / paid — green.
  success,

  /// In-progress / caution / draft / pending — amber.
  warning,

  /// Inert / superseded / informational — neutral surface tint.
  neutral,

  /// Destructive / failed / cancelled / locked-out — red.
  danger,

  /// Brand / informational accent — primary indigo. For non-status identity pills
  /// (employee codes, counts, balances) that read as "info", not success/warning/danger.
  info,
}

/// The ONE shared status/source/role/access pill for the whole app
/// — the chip system: one spec, one registry.
///
/// Page files MUST NOT hand-roll a local status badge (the old
/// `_statusChip` pattern) — they compose this, passing a business [label],
/// a [variant], and (almost always) a leading [icon] so the state reads
/// without relying on colour. Within one identity/header cluster every chip
/// shares this height, padding, radius, icon size, baseline and weight.
///
/// Theme-token only — no colour literals. Each variant maps to an existing
/// semantic hue + its AA-safe ink for the LIGHT tint, and lightens the hue
/// toward white in dark mode (the same treatment the stage / WhatsApp-window
/// / AI-score pills use), so the label/icon stay legible on both surfaces.
class AppChip extends StatelessWidget {
  const AppChip({
    super.key,
    required this.label,
    this.variant = AppChipVariant.neutral,
    this.icon,
    this.leading,
    this.dense = false,
    this.onDeleted,
    this.deleteTooltip,
  }) : assert(icon == null || leading == null);

  /// The business text shown in the pill (e.g. `Active`, `Finalized — locked`).
  final String label;

  /// The colour family / semantic intent (default [AppChipVariant.neutral]).
  final AppChipVariant variant;

  /// Optional leading icon so the state never relies on colour alone (§5.4).
  /// Strongly recommended for any status chip (draft / finalized / paid, …).
  final IconData? icon;

  /// Optional brand/custom glyph. Use this instead of [icon] when the icon
  /// package provides a dedicated widget (for example `FaIcon`).
  final Widget? leading;

  /// A micro variant for dense table cells / tiny metadata rows (§2.1
  /// "No tiny mixed chips" — only use inside dense data, never beside a
  /// normal header chip): slightly smaller text + tighter padding.
  final bool dense;

  /// Optional shared removable-chip action for bounded user-entered values
  /// such as an IP allowlist entry. Removable chips always keep the readable
  /// (non-dense) rhythm and expose a labelled 44px delete target.
  final VoidCallback? onDeleted;
  final String? deleteTooltip;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final _ChipColors c = _resolve(colors, clay: clayEnabled ? clay : null);

    final effectiveDense = dense && onDeleted == null;
    final double fontSize = effectiveDense ? 11 : 11.5;
    final double iconSize = effectiveDense ? 12 : 13;
    final EdgeInsets padding = EdgeInsets.symmetric(
      horizontal: effectiveDense ? AppSpacing.sm - 2 : AppSpacing.sm,
      vertical: effectiveDense ? 2 : 4,
    );

    return Container(
      padding: padding,
      decoration: BoxDecoration(
        color: c.fill,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: c.border),
        boxShadow: clayEnabled && !effectiveDense
            ? clay.raisedShadows(compact: true)
            : null,
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null || leading != null) ...[
            IconTheme(
              data: IconThemeData(size: iconSize, color: c.fg),
              child: leading ?? Icon(icon, size: iconSize, color: c.fg),
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: c.fg,
                fontSize: fontSize,
                fontWeight: FontWeight.w700,
                height: 1.1,
              ),
            ),
          ),
          if (onDeleted != null) ...[
            const SizedBox(width: 2),
            IconButton(
              tooltip: deleteTooltip ?? 'Remove $label',
              onPressed: onDeleted,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints.tightFor(width: 36, height: 36),
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 16, color: c.fg),
            ),
          ],
        ],
      ),
    );
  }

  /// Resolve the (foreground, fill, border) triple for [variant] against the
  /// active [colors] palette. The neutral variant rides the theme's muted
  /// surface; the coloured variants tint a semantic hue and pick an AA-safe ink
  /// (lightened toward white in dark mode, like the other shared pills).
  _ChipColors _resolve(AppPalette colors, {HrmsClayTokens? clay}) {
    final bool dark = colors.isDark;

    if (variant == AppChipVariant.neutral) {
      // No bright hue — a quiet, theme-aware pill. On clay it uses the
      // RECESSED token, not lilac: lilac is the raised-card fill itself, so a
      // lilac pill on a lilac card had no visible boundary in dark mode.
      return _ChipColors(
        fg: colors.textSecondary,
        fill: clay?.recessed ?? colors.surfaceMuted,
        border: clay?.border ?? colors.border,
      );
    }

    final (Color accent, Color lightInk) = switch (variant) {
      AppChipVariant.success => (AppColors.success, AppColors.successInk),
      AppChipVariant.danger => (AppColors.error, AppColors.errorInk),
      // No shared `warningInk` token exists; derive an AA-safe dark amber from
      // the warning hue (lerp-to-black, the same idiom used for the dark-mode
      // foreground) instead of introducing a new colour literal.
      AppChipVariant.warning => (
        AppColors.warning,
        Color.lerp(AppColors.warning, Colors.black, 0.55)!,
      ),
      // Brand indigo — primary ink is AA-safe on the light primary tint (same treatment
      // the employee-code chip uses); lightened toward white in dark mode like the rest.
      AppChipVariant.info => (AppColors.primary, AppColors.primary),
      AppChipVariant.neutral => (
        AppColors.primary,
        AppColors.primary,
      ), // unreachable
    };

    final fill =
        clay?.semanticSurface(accent, strong: true) ??
        accent.withValues(alpha: dark ? 0.20 : 0.14);
    return _ChipColors(
      fg:
          clay?.semanticInk(accent, background: fill) ??
          (dark ? Color.lerp(accent, Colors.white, 0.55)! : lightInk),
      fill: fill,
      border:
          clay?.semanticBorder(accent) ??
          accent.withValues(alpha: dark ? 0.42 : 0.38),
    );
  }
}

/// Resolved colour triple for a chip variant on a given palette.
class _ChipColors {
  const _ChipColors({
    required this.fg,
    required this.fill,
    required this.border,
  });
  final Color fg;
  final Color fill;
  final Color border;
}
