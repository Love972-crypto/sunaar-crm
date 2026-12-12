import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../pages/landing/landing_style.dart';

enum AppButtonVariant { primary, secondary, tertiary, danger }

/// Shared button primitive for the whole app.
///
/// It keeps action sizing stable, collapses icon+label actions on mobile, and
/// owns hover/focus/disabled styling so every page feels like the same product.
///
/// [dark] restyles it for the dark "premium glow" auth surface (signup wizard):
/// the primary becomes the brand gradient (like the login `BrandButton`), and
/// secondary/tertiary become glassy ghosts. Default `false` keeps the light look.
class AppButton extends StatelessWidget {
  const AppButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.iconWidget,
    this.variant = AppButtonVariant.primary,
    this.fullWidth = false,
    this.loading = false,
    this.keepLabelOnMobile = false,
    this.forceIconOnly = false,
    this.fitLabel = false,
    this.dark = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  /// Optional custom icon widget (e.g. a brand FaIcon) used INSTEAD of [icon].
  /// Inherits the button's foreground color via IconTheme unless it sets its own.
  final Widget? iconWidget;
  final AppButtonVariant variant;
  final bool fullWidth;
  final bool loading;

  /// Keep the label on mobile (don't collapse to an icon). Use ONLY for buttons
  /// where an icon alone is ambiguous — form submits, dialog Submit/Cancel,
  /// Retry, Send, signup/onboarding CTAs. Header/toolbar density actions
  /// (Export CSV, Refresh, …) should NOT set this so they collapse to a tidy
  /// icon on a phone.
  final bool keepLabelOnMobile;

  /// Force the icon-only (collapsed) form regardless of width — for header/toolbar
  /// density actions that should become icons across the WHOLE compact range
  /// (≤900, where the app switches to mobile nav), not just below [mobileBreakpoint].
  /// Pass `forceIconOnly: context.isCompact`. No effect on [fullWidth] or label-only
  /// buttons — an icon is still required to collapse.
  final bool forceIconOnly;

  /// Scale the label down (to 80%, then ellipsis) when the button is narrower than its text —
  /// opt-in for dialog actions whose wording must stay whole on a 320px phone (owner ask
  /// 22-Aug-2026). Off by default so every other button renders pixel-exact and intrinsic-width
  /// hosts (table cells) never meet the LayoutBuilder.
  final bool fitLabel;
  final bool dark;

  static const double mobileBreakpoint = 600;
  static const double _height = 48;

  /// Icon-only (collapsed) buttons are a compact square — much smaller than the
  /// 48px labeled height, so a row of header actions stays dense on mobile.
  static const double _iconButtonSize = 34;

  @override
  Widget build(BuildContext context) {
    final (Color bg, Color baseFg) = _colors;
    final clayEnabled = !dark && context.isHrmsClay;
    final clay = context.hrmsClay;
    final clayBackground = switch (variant) {
      AppButtonVariant.secondary => clay.lilac,
      AppButtonVariant.tertiary => clay.recessed,
      _ => null,
    };
    final fg = clayEnabled && clayBackground != null
        ? clay.semanticInk(AppColors.primary, background: clayBackground)
        : baseFg;
    final iconOnly =
        (icon != null || iconWidget != null) &&
        !fullWidth &&
        (forceIconOnly ||
            (!keepLabelOnMobile &&
                MediaQuery.sizeOf(context).width < mobileBreakpoint));
    final enabled = onPressed != null;
    final colors = context.colors;
    final style = _style(bg, fg, iconOnly, colors);

    if (iconOnly) {
      // Icon-only: the FilledButton has no text child, so it exposes NO
      // screen-reader label — a Tooltip alone isn't announced as the button's
      // name on every platform. Add explicit button Semantics so TalkBack /
      // VoiceOver always speak the action.
      return Tooltip(
        message: label,
        child: Semantics(
          button: true,
          enabled: enabled,
          liveRegion: loading,
          label: loading ? '$label, loading' : label,
          child: _LiquidButtonFrame(
            variant: variant,
            enabled: enabled,
            dark: dark,
            child: SizedBox(
              width: _iconButtonSize,
              height: _iconButtonSize,
              child: FilledButton(
                onPressed: enabled && !loading ? onPressed : null,
                style: style,
                // The icon is decorative once Semantics names the button — hide it
                // from the a11y tree so the label isn't announced twice.
                child: loading
                    ? _spinner(fg)
                    : ExcludeSemantics(
                        child: iconWidget ?? Icon(icon, size: 18),
                      ),
              ),
            ),
          ),
        ),
      );
    }

    // A label that does not fit its width scales down before it ever ellipsises,
    // so a tight dialog/action row never shows a half-word (owner ask 22-Aug-2026).
    final Widget labelContent = (icon == null && iconWidget == null)
        ? _fitted(Text(label, maxLines: 1, overflow: TextOverflow.ellipsis))
        : Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              iconWidget ?? Icon(icon, size: 18),
              const SizedBox(width: 8),
              Flexible(
                child: _fitted(
                  Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
          );
    final Widget content = loading
        ? Stack(
            alignment: Alignment.center,
            children: [
              Opacity(opacity: 0, child: labelContent),
              _spinner(fg),
            ],
          )
        : labelContent;

    return _LiquidButtonFrame(
      variant: variant,
      enabled: enabled,
      dark: dark,
      child: SizedBox(
        height: _height,
        width: fullWidth ? double.infinity : null,
        child: Semantics(
          button: true,
          enabled: enabled,
          liveRegion: loading,
          label: loading ? '$label, loading' : label,
          child: FilledButton(
            onPressed: enabled && !loading ? onPressed : null,
            style: style,
            child: content,
          ),
        ),
      ),
    );
  }

  (Color, Color) get _colors => dark
      ? switch (variant) {
          AppButtonVariant.primary => (Colors.transparent, Colors.white),
          AppButtonVariant.secondary => (
            Colors.transparent,
            LandingStyle.textPrimary,
          ),
          AppButtonVariant.tertiary => (
            Colors.transparent,
            LandingStyle.textSecondary,
          ),
          AppButtonVariant.danger => (Colors.transparent, Colors.white),
        }
      : switch (variant) {
          AppButtonVariant.primary => (AppColors.primary, AppColors.onPrimary),
          // bg is unused for ghost variants — the frame paints the surface via
          // _ghost (theme-aware). Transparent is the honest value.
          AppButtonVariant.secondary => (Colors.transparent, AppColors.primary),
          AppButtonVariant.tertiary => (Colors.transparent, AppColors.primary),
          AppButtonVariant.danger => (AppColors.error, Colors.white),
        };

  /// Shrinks [text] down to 80% of its size when the available width is narrower than the
  /// label; beyond that the text ellipsises (never overflows).
  /// Shrinks [text] to fit when the available width is narrower than the label, so a tight
  /// dialog/action row never shows a half-word. A plain [FittedBox] (no LayoutBuilder) keeps
  /// intrinsic sizing intact for table cells and other intrinsic-width hosts.
  Widget _fitted(Widget text) => fitLabel
      ? LayoutBuilder(
          builder: (context, constraints) => constraints.hasBoundedWidth
              ? FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  // Floor the shrink at 80%: beyond that the ellipsis takes over.
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth / 0.8,
                    ),
                    child: text,
                  ),
                )
              : text,
        )
      : text;

  Widget _spinner(Color fg) => SizedBox(
    width: 20,
    height: 20,
    child: CircularProgressIndicator(strokeWidth: 2.4, color: fg),
  );

  ButtonStyle _style(Color bg, Color fg, bool iconOnly, AppPalette colors) {
    Color stateBg(Set<WidgetState> states) {
      return Colors.transparent;
    }

    return ButtonStyle(
      backgroundColor: WidgetStateProperty.resolveWith(stateBg),
      foregroundColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) {
          if (loading) return fg;
          return dark
              ? LandingStyle.textMuted.withValues(alpha: 0.70)
              : colors.textSecondary.withValues(alpha: 0.62);
        }
        return fg;
      }),
      overlayColor: WidgetStatePropertyAll(fg.withValues(alpha: 0.10)),
      elevation: const WidgetStatePropertyAll(0),
      shadowColor: const WidgetStatePropertyAll(Colors.transparent),
      side: const WidgetStatePropertyAll(BorderSide.none),
      minimumSize: WidgetStatePropertyAll(
        Size(
          iconOnly ? _iconButtonSize : 0,
          iconOnly ? _iconButtonSize : _height,
        ),
      ),
      fixedSize: iconOnly
          ? const WidgetStatePropertyAll(Size(_iconButtonSize, _iconButtonSize))
          : null,
      padding: WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: iconOnly ? 0 : AppSpacing.lg),
      ),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.lg),
        ),
      ),
      textStyle: const WidgetStatePropertyAll(
        TextStyle(
          fontFamily: 'Inter',
          fontWeight: FontWeight.w700,
          fontSize: 15,
          letterSpacing: 0,
        ),
      ),
    );
  }
}

class _LiquidButtonFrame extends StatefulWidget {
  const _LiquidButtonFrame({
    required this.child,
    required this.variant,
    required this.enabled,
    this.dark = false,
  });

  final Widget child;
  final AppButtonVariant variant;
  final bool enabled;
  final bool dark;

  @override
  State<_LiquidButtonFrame> createState() => _LiquidButtonFrameState();
}

class _LiquidButtonFrameState extends State<_LiquidButtonFrame> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = !widget.dark && context.isHrmsClay;
    final clay = context.hrmsClay;
    final accent = switch (widget.variant) {
      AppButtonVariant.danger => AppColors.error,
      _ => AppColors.primary,
    };
    final solid =
        widget.variant == AppButtonVariant.primary ||
        widget.variant == AppButtonVariant.danger;

    final decoration = widget.dark
        ? _darkGlass(solid)
        : (clayEnabled
              ? (solid
                    ? _claySolid(accent, clay, compact: context.isCompact)
                    : _clayGhost(accent, clay, compact: context.isCompact))
              : (solid ? _solid(accent, colors) : _ghost(accent, colors)));

    final animated = AnimatedContainer(
      duration: AppDuration.hover,
      curve: AppCurve.standard,
      decoration: decoration,
      child: clayEnabled
          ? ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: widget.child,
            )
          : widget.child,
    );

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: clayEnabled
          ? animated
          : ClipRRect(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: animated,
            ),
    );
  }

  // Dark "premium glow" button surfaces (signup wizard).
  BoxDecoration _darkGlass(bool solid) {
    final radius = BorderRadius.circular(AppRadius.lg);
    if (solid) {
      // Disabled solid → a flat glass plate (no gradient/glow) reads as inert.
      if (!widget.enabled) {
        return BoxDecoration(
          borderRadius: radius,
          color: Colors.white.withValues(alpha: 0.06),
          border: Border.all(color: LandingStyle.glassBorder),
        );
      }
      final danger = widget.variant == AppButtonVariant.danger;
      return BoxDecoration(
        borderRadius: radius,
        gradient: danger ? null : LandingStyle.brandGradient,
        color: danger ? LandingStyle.dangerGlow : null,
        boxShadow: [
          BoxShadow(
            color: (danger ? LandingStyle.dangerGlow : LandingStyle.glowViolet)
                .withValues(alpha: _hovered ? 0.55 : 0.42),
            blurRadius: _hovered ? 28 : 22,
            offset: const Offset(0, 10),
          ),
        ],
      );
    }
    // Ghost (secondary / tertiary): glassy fill + border.
    final active = widget.variant == AppButtonVariant.secondary;
    return BoxDecoration(
      borderRadius: radius,
      color: Colors.white.withValues(
        alpha: _hovered ? 0.09 : (active ? 0.07 : 0.04),
      ),
      border: Border.all(
        color: _hovered
            ? LandingStyle.glowPurple.withValues(alpha: 0.50)
            : LandingStyle.glassBorder,
        width: active ? 1.2 : 1,
      ),
    );
  }

  // Solid primary / danger — a confident filled button (glass removed). The lift
  // shadow is tinted with the button's own accent.
  BoxDecoration _solid(Color accent, AppPalette colors) {
    final radius = BorderRadius.circular(AppRadius.lg);
    if (!widget.enabled) {
      return BoxDecoration(
        borderRadius: radius,
        color: colors.surfaceMuted,
        border: Border.all(color: colors.border),
      );
    }
    return BoxDecoration(
      borderRadius: radius,
      color: _hovered ? Color.lerp(accent, Colors.black, 0.07) : accent,
      boxShadow: [
        BoxShadow(
          color: accent.withValues(alpha: _hovered ? 0.42 : 0.28),
          blurRadius: _hovered ? 20 : 12,
          offset: Offset(0, _hovered ? 8 : 5),
          spreadRadius: -4,
        ),
      ],
    );
  }

  // Ghost — secondary is an outline button (surface fill + border); tertiary is a
  // text button (transparent, faint accent wash on hover). Crisp, no glass.
  BoxDecoration _claySolid(
    Color accent,
    HrmsClayTokens clay, {
    required bool compact,
  }) {
    final radius = BorderRadius.circular(AppRadius.lg);
    if (!widget.enabled) {
      return clay.recessedDecoration(radius: AppRadius.lg);
    }
    final fill = _hovered ? Color.lerp(accent, Colors.black, 0.07)! : accent;
    return BoxDecoration(
      borderRadius: radius,
      color: fill,
      border: Border.all(
        color: Color.alphaBlend(
          Colors.white.withValues(alpha: clay.isDark ? 0.16 : 0.30),
          fill,
        ),
      ),
      boxShadow: clay.accentRaisedShadows(
        accent,
        hovered: _hovered,
        compact: compact,
      ),
    );
  }

  BoxDecoration _clayGhost(
    Color accent,
    HrmsClayTokens clay, {
    required bool compact,
  }) {
    if (widget.variant == AppButtonVariant.secondary) {
      return clay.raisedDecoration(
        tone: HrmsClayTone.lilac,
        hovered: _hovered,
        compact: compact,
        radius: AppRadius.lg,
      );
    }
    return clay.recessedDecoration(
      focused: _hovered,
      focusColor: accent,
      radius: AppRadius.lg,
    );
  }

  BoxDecoration _ghost(Color accent, AppPalette colors) {
    final radius = BorderRadius.circular(AppRadius.lg);
    if (widget.variant == AppButtonVariant.secondary) {
      return BoxDecoration(
        borderRadius: radius,
        color: _hovered ? colors.surfaceElevated : colors.surface,
        border: Border.all(
          color: _hovered ? accent.withValues(alpha: 0.50) : colors.border,
        ),
      );
    }
    return BoxDecoration(
      borderRadius: radius,
      color: _hovered ? accent.withValues(alpha: 0.08) : Colors.transparent,
    );
  }
}
