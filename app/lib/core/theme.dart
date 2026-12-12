import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';

/// Design tokens + the assembled Material 3 [ThemeData] (apptask Day-11 T5,
/// Finalblueprint §7.22 design system).
///
/// The palette mirrors the shipped backend email UI (src/routes/auth.js) so the
/// web links and the app feel like one product.

class AppColors {
  AppColors._();

  // Brand
  static const Color primary = Color(0xFF3D5AFE);
  static const Color secondary = Color(0xFF00B8A9);
  static const Color tertiary = Color(0xFFFF7A59);
  static const Color accentBlue = Color(0xFF00A3FF);
  static const Color accentPink = Color(0xFFFF4D8D);
  static const Color accentLime = Color(0xFFA3E635);
  static const Color accentViolet = Color(0xFF7C3AED);
  // Connector brand accents are centralized here so setup pages, the
  // Integration hub, and inbox identity marks cannot drift into local colours.
  static const Color facebook = Color(0xFF1877F2);
  static const Color instagram = Color(0xFFE4405F);
  static const Color googleSheets = Color(0xFF0F9D58);
  static const Color mysql = Color(0xFF00758F);
  static const Color postgresql = Color(0xFF336791);
  static const Color whatsapp = Color(
    0xFF25D366,
  ); // WhatsApp brand green (Day 77 — channel icon)

  // Semantic
  static const Color success = Color(0xFF12B76A);
  static const Color warning = Color(0xFFF59E0B);
  static const Color error = Color(0xFFE11D48);

  // Text
  static const Color primaryText = Color(0xFF111827);
  static const Color secondaryText = Color(0xFF5D6878);

  // Surfaces
  static const Color primaryBackground = Color(0xFFF7F9FF);
  static const Color secondaryBackground = Color(0xFFFFFFFF);
  static const Color elevatedSurface = Color(0xFFFBFCFF);
  static const Color border = Color(0xFFDCE4F2);
  static const Color softBorder = Color(0xFFE9EEF8);
  static const Color fieldFill = Color(0xFFFFFFFF);

  static const Color onPrimary = Color(0xFFFFFFFF);

  // Input affordances
  // fieldIconIdle bumped from #8B97A6 (≈2.97:1) to meet the 3:1 non-text contrast floor
  // for the idle field/dropdown icons on white.
  static const Color fieldIconIdle = Color(0xFF697789);
  static const Color hintText = Color(0xFF97A3B6);

  /// Dark teal for text/icons on a light teal tint (AA-safe; the bright
  /// [secondary] fails contrast on its own 12–16% tint). Used by AI-score chips.
  static const Color secondaryInk = Color(0xFF087B73);

  /// Dark green for text/icons on a light success tint (AA-safe ~6:1; the bright
  /// [success] only reaches ~3:1 on its own 10–12% tint). Save pill + current chip.
  static const Color successInk = Color(0xFF087443);

  /// AA-safe dark inks for the bright [tertiary] (orange) + [error] (red) when used
  /// as TEXT on white / a light tint (the raw hues fail 4.5:1). KPI numbers, chips.
  static const Color tertiaryInk = Color(0xFFB84A2B);
  static const Color errorInk = Color(0xFFB0183B);

  /// Modal barrier behind a side-sheet / dialog (40% black).
  static const Color scrim = Color(0x66000000);

  /// Map a bright semantic hue to its AA-safe ink when used as TEXT on a light
  /// surface/tint (text contrast ≥ 4.5:1). The bright
  /// [success]/[error]/[tertiary]/[secondary] hues fail 4.5:1 as text on white,
  /// so pages that colour a NUMBER/label with a semantic accent should ink the
  /// TEXT via this while keeping the bright hue for the icon/border/fill. A hue
  /// with no ink token (e.g. [warning]) is darkened toward black as a fallback;
  /// any non-semantic colour is returned unchanged.
  static Color inkOnLight(Color hue) {
    if (hue == success) return successInk;
    if (hue == error) return errorInk;
    if (hue == tertiary) return tertiaryInk;
    if (hue == secondary) return secondaryInk;
    if (hue == warning) return Color.lerp(warning, Colors.black, 0.55)!;
    return hue;
  }
}

/// Mode-dependent semantic colour tokens — the neutral "paper" layer (surfaces,
/// text, borders, field fills) that flips between light and dark. Brand hues
/// ([AppColors.primary] and the accents/semantics) are mode-invariant and stay
/// as plain constants; only these neutrals change. Access the active set via
/// `context.colors`; [buildLightTheme]/[buildDarkTheme] register it on
/// [ThemeData.extensions].
///
/// Light values are byte-for-byte the pre-dark-mode [AppColors] surface tokens,
/// so the light app looks identical after the refactor.
@immutable
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.brightness,
    required this.canvas,
    required this.surface,
    required this.surfaceElevated,
    required this.surfaceMuted,
    required this.border,
    required this.softBorder,
    required this.divider,
    required this.fieldFill,
    required this.fieldIconIdle,
    required this.hintText,
    required this.textPrimary,
    required this.textSecondary,
    required this.textTertiary,
  });

  final Brightness brightness;

  /// Page background behind cards (the scaffold wash).
  final Color canvas;

  /// Default card / sheet / menu surface.
  final Color surface;

  /// Raised surface (hovered card, popover) — a hair brighter than [surface].
  final Color surfaceElevated;

  /// Subtle neutral fill — inactive chips, progress tracks, ghost buttons.
  final Color surfaceMuted;

  /// Default 1px hairline border.
  final Color border;

  /// Lighter hairline (section dividers inside a card).
  final Color softBorder;

  /// List / table row divider.
  final Color divider;

  /// Text-input background.
  final Color fieldFill;

  /// Idle prefix-icon tint inside fields / dropdowns.
  final Color fieldIconIdle;

  /// Placeholder / hint text.
  final Color hintText;

  /// Primary body + heading ink.
  final Color textPrimary;

  /// Secondary / supporting text.
  final Color textSecondary;

  /// Tertiary / faint captions.
  final Color textTertiary;

  bool get isDark => brightness == Brightness.dark;

  static const AppPalette light = AppPalette(
    brightness: Brightness.light,
    canvas: Color(0xFFF7F9FF),
    surface: Color(0xFFFFFFFF),
    surfaceElevated: Color(0xFFFBFCFF),
    surfaceMuted: Color(0xFFEEF1F8),
    border: Color(0xFFDCE4F2),
    softBorder: Color(0xFFE9EEF8),
    divider: Color(0xFFE9EEF8),
    fieldFill: Color(0xFFFFFFFF),
    fieldIconIdle: Color(0xFF697789),
    hintText: Color(0xFF97A3B6),
    textPrimary: Color(0xFF111827),
    textSecondary: Color(0xFF5D6878),
    textTertiary: Color(0xFF8A94A6),
  );

  /// Premium slate dark (Linear/Stripe family) — never pure black; cards lift a
  /// step off the canvas so the hierarchy reads without heavy shadows.
  static const AppPalette dark = AppPalette(
    brightness: Brightness.dark,
    canvas: Color(0xFF0C0E14),
    surface: Color(0xFF161B24),
    surfaceElevated: Color(0xFF1C222C),
    surfaceMuted: Color(0xFF232A36),
    border: Color(0xFF2C3340),
    softBorder: Color(0xFF232A35),
    divider: Color(0xFF262E3A),
    fieldFill: Color(0xFF12161E),
    fieldIconIdle: Color(0xFF8B95A6),
    hintText: Color(0xFF6B7587),
    textPrimary: Color(0xFFECEFF5),
    textSecondary: Color(0xFF9AA4B4),
    textTertiary: Color(0xFF6E7889),
  );

  @override
  AppPalette copyWith({
    Brightness? brightness,
    Color? canvas,
    Color? surface,
    Color? surfaceElevated,
    Color? surfaceMuted,
    Color? border,
    Color? softBorder,
    Color? divider,
    Color? fieldFill,
    Color? fieldIconIdle,
    Color? hintText,
    Color? textPrimary,
    Color? textSecondary,
    Color? textTertiary,
  }) {
    return AppPalette(
      brightness: brightness ?? this.brightness,
      canvas: canvas ?? this.canvas,
      surface: surface ?? this.surface,
      surfaceElevated: surfaceElevated ?? this.surfaceElevated,
      surfaceMuted: surfaceMuted ?? this.surfaceMuted,
      border: border ?? this.border,
      softBorder: softBorder ?? this.softBorder,
      divider: divider ?? this.divider,
      fieldFill: fieldFill ?? this.fieldFill,
      fieldIconIdle: fieldIconIdle ?? this.fieldIconIdle,
      hintText: hintText ?? this.hintText,
      textPrimary: textPrimary ?? this.textPrimary,
      textSecondary: textSecondary ?? this.textSecondary,
      textTertiary: textTertiary ?? this.textTertiary,
    );
  }

  @override
  AppPalette lerp(ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return AppPalette(
      brightness: t < 0.5 ? brightness : other.brightness,
      canvas: Color.lerp(canvas, other.canvas, t)!,
      surface: Color.lerp(surface, other.surface, t)!,
      surfaceElevated: Color.lerp(surfaceElevated, other.surfaceElevated, t)!,
      surfaceMuted: Color.lerp(surfaceMuted, other.surfaceMuted, t)!,
      border: Color.lerp(border, other.border, t)!,
      softBorder: Color.lerp(softBorder, other.softBorder, t)!,
      divider: Color.lerp(divider, other.divider, t)!,
      fieldFill: Color.lerp(fieldFill, other.fieldFill, t)!,
      fieldIconIdle: Color.lerp(fieldIconIdle, other.fieldIconIdle, t)!,
      hintText: Color.lerp(hintText, other.hintText, t)!,
      textPrimary: Color.lerp(textPrimary, other.textPrimary, t)!,
      textSecondary: Color.lerp(textSecondary, other.textSecondary, t)!,
      textTertiary: Color.lerp(textTertiary, other.textTertiary, t)!,
    );
  }
}

/// Ergonomic access to the active [AppPalette] — `context.colors.surface`.
/// Falls back to [AppPalette.light] if (somehow) no extension is registered.
extension AppPaletteContext on BuildContext {
  AppPalette get colors =>
      Theme.of(this).extension<AppPalette>() ?? AppPalette.light;
}

/// The per-tenant BRAND accent (white-label, Day 186). Carries just the effective
/// [primary] color — the tenant's chosen brand color when one is set, else the
/// default [AppColors.primary]. Registered on [ThemeData.extensions] so any
/// brand-aware widget can read `context.brand.primary` and re-tint at load when a
/// tenant color arrives.
///
/// V1 SCOPE: this drives the [ColorScheme] seed + `ColorScheme.primary` (via the
/// `brandPrimary` param threaded through the theme builders) and the handful of
/// explicitly brand-aware widgets that opt into `context.brand`. The hundreds of
/// `const AppColors.primary` references across the app are NOT migrated here — a
/// const can't read a tenant value — so they keep the default indigo. Migrating
/// those to `context.brand.primary` is a later pass; V1 intentionally overrides
/// only the seed/scheme + opted-in widgets.
@immutable
class AppBrand extends ThemeExtension<AppBrand> {
  const AppBrand({required this.primary});

  /// The effective brand accent (tenant color or [AppColors.primary]).
  final Color primary;

  /// The default (un-branded) Anvatrix accent.
  static const AppBrand fallback = AppBrand(primary: AppColors.primary);

  @override
  AppBrand copyWith({Color? primary}) =>
      AppBrand(primary: primary ?? this.primary);

  @override
  AppBrand lerp(ThemeExtension<AppBrand>? other, double t) {
    if (other is! AppBrand) return this;
    return AppBrand(primary: Color.lerp(primary, other.primary, t)!);
  }
}

/// Ergonomic access to the active [AppBrand] — `context.brand.primary`.
/// Falls back to [AppBrand.fallback] (default indigo) if no extension is set.
extension AppBrandContext on BuildContext {
  AppBrand get brand =>
      Theme.of(this).extension<AppBrand>() ?? AppBrand.fallback;
}

/// Navigation color recipes — ONE source of truth for
/// the active pill, hover wash, and active inks, shared by the desktop rail,
/// collapsed rail icons, and the mobile More sheet so they can never drift.
/// All take the live [AppPalette] + the tenant brand color (white-label safe).
class AppNavColors {
  AppNavColors._();

  /// WCAG relative-luminance contrast ratio between two (opaque) colors.
  static double _contrast(Color a, Color b) {
    final la = a.computeLuminance();
    final lb = b.computeLuminance();
    final hi = la > lb ? la : lb;
    final lo = la > lb ? lb : la;
    return (hi + 0.05) / (lo + 0.05);
  }

  /// Nudge [c] toward [toward] in small steps until it clears [target] contrast
  /// against [bg]. A color that already passes is returned UNCHANGED — so the
  /// default brand (and any dark-enough tenant brand) renders byte-identical,
  /// and only a hostile white-label color (too light on the light rail, too
  /// dark on the dark rail) is corrected. Keeps nav legible for ANY tenant.
  static Color _floor(Color c, Color bg, double target, Color toward) {
    var out = c;
    for (var i = 0; i < 24 && _contrast(out, bg) < target; i++) {
      out = Color.lerp(out, toward, 0.08)!;
    }
    return out;
  }

  /// Darken [c] until its luminance is ≤ [maxL] (a no-op for anything already
  /// darker). Keeps a very bright tenant brand (amber/gold) from washing out
  /// the opaque dark pill so the light `textPrimary` label still clears AA.
  static Color _capLuminance(Color c, double maxL) {
    var out = c;
    for (var i = 0; i < 24 && out.computeLuminance() > maxL; i++) {
      out = Color.lerp(out, Colors.black, 0.08)!;
    }
    return out;
  }

  /// Soft brand pill behind the active row. Both modes return an OPAQUE color
  /// composited over the rail surface (so the ink/icon floors below measure
  /// contrast against the REAL pill — a translucent fill would report the raw
  /// brand luminance to computeLuminance, not the pale tint actually painted).
  /// Light: a low-alpha brand tint over white. Dark: a heavier tint over the
  /// elevated surface (a low-alpha fill is invisible on near-black); a
  /// near-black tenant brand is first lifted and a near-white one
  /// darkened so the pill stays distinct from the rail AND under the label.
  static Color activeFill(AppPalette palette, Color brand) {
    if (!palette.isDark) {
      return Color.alphaBlend(brand.withValues(alpha: 0.10), palette.surface);
    }
    final accent = _capLuminance(
      _floor(brand, palette.surfaceElevated, 2.0, Colors.white),
      0.55,
    );
    return Color.alphaBlend(
      accent.withValues(alpha: 0.22),
      palette.surfaceElevated,
    );
  }

  /// Hover wash for nav rows — visible on both surface families.
  static Color hoverFill(AppPalette palette) => palette.isDark
      ? Colors.white.withValues(alpha: 0.08)
      : palette.textPrimary.withValues(alpha: 0.05);

  /// Active LABEL ink, floored to ≥4.5:1 (WCAG AA text) on the pill for ANY
  /// tenant brand. Light: darkened brand, floored toward black. Dark: the light
  /// `textPrimary` normally (unchanged for the default + every reasonable
  /// brand), but a very bright tenant brand makes the opaque pill light enough
  /// that a light label fails — fall back to a floored dark label there.
  static Color activeInk(AppPalette palette, Color brand) {
    final pill = activeFill(palette, brand);
    if (palette.isDark) {
      if (_contrast(palette.textPrimary, pill) >= 4.5) {
        return palette.textPrimary;
      }
      return _floor(Colors.black, pill, 4.5, Colors.black);
    }
    return _floor(
      Color.lerp(brand, Colors.black, 0.18)!,
      pill,
      4.5,
      Colors.black,
    );
  }

  /// Active ICON + 3px accent-bar tint, floored to ≥3:1 (WCAG non-text UI) on
  /// the pill: brand on light, lightened brand on dark so it pops off the
  /// opaque pill.
  static Color activeIcon(AppPalette palette, Color brand) {
    final pill = activeFill(palette, brand);
    return palette.isDark
        ? _floor(
            Color.lerp(brand, Colors.white, 0.30)!,
            pill,
            3.0,
            Colors.white,
          )
        : _floor(brand, pill, 3.0, Colors.black);
  }

  /// Make ANY hue legible as a per-item nav-ICON glyph on the rail surface
  /// (≥3:1, the WCAG non-text floor) in BOTH themes: darken toward black on the
  /// light surface, lighten toward white on the dark elevated surface. A hue
  /// that already passes is returned unchanged (keeps the intended color). Lets
  /// the rail carry a distinct color per nav item without any of them washing
  /// out on white or disappearing into the near-black dark rail.
  static Color iconTint(AppPalette palette, Color hue, {Color? background}) {
    final bg =
        background ??
        (palette.isDark ? palette.surfaceElevated : palette.surface);
    return _floor(hue, bg, 3.0, palette.isDark ? Colors.white : Colors.black);
  }
}

/// Elevation tokens. Neutral surfaces use cool ink; focus + brand accents use
/// indigo. All within the design-system shadow budget.
class AppShadow {
  AppShadow._();

  /// sm — resting card / list-row / info-card / task-tile.
  static const List<BoxShadow> sm = [
    BoxShadow(color: Color(0x0A111827), blurRadius: 16, offset: Offset(0, 6)),
  ];

  /// md — header "hero" surface (two-layer soft + contact).
  static const List<BoxShadow> md = [
    BoxShadow(color: Color(0x10111827), blurRadius: 28, offset: Offset(0, 14)),
    BoxShadow(color: Color(0x08111827), blurRadius: 10, offset: Offset(0, 4)),
  ];

  /// lg — card/tile on hover or pressed-lift.
  static const List<BoxShadow> lg = [
    BoxShadow(color: Color(0x17111827), blurRadius: 32, offset: Offset(0, 14)),
  ];

  static const List<BoxShadow> glow = [
    BoxShadow(
      color: Color(0x1F3D5AFE),
      blurRadius: 24,
      offset: Offset(0, 10),
      spreadRadius: -6,
    ),
  ];

  // Interactive lead-card (ink + brand tint).
  static const List<BoxShadow> cardRest = [
    BoxShadow(color: Color(0x0A111827), blurRadius: 12, offset: Offset(0, 4)),
    BoxShadow(color: Color(0x143D5AFE), blurRadius: 2, offset: Offset(0, 1)),
  ];
  static const List<BoxShadow> cardHover = [
    BoxShadow(
      color: Color(0x1F111827),
      blurRadius: 28,
      offset: Offset(0, 12),
      spreadRadius: -2,
    ),
    BoxShadow(
      color: Color(0x223D5AFE),
      blurRadius: 10,
      offset: Offset(0, 4),
      spreadRadius: -3,
    ),
  ];

  // Text-field depth (cool-slate ink).
  static const List<BoxShadow> fieldRest = [
    BoxShadow(color: Color(0x0F101828), blurRadius: 16, offset: Offset(0, 6)),
    BoxShadow(color: Color(0x0A101828), blurRadius: 4, offset: Offset(0, 1)),
  ];
  static const List<BoxShadow> fieldFocus = [
    BoxShadow(
      color: Color(0x263D5AFE),
      blurRadius: 18,
      offset: Offset(0, 4),
      spreadRadius: 1,
    ),
    BoxShadow(color: Color(0x0A101828), blurRadius: 4, offset: Offset(0, 1)),
  ];

  // Dropdown overlay menu (two-layer ambient + contact).
  static const List<BoxShadow> menu = [
    BoxShadow(color: Color(0x14101828), blurRadius: 24, offset: Offset(0, 12)),
    BoxShadow(color: Color(0x0A101828), blurRadius: 6, offset: Offset(0, 2)),
  ];

  // Brand glow for the avatar disc.
  static const List<BoxShadow> avatarGlow = [
    BoxShadow(color: Color(0x333D5AFE), blurRadius: 12, offset: Offset(0, 4)),
  ];
}

class AppGlass {
  AppGlass._();

  static LinearGradient surfaceGradient(
    Color accent, {
    bool active = false,
    bool hover = false,
  }) {
    final tint = active ? (hover ? 0.048 : 0.036) : (hover ? 0.026 : 0.018);
    final whiteTop = active ? 0.86 : (hover ? 0.82 : 0.78);
    final whiteBottom = active ? 0.66 : (hover ? 0.62 : 0.58);
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Colors.white.withValues(alpha: whiteTop),
        accent.withValues(alpha: tint),
        Colors.white.withValues(alpha: whiteBottom),
      ],
    );
  }

  static LinearGradient actionGradient(Color accent, {bool hover = false}) {
    final lift = hover ? 0.10 : 0.04;
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Color.lerp(accent, Colors.white, lift + 0.10) ?? accent,
        accent,
        Color.lerp(accent, AppColors.primaryText, hover ? 0.10 : 0.05) ??
            accent,
      ],
    );
  }

  static LinearGradient darkGradient({
    bool active = false,
    bool hover = false,
  }) {
    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        Colors.white.withValues(alpha: active ? 0.18 : (hover ? 0.10 : 0.04)),
        AppColors.accentViolet.withValues(
          alpha: active ? 0.24 : (hover ? 0.12 : 0.03),
        ),
        AppColors.accentBlue.withValues(
          alpha: active ? 0.16 : (hover ? 0.08 : 0.02),
        ),
      ],
    );
  }

  static BoxDecoration surface({
    Color accent = AppColors.primary,
    bool active = false,
    bool hover = false,
    double radius = AppRadius.lg,
  }) {
    return BoxDecoration(
      gradient: surfaceGradient(accent, active: active, hover: hover),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: accent.withValues(
          alpha: active ? (hover ? 0.22 : 0.18) : (hover ? 0.17 : 0.12),
        ),
      ),
      boxShadow: [
        BoxShadow(
          color: accent.withValues(
            alpha: active ? (hover ? 0.10 : 0.075) : (hover ? 0.08 : 0.055),
          ),
          blurRadius: hover ? 20 : 14,
          offset: Offset(0, hover ? 7 : 4),
          spreadRadius: hover ? -8 : -9,
        ),
        BoxShadow(
          color: Colors.white.withValues(alpha: hover ? 0.54 : 0.34),
          blurRadius: 10,
          offset: const Offset(-3, -3),
          spreadRadius: -5,
        ),
      ],
    );
  }

  static BoxDecoration pill({
    required Color accent,
    bool active = false,
    bool hover = false,
  }) {
    return surface(
      accent: accent,
      active: active,
      hover: hover,
      radius: AppRadius.pill,
    );
  }

  static BoxDecoration action({
    required Color accent,
    bool hover = false,
    bool enabled = true,
    double radius = AppRadius.md,
  }) {
    return BoxDecoration(
      gradient: enabled
          ? actionGradient(accent, hover: hover)
          : LinearGradient(
              colors: [
                AppColors.border.withValues(alpha: 0.84),
                AppColors.softBorder.withValues(alpha: 0.72),
              ],
            ),
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(
        color: enabled
            ? Colors.white.withValues(alpha: 0.28)
            : AppColors.border,
      ),
      boxShadow: enabled
          ? [
              BoxShadow(
                color: accent.withValues(alpha: hover ? 0.32 : 0.22),
                blurRadius: hover ? 22 : 16,
                offset: Offset(0, hover ? 9 : 5),
                spreadRadius: -5,
              ),
            ]
          : const [],
    );
  }
}

/// Interactive-state border tints (of [AppColors.primary]).
class AppBorders {
  AppBorders._();
  static const Color hover = Color(
    0x664B39EF,
  ); // primary @40% — field/select hover
  static const Color cardHover = Color(0x474B39EF); // primary @28%
  static const Color fieldHover = Color(0xFFC4CEDA); // neutral hover
}

/// Motion durations.
class AppGradients {
  AppGradients._();

  static const LinearGradient action = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.primary, AppColors.accentBlue],
  );
  static const LinearGradient fresh = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.secondary, AppColors.accentLime],
  );
  static const LinearGradient warm = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.tertiary, AppColors.accentPink],
  );
  static const LinearGradient pageWash = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFF7F9FF), Color(0xFFF9FBFF), Color(0xFFF5FFFC)],
  );
  static const LinearGradient surfaceSheen = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Colors.white, Color(0xFFFBFCFF)],
  );
}

class AppDuration {
  AppDuration._();
  static const Duration fieldFocus = Duration(milliseconds: 180);
  static const Duration hover = Duration(milliseconds: 160);
  static const Duration press = Duration(milliseconds: 120);
  static const Duration menuOpen = Duration(milliseconds: 180);
  static const Duration entrance = Duration(milliseconds: 400);
  static const Duration morph = Duration(milliseconds: 420);
  static const Duration sheet = Duration(milliseconds: 280);
}

class AppCurve {
  AppCurve._();
  static const Curve standard = Curves.easeOutCubic;
  static const Curve exit = Curves.easeInCubic;
}

/// 4-pt spacing scale.
class AppSpacing {
  AppSpacing._();
  static const double xs = 4;
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double xl = 24;
  static const double xxl = 32;
}

/// Corner-radius scale.
class AppRadius {
  AppRadius._();
  static const double sm = 8;
  static const double md = 12;
  static const double lg = 16;
  static const double pill = 999;
}

/// Light + dark [ThemeData], assembled from one shared builder so the two themes
/// never drift. Mode-dependent neutrals come from [AppPalette]; brand hues from
/// [AppColors]. The palette is registered on [ThemeData.extensions] so any widget
/// can read `context.colors`.
///
/// [brandPrimary] (white-label, Day 186) overrides the [ColorScheme] seed +
/// `ColorScheme.primary` with the tenant's brand color; null → default
/// [AppColors.primary]. It also drives the registered [AppBrand] extension so
/// opted-in widgets can read `context.brand.primary`.
ThemeData buildLightTheme({Color? brandPrimary}) =>
    _buildTheme(AppPalette.light, brandPrimary: brandPrimary);
ThemeData buildDarkTheme({Color? brandPrimary}) =>
    _buildTheme(AppPalette.dark, brandPrimary: brandPrimary);

/// Back-compat alias for callers that predate dark mode — equals
/// [buildLightTheme]. New code should select via `ThemeController`.
ThemeData buildAppTheme() => buildLightTheme();

ThemeData _buildTheme(AppPalette palette, {Color? brandPrimary}) {
  final isDark = palette.isDark;
  // White-label: the tenant's brand color re-tints the scheme seed + primary.
  // Null (default / un-branded tenant / tests) keeps the Anvatrix indigo, so the
  // app is byte-identical to before when no brand color is set.
  final Color effectivePrimary = brandPrimary ?? AppColors.primary;
  final colorScheme = ColorScheme.fromSeed(
    seedColor: effectivePrimary,
    brightness: isDark ? Brightness.dark : Brightness.light,
    primary: effectivePrimary,
    onPrimary: AppColors.onPrimary,
    secondary: AppColors.secondary,
    tertiary: AppColors.tertiary,
    error: AppColors.error,
    surface: palette.surface,
    onSurface: palette.textPrimary,
  );

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: colorScheme,
    scaffoldBackgroundColor: palette.canvas,
    visualDensity: VisualDensity.adaptivePlatformDensity,
    // Bundled Inter (pubspec `fonts:`), loaded natively → every widget (incl.
    // ChoiceChip filter labels) defaults to Inter at the FIRST layout, so there is
    // no fallback-font swap to clip a tight label. Replaces google_fonts, whose
    // 8.x bundled matching failed and re-introduced the "Lost"->"Los" clip.
    fontFamily: 'Inter',
    // Inter carries NO Devanagari - U+0905, U+0915, U+093F and U+0964 are absent
    // from every bundled weight (read from the TTF cmap, 28-Aug-2026). The five
    // public legal pages ship ~18,700 Devanagari codepoints behind the
    // "English / Hindi" toggle that exists for DPDP section 10.11, so until now
    // every one of those glyphs rendered in whatever face the platform happened
    // to pick - a different metric per device, on a compliance surface.
    //
    // This changes Devanagari rendering ONLY. Inter still resolves first, so no
    // Latin glyph moves and no golden shifts. Q-008, D-022.
    fontFamilyFallback: const <String>['Noto Sans Devanagari'],
  );

  return base.copyWith(
    extensions: <ThemeExtension<dynamic>>[
      palette,
      AppBrand(primary: effectivePrimary),
      // The Figma-derived token bundle (G6, D-011). Registering it here rather
      // than wrapping the app means every route, dialog and root overlay can
      // reach it, all 206 existing test files get it with no harness change,
      // and it rides ThemeData.lerp so a theme cross-fade tweens instead of
      // snapping. NOTHING reads it yet: no widget calls
      // Theme.of(context).extension<AnvTokens>(), so this moves no pixel. The
      // tenant brandPrimary above is deliberately NOT threaded into it — the
      // token contract is the design system, not the white-label channel.
      AnvTokens.forBrightness(isDark ? Brightness.dark : Brightness.light),
    ],
    textTheme: base.textTheme.apply(
      bodyColor: palette.textPrimary,
      displayColor: palette.textPrimary,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.fieldFill,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.lg,
      ),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: BorderSide(color: palette.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: BorderSide(color: palette.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: const BorderSide(color: AppColors.primary, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: const BorderSide(color: AppColors.error, width: 1.2),
      ),
      focusedErrorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        borderSide: const BorderSide(color: AppColors.error, width: 1.5),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: AppColors.onPrimary,
        minimumSize: const Size(0, 48),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        textStyle: const TextStyle(
          fontFamily: 'Inter',
          // Hardcoding the family here bypasses ThemeData.fontFamilyFallback,
          // and one real button label is Devanagari: the Hindi toggle on the
          // legal pages.
          fontFamilyFallback: <String>['Noto Sans Devanagari'],
          fontWeight: FontWeight.w600,
          fontSize: 15,
        ),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.primary,
        minimumSize: const Size(0, 48),
        side: BorderSide(color: palette.border),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
        ),
        textStyle: const TextStyle(
          fontFamily: 'Inter',
          // Hardcoding the family here bypasses ThemeData.fontFamilyFallback,
          // and one real button label is Devanagari: the Hindi toggle on the
          // legal pages.
          fontFamilyFallback: <String>['Noto Sans Devanagari'],
          fontWeight: FontWeight.w600,
          fontSize: 15,
        ),
      ),
    ),
    dividerTheme: DividerThemeData(color: palette.divider, thickness: 1),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return AppColors.primary;
          }
          return palette.textSecondary;
        }),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return AppColors.primary.withValues(alpha: 0.08);
          }
          return Colors.transparent;
        }),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.md),
          ),
        ),
      ),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: palette.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.md),
        side: BorderSide(color: palette.border),
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        // Inverts cleanly in both modes (dark chip on light, light chip on dark).
        color: palette.textPrimary,
        borderRadius: BorderRadius.circular(AppRadius.sm),
      ),
      textStyle: TextStyle(
        color: palette.surface,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStatePropertyAll(
        AppColors.primary.withValues(alpha: 0.36),
      ),
      radius: const Radius.circular(AppRadius.pill),
      thickness: const WidgetStatePropertyAll(5.0),
    ),
  );
}
