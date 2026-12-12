import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';

/// A responsive grid of equal-width cards — **2 columns on a phone, 3 on a
/// tablet, 4 on desktop** (the "2×2 / 3×3" density Vipin asked for, instead of
/// small cards stacked one-per-row eating the whole mobile screen).
///
/// Each child is sized to the computed column width; the grid creates as many
/// rows as the children need and stretches every tile in one row to that row's
/// tallest content. Pass [minTileWidth] to derive the column count from a minimum
/// width instead of the fixed per-breakpoint counts.
class StatGrid extends StatelessWidget {
  const StatGrid({
    super.key,
    required this.children,
    this.spacing = AppSpacing.sm,
    this.mobileCols = 2,
    this.tabletCols = 3,
    this.desktopCols = 4,
    this.minTileWidth,
  });

  final List<Widget> children;
  final double spacing;
  final int mobileCols;
  final int tabletCols;
  final int desktopCols;

  /// When set, columns are computed so each tile is at least this wide
  /// (overrides the per-breakpoint counts) — useful for cards that need room.
  final double? minTileWidth;

  @override
  Widget build(BuildContext context) {
    if (children.isEmpty) return const SizedBox.shrink();
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        int cols;
        if (minTileWidth != null) {
          cols = (w / (minTileWidth! + spacing)).floor();
        } else if (w >= Responsive.tablet) {
          cols = desktopCols;
        } else if (w >= Responsive.compact) {
          cols = tabletCols;
        } else {
          cols = mobileCols;
        }
        cols = cols.clamp(1, children.length);
        final tileW = (w - spacing * (cols - 1)) / cols;
        final rows = <List<Widget>>[];
        for (var start = 0; start < children.length; start += cols) {
          final end = start + cols < children.length
              ? start + cols
              : children.length;
          rows.add(children.sublist(start, end));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (var rowIndex = 0; rowIndex < rows.length; rowIndex++) ...[
              IntrinsicHeight(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < rows[rowIndex].length; i++) ...[
                      if (i > 0) SizedBox(width: spacing),
                      SizedBox(width: tileW, child: rows[rowIndex][i]),
                    ],
                  ],
                ),
              ),
              if (rowIndex < rows.length - 1) SizedBox(height: spacing),
            ],
          ],
        );
      },
    );
  }
}

/// The approved KPI child for [StatGrid] — icon +
/// label row, big accent number below. Surfaces/text come from `context.colors`
/// (dark-mode safe); the ACCENT stays the page-supplied semantic hue. Pages must
/// compose THIS instead of hand-rolling a local stat card.
class StatTile extends StatelessWidget {
  const StatTile({
    super.key,
    required this.label,
    required this.value,
    required this.color,
    required this.icon,
    this.caption,
    this.onTap,
  });

  final String label;
  final String value;

  /// Semantic accent (e.g. `AppColors.success`) — tints the icon + the number.
  final Color color;
  final IconData icon;

  /// Day 202 — optional one-line context under the number
  /// ("2 seats left", "Estimated — final per Meta invoice"). Color/state words live
  /// here so a warning survives grayscale (never color alone).
  final String? caption;

  /// Day 202 (rule 10) — optional tap-through to the tile's detail surface.
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final claySurface = clay.semanticSurface(color);
    // The big KPI number is TEXT: on the LIGHT card a bright semantic hue
    // (success/error/…) fails AA 4.5:1, so ink it to the AA-safe token
    //. Clay also resolves the icon/number through the shared
    // semantic ink because mode-invariant indigo is too dark on dark Clay.
    final Color valueColor = clayEnabled
        ? clay.semanticInk(color, background: claySurface)
        : (colors.isDark ? color : AppColors.inkOnLight(color));
    final card = Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: clayEnabled
          ? clay.raisedDecoration(accent: color, compact: context.isCompact)
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: clayEnabled ? valueColor : color),
              const SizedBox(width: AppSpacing.xs + 2),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 12, color: colors.textSecondary),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            value,
            style: TextStyle(
              fontSize: context.prominentValueSize,
              fontWeight: FontWeight.w700,
              color: valueColor,
            ),
          ),
          if (caption != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              caption!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11, color: colors.textSecondary),
            ),
          ],
        ],
      ),
    );
    if (onTap == null) return card;
    // InkWell inside Material so the ripple clips to the card radius; Semantics(button)
    // keeps the tap-through discoverable to screen readers.
    return Semantics(
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: card,
        ),
      ),
    );
  }
}
