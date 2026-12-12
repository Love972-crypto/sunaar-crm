import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// A crisp content card — formerly a frosted "liquid glass" surface.
///
/// The glass was removed: a `BackdropFilter` blur sat behind an 80–92% opaque
/// fill, so it cost a compositor pass per card for no visible payoff (and read as
/// muddy on the near-flat background). This is now a solid, theme-aware surface
/// with a hairline border and a single soft shadow — the crisp SaaS look.
///
/// The class name + constructor are kept so existing call sites are untouched;
/// they're renamed to `AppCard` during the page-by-page redesign.
class LiquidGlassSurface extends StatelessWidget {
  const LiquidGlassSurface({
    super.key,
    required this.child,
    this.accent = AppColors.primary,
    this.active = false,
    this.hover = false,
    this.radius = AppRadius.lg,
    this.padding,
    this.clip = true,
  });

  final Widget child;
  final Color accent;

  /// Selected / emphasised surface — a faint accent wash + accent border.
  final bool active;

  /// Pointer is over the card (caller-driven) — lifts the shadow + border.
  final bool hover;
  final double radius;
  final EdgeInsetsGeometry? padding;
  final bool clip;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final lifted = active || hover;
    final borderColor = lifted
        ? accent.withValues(alpha: active ? 0.45 : 0.30)
        : colors.border;
    final fill = active
        ? Color.alphaBlend(
            accent.withValues(alpha: colors.isDark ? 0.12 : 0.05),
            colors.surface,
          )
        : colors.surface;

    return AnimatedContainer(
      duration: AppDuration.hover,
      curve: AppCurve.standard,
      padding: padding,
      clipBehavior: clip ? Clip.antiAlias : Clip.none,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              accent: lifted ? accent : null,
              hovered: hover,
              compact: !hover,
              radius: radius,
            )
          : BoxDecoration(
              color: fill,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: borderColor),
              boxShadow: _shadow(colors, hover),
            ),
      child: child,
    );
  }

  /// Light mode leans on soft ink shadows; dark mode leans on the surface
  /// stepping off the canvas (a darker drop-shadow adds the lift).
  List<BoxShadow> _shadow(AppPalette colors, bool hover) {
    if (colors.isDark) {
      return [
        BoxShadow(
          color: Colors.black.withValues(alpha: hover ? 0.45 : 0.30),
          blurRadius: hover ? 26 : 16,
          offset: Offset(0, hover ? 12 : 7),
          spreadRadius: -12,
        ),
      ];
    }
    return hover ? AppShadow.lg : AppShadow.sm;
  }
}

/// A crisp pill / chip — formerly a glass pill. Used for stage chips, filter
/// chips and small "View all" actions. Selected → a soft accent-tinted fill with
/// strong ink; unselected → a neutral muted fill. No blur, no neumorphic
/// highlight strip. Theme-aware via `context.colors`.
class LiquidGlassPill extends StatefulWidget {
  const LiquidGlassPill({
    super.key,
    required this.label,
    required this.accent,
    required this.ink,
    this.selected = true,
    this.onTap,
    this.leading,
    this.minWidth,
    this.height = 28,
    this.horizontalPadding = 12,
    this.fontSize = 12,
    this.fontWeight = FontWeight.w700,
    this.showCheckWhenSelected = false,
  });

  final String label;
  final Color accent;

  /// AA-safe dark ink for the label on the light accent tint. In dark mode the
  /// label is derived from [accent] instead (a lightened accent reads cleanly on
  /// the dark tint).
  final Color ink;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? leading;
  final double? minWidth;
  final double height;
  final double horizontalPadding;
  final double fontSize;
  final FontWeight fontWeight;
  final bool showCheckWhenSelected;

  @override
  State<LiquidGlassPill> createState() => _LiquidGlassPillState();
}

class _LiquidGlassPillState extends State<LiquidGlassPill> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final dark = colors.isDark;
    final interactive = widget.onTap != null;
    final selected = widget.selected;
    final accent = widget.accent;

    final Color fill = selected
        ? Color.alphaBlend(
            accent.withValues(alpha: dark ? 0.22 : 0.12),
            colors.surface,
          )
        : (_hovered ? colors.surfaceElevated : colors.surfaceMuted);
    final Color textColor = selected
        ? (dark ? Color.lerp(accent, Colors.white, 0.55)! : widget.ink)
        : colors.textSecondary;
    final Color borderColor = selected
        ? accent.withValues(alpha: dark ? 0.42 : 0.26)
        : (_hovered ? accent.withValues(alpha: 0.30) : colors.border);

    final inner = AnimatedContainer(
      duration: AppDuration.hover,
      curve: AppCurve.standard,
      height: widget.height,
      constraints: widget.minWidth == null
          ? null
          : BoxConstraints(minWidth: widget.minWidth!),
      padding: EdgeInsets.symmetric(horizontal: widget.horizontalPadding),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: borderColor, width: selected ? 1.2 : 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          widget.leading ?? _statusDot(accent),
          const SizedBox(width: 8),
          // Flexible + ellipsis so the pill shrinks (never overflows) when the
          // label grows — a long value or a large accessibility font (textScaler
          // ≤ 1.3) inside a width-constrained parent.
          Flexible(
            child: Text(
              widget.label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: textColor,
                fontWeight: selected ? FontWeight.w700 : widget.fontWeight,
                fontSize: widget.fontSize,
                letterSpacing: 0,
              ),
            ),
          ),
        ],
      ),
    );

    final child = ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: interactive
          ? Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: widget.onTap,
                borderRadius: BorderRadius.circular(AppRadius.pill),
                child: inner,
              ),
            )
          : inner,
    );

    return Semantics(
      button: interactive,
      selected: interactive ? selected : null,
      label: interactive ? widget.label : null,
      child: MouseRegion(
        cursor: interactive ? SystemMouseCursors.click : MouseCursor.defer,
        onEnter: (_) {
          if (interactive) setState(() => _hovered = true);
        },
        onExit: (_) {
          if (interactive) setState(() => _hovered = false);
        },
        child: child,
      ),
    );
  }

  Widget _statusDot(Color accent) {
    if (widget.selected && widget.showCheckWhenSelected) {
      return Container(
        width: 18,
        height: 18,
        alignment: Alignment.center,
        decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
        child: const Icon(Icons.check_rounded, size: 12, color: Colors.white),
      );
    }
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(shape: BoxShape.circle, color: accent),
    );
  }
}
