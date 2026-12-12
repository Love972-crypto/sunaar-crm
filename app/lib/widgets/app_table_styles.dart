import 'package:flutter/material.dart';

import '../core/theme.dart';

/// Marks the attached control band of a table whose filters are rendered in
/// their matching column headers. Descendant [FilterToolbar] instances keep
/// search and actions but suppress duplicate wide-screen dropdowns.
class AppTableControlBandScope extends InheritedWidget {
  const AppTableControlBandScope({
    super.key,
    required this.hideInlineFilters,
    required super.child,
  });

  final bool hideInlineFilters;

  static bool hideInlineFiltersOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<AppTableControlBandScope>()
          ?.hideInlineFilters ??
      false;

  @override
  bool updateShouldNotify(AppTableControlBandScope oldWidget) =>
      hideInlineFilters != oldWidget.hideInlineFilters;
}

/// Shared table colour and hover contract for operational desktop tables.
///
/// Keep table styling here so overview/report/register surfaces do not drift into
/// different header fills, zebra rows, or hover states.
class AppTableColors {
  const AppTableColors._();

  /// Solid brand-blue header bar for operational tables — white ink on top
  /// (see [headerInk]). Same in light and dark so the header reads as a strong,
  /// consistent band across both themes.
  static Color header(AppPalette colors) => AppColors.primary;

  /// White ink for labels/icons sitting ON [header] (plain headings AND the
  /// filter-funnel triggers). An active funnel is shown by a filled glyph, not
  /// by dimming, so a single full-white ink covers every header affordance.
  static const Color headerInk = Colors.white;

  static Color row(AppPalette colors, int index) {
    if (index.isEven) return colors.surface;
    return Color.alphaBlend(
      AppColors.secondary.withValues(alpha: colors.isDark ? 0.10 : 0.045),
      colors.surface,
    );
  }

  static Color hover(AppPalette colors) => Color.alphaBlend(
    AppColors.primary.withValues(alpha: colors.isDark ? 0.17 : 0.060),
    colors.surface,
  );

  static Color warningRow(AppPalette colors) => Color.alphaBlend(
    AppColors.warning.withValues(alpha: colors.isDark ? 0.18 : 0.085),
    colors.surface,
  );

  static Color errorRow(AppPalette colors) => Color.alphaBlend(
    AppColors.error.withValues(alpha: colors.isDark ? 0.16 : 0.060),
    colors.surface,
  );
}

class AppTableHoverRow extends StatefulWidget {
  const AppTableHoverRow({
    super.key,
    required this.index,
    required this.child,
    this.baseColor,
  });

  final int index;
  final Widget child;
  final Color? baseColor;

  @override
  State<AppTableHoverRow> createState() => _AppTableHoverRowState();
}

class _AppTableHoverRowState extends State<AppTableHoverRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final base = widget.baseColor ?? AppTableColors.row(colors, widget.index);
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: AnimatedContainer(
        duration: AppDuration.hover,
        curve: AppCurve.standard,
        decoration: BoxDecoration(
          color: _hovered ? AppTableColors.hover(colors) : base,
          border: Border(bottom: BorderSide(color: colors.softBorder)),
        ),
        child: widget.child,
      ),
    );
  }
}
