import 'package:flutter/material.dart';

import 'responsive.dart';
import 'theme.dart';

/// Marks a subtree as an authenticated HRMS Clay surface.
///
/// The marker is deliberately opt-in: CRM and public/auth widgets keep their
/// existing appearance unless they are descendants of this scope. Extending
/// [InheritedTheme] also lets Flutter carry the marker into dialogs, sheets,
/// and overlay menus opened from the scoped subtree.
class HrmsClayScope extends InheritedTheme {
  const HrmsClayScope({super.key, required super.child, this.enabled = true});

  const HrmsClayScope.disabled({super.key, required super.child})
    : enabled = false;

  final bool enabled;

  static HrmsClayScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HrmsClayScope>();

  @override
  bool updateShouldNotify(covariant HrmsClayScope oldWidget) =>
      enabled != oldWidget.enabled;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      HrmsClayScope(enabled: enabled, child: child);
}

extension HrmsClayContext on BuildContext {
  bool get isHrmsClay => HrmsClayScope.maybeOf(this)?.enabled ?? false;

  HrmsClayTokens get hrmsClay =>
      colors.isDark ? HrmsClayTokens.dark : HrmsClayTokens.light;
}

enum HrmsClayTone { porcelain, lilac, mint, peach }

/// Reusable component-first surface for HRMS pages.
///
/// Inside [HrmsClayScope] it uses the shared raised clay recipe. Everywhere
/// else it deliberately falls back to the app's standard flat bordered panel,
/// so a shared widget can adopt this shell without changing CRM/auth visuals.
class HrmsClaySurface extends StatelessWidget {
  const HrmsClaySurface({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.margin = EdgeInsets.zero,
    this.tone = HrmsClayTone.porcelain,
    this.accent,
    this.radius = AppRadius.lg,
    this.compact = false,
    this.clip = Clip.none,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final EdgeInsetsGeometry margin;
  final HrmsClayTone tone;
  final Color? accent;
  final double radius;
  final bool compact;
  final Clip clip;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      margin: margin,
      padding: padding,
      clipBehavior: clip,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              tone: tone,
              accent: accent,
              compact: compact || context.isCompact,
              radius: radius,
            )
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(radius),
              border: Border.all(color: colors.softBorder),
            ),
      child: child,
    );
  }
}

/// Attached footer/header action band for HRMS sheets and fixed page actions.
///
/// Unlike a free-standing card it has no radius and only a top boundary; the
/// paired compact shadow lifts the band without creating a nested floating
/// panel. Outside [HrmsClayScope] it preserves the standard flat control bar.
class HrmsClayControlBar extends StatelessWidget {
  const HrmsClayControlBar({
    super.key,
    required this.child,
    this.padding = EdgeInsets.zero,
    this.safeBottom = false,
    this.fallbackBorderColor,
  });

  final Widget child;
  final EdgeInsetsGeometry padding;
  final bool safeBottom;
  final Color? fallbackBorderColor;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final content = Padding(padding: padding, child: child);
    return Container(
      decoration: context.isHrmsClay
          ? context.hrmsClay.controlBarDecoration()
          : BoxDecoration(
              color: colors.surface,
              border: Border(
                top: BorderSide(color: fallbackBorderColor ?? colors.border),
              ),
            ),
      child: safeBottom ? SafeArea(top: false, child: content) : content,
    );
  }
}

/// Scope-aware replacement for page-local [AlertDialog] instances.
///
/// Callers keep their existing title/content/actions and legacy paint inputs;
/// the Clay scope only centralizes the opaque porcelain fill, boundary, and
/// depth. CRM/auth callers outside the scope retain the supplied values.
class HrmsClayAlertDialog extends StatelessWidget {
  const HrmsClayAlertDialog({
    super.key,
    this.icon,
    this.title,
    this.content,
    this.actions,
    this.backgroundColor,
    this.surfaceTintColor,
    this.shadowColor,
    this.elevation,
    this.shape,
    this.titlePadding,
    this.contentPadding,
    this.actionsPadding,
    this.insetPadding,
    this.actionsAlignment,
    this.clipBehavior = Clip.none,
    this.scrollable = false,
  });

  final Widget? icon;
  final Widget? title;
  final Widget? content;
  final List<Widget>? actions;
  final Color? backgroundColor;
  final Color? surfaceTintColor;
  final Color? shadowColor;
  final double? elevation;
  final ShapeBorder? shape;
  final EdgeInsetsGeometry? titlePadding;
  final EdgeInsetsGeometry? contentPadding;
  final EdgeInsetsGeometry? actionsPadding;
  final EdgeInsets? insetPadding;
  final MainAxisAlignment? actionsAlignment;
  final Clip clipBehavior;
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final clay = context.isHrmsClay ? context.hrmsClay : null;
    return AlertDialog(
      icon: icon,
      title: title,
      content: content,
      actions: actions,
      backgroundColor: clay?.porcelain ?? backgroundColor,
      surfaceTintColor: clay == null ? surfaceTintColor : Colors.transparent,
      shadowColor: clay?.depthShadow ?? shadowColor,
      elevation: clay == null ? elevation : AppSpacing.sm,
      shape: clay == null
          ? shape
          : RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.lg),
              side: BorderSide(color: clay.border),
            ),
      titlePadding: titlePadding,
      contentPadding: contentPadding,
      actionsPadding: actionsPadding,
      insetPadding: insetPadding,
      actionsAlignment: actionsAlignment,
      clipBehavior: clipBehavior,
      scrollable: scrollable,
    );
  }
}

/// Opaque HRMS Clay surfaces and their shared depth recipes.
///
/// Panels are always opaque. Depth comes from paired directional shadows and
/// colour contrast; no glass, backdrop blur, or translucent panel fill is used.
@immutable
class HrmsClayTokens {
  const HrmsClayTokens({
    required this.isDark,
    required this.bodyStart,
    required this.bodyMiddle,
    required this.bodyEnd,
    required this.porcelain,
    required this.lilac,
    required this.mint,
    required this.peach,
    required this.recessed,
    required this.border,
    required this.highlightShadow,
    required this.depthShadow,
    required this.recessHighlight,
    required this.recessShade,
  });

  static const light = HrmsClayTokens(
    isDark: false,
    bodyStart: Color(0xFFF0EEF7),
    bodyMiddle: Color(0xFFE8E4F2),
    bodyEnd: Color(0xFFE5F3EF),
    porcelain: Color(0xFFF7F4FB),
    lilac: Color(0xFFE8E4F2),
    mint: Color(0xFFE5F3EF),
    peach: Color(0xFFF6E9E2),
    recessed: Color(0xFFE2DFEA),
    border: Color(0xFFD0CBD9),
    highlightShadow: Color(0xEFFFFFFF),
    depthShadow: Color(0x34483F55),
    recessHighlight: Color(0xD9FFFFFF),
    recessShade: Color(0x26453D50),
  );

  static const dark = HrmsClayTokens(
    isDark: true,
    bodyStart: Color(0xFF10121B),
    bodyMiddle: Color(0xFF171A24),
    bodyEnd: Color(0xFF1A2029),
    porcelain: Color(0xFF1A1D29),
    lilac: Color(0xFF222534),
    mint: Color(0xFF1B292A),
    peach: Color(0xFF2B2224),
    recessed: Color(0xFF0C0F17),
    border: Color(0xFF343746),
    highlightShadow: Color(0x343E4A5C),
    depthShadow: Color(0xB305080D),
    recessHighlight: Color(0x243B4657),
    recessShade: Color(0xB305080D),
  );

  final bool isDark;
  final Color bodyStart;
  final Color bodyMiddle;
  final Color bodyEnd;
  final Color porcelain;
  final Color lilac;
  final Color mint;
  final Color peach;
  final Color recessed;
  final Color border;
  final Color highlightShadow;
  final Color depthShadow;
  final Color recessHighlight;
  final Color recessShade;

  Color tone(HrmsClayTone tone) => switch (tone) {
    HrmsClayTone.porcelain => porcelain,
    HrmsClayTone.lilac => lilac,
    HrmsClayTone.mint => mint,
    HrmsClayTone.peach => peach,
  };

  /// Opaque semantic wash for KPI cards, icon wells, and status chips.
  Color semanticSurface(Color accent, {bool strong = false}) =>
      Color.alphaBlend(
        accent.withValues(
          alpha: strong ? (isDark ? 0.22 : 0.14) : (isDark ? 0.14 : 0.08),
        ),
        porcelain,
      );

  Color semanticBorder(Color accent) =>
      Color.alphaBlend(accent.withValues(alpha: isDark ? 0.38 : 0.24), border);

  /// Contrast-safe foreground for an accent placed on an opaque Clay surface.
  ///
  /// Dark Clay cannot always reuse the mode-invariant brand hue as text/focus
  /// ink: indigo on lilac/recessed wells falls below AA. Move the original hue
  /// only as far toward white as needed to clear [minimumContrast]. Light Clay
  /// starts from the approved semantic ink and receives the same safety floor
  /// for custom accents.
  Color semanticInk(
    Color accent, {
    Color? background,
    double minimumContrast = 4.5,
  }) {
    assert(minimumContrast > 1);
    final surface = background ?? semanticSurface(accent, strong: true);
    final initial = isDark ? accent : AppColors.inkOnLight(accent);
    if (_contrastRatio(initial, surface) >= minimumContrast) return initial;

    final target = isDark ? Colors.white : Colors.black;
    if (_contrastRatio(target, surface) < minimumContrast) return target;

    var low = 0.0;
    var high = 1.0;
    for (var i = 0; i < 14; i++) {
      final amount = (low + high) / 2;
      final candidate = Color.lerp(initial, target, amount)!;
      if (_contrastRatio(candidate, surface) >= minimumContrast) {
        high = amount;
      } else {
        low = amount;
      }
    }
    return Color.lerp(initial, target, high)!;
  }

  static double _contrastRatio(Color foreground, Color background) {
    final foregroundLuminance = foreground.computeLuminance();
    final backgroundLuminance = background.computeLuminance();
    final lighter = foregroundLuminance > backgroundLuminance
        ? foregroundLuminance
        : backgroundLuminance;
    final darker = foregroundLuminance > backgroundLuminance
        ? backgroundLuminance
        : foregroundLuminance;
    return (lighter + 0.05) / (darker + 0.05);
  }

  LinearGradient get bodyGradient => LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [bodyStart, bodyMiddle, bodyEnd],
    stops: const [0, 0.52, 1],
  );

  List<BoxShadow> raisedShadows({bool hovered = false, bool compact = false}) {
    final distance = compact ? AppSpacing.xs / 2 : AppSpacing.xs;
    final blur = compact
        ? AppSpacing.sm
        : (hovered ? AppSpacing.xl : AppSpacing.lg);
    return [
      BoxShadow(
        color: highlightShadow,
        blurRadius: blur,
        offset: Offset(-distance, -distance),
      ),
      BoxShadow(
        color: depthShadow,
        blurRadius: blur,
        offset: Offset(distance, hovered ? AppSpacing.sm : distance),
      ),
    ];
  }

  List<BoxShadow> accentRaisedShadows(
    Color accent, {
    bool hovered = false,
    bool compact = false,
  }) {
    final distance = compact ? AppSpacing.xs / 2 : AppSpacing.xs;
    final blur = compact
        ? AppSpacing.sm
        : (hovered ? AppSpacing.xl : AppSpacing.lg);
    return [
      BoxShadow(
        color: Colors.white.withValues(alpha: isDark ? 0.14 : 0.52),
        blurRadius: blur,
        offset: Offset(-distance, -distance),
      ),
      BoxShadow(
        color: accent.withValues(alpha: isDark ? 0.44 : 0.30),
        blurRadius: blur,
        offset: Offset(distance, hovered ? AppSpacing.sm : distance),
      ),
    ];
  }

  /// Reverses the light/depth direction and uses a darker opaque well so fields
  /// read as pressed into the surrounding raised surface.
  List<BoxShadow> recessedShadows({bool focused = false}) => [
    BoxShadow(
      color: recessShade,
      blurRadius: focused ? AppSpacing.md : AppSpacing.sm,
      offset: const Offset(-2, -2),
    ),
    BoxShadow(
      color: focused
          ? AppColors.primary.withValues(alpha: isDark ? 0.30 : 0.20)
          : recessHighlight,
      blurRadius: focused ? AppSpacing.md : AppSpacing.sm,
      offset: const Offset(2, 2),
    ),
  ];

  BoxDecoration raisedDecoration({
    HrmsClayTone tone = HrmsClayTone.porcelain,
    Color? accent,
    bool hovered = false,
    bool compact = false,
    double radius = AppRadius.lg,
  }) {
    final fill = accent == null ? this.tone(tone) : semanticSurface(accent);
    return BoxDecoration(
      color: fill,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: accent == null ? border : semanticBorder(accent),
      ),
      boxShadow: accent == null
          ? raisedShadows(hovered: hovered, compact: compact)
          : accentRaisedShadows(accent, hovered: hovered, compact: compact),
    );
  }

  BoxDecoration recessedDecoration({
    bool focused = false,
    Color focusColor = AppColors.primary,
    bool drawBorder = true,
    double radius = AppRadius.md,
  }) => BoxDecoration(
    color: recessed,
    borderRadius: BorderRadius.circular(radius),
    border: drawBorder
        ? Border.all(
            color: focused ? focusColor : border,
            width: focused ? 1.5 : 1,
          )
        : null,
    boxShadow: recessedShadows(focused: focused),
  );

  BoxDecoration controlBarDecoration() => BoxDecoration(
    color: porcelain,
    border: Border(top: BorderSide(color: border)),
    boxShadow: [
      BoxShadow(
        color: highlightShadow,
        blurRadius: AppSpacing.sm,
        offset: const Offset(-2, -2),
      ),
      BoxShadow(
        color: depthShadow,
        blurRadius: AppSpacing.lg,
        offset: const Offset(0, -4),
      ),
    ],
  );
}
