import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../core/theme.dart';

/// Visual tokens for the public marketing site — the dark, "glow" landing page
/// shown at `/` before sign-in (Frontend-blueprint §9, §10 Marketing area).
///
/// The app itself ships a LIGHT theme (see [buildAppTheme]); the landing page
/// is deliberately dark + premium, so it carries its own palette here rather
/// than fighting the app theme. Brand hues still derive from [AppColors] so the
/// two halves of the product feel like one brand.
class LandingStyle {
  LandingStyle._();

  // Dark backdrop (top → bottom of the page gradient).
  static const Color bgTop = Color(0xFF0B0A1A);
  static const Color bgMid = Color(0xFF0D0B22);
  static const Color bgBottom = Color(0xFF070610);

  // Glass surface base.
  static const Color surface = Color(0xFF141329);

  // Brand glow hues (a touch brighter than the app primary so they "glow").
  static const Color glowPurple = Color(0xFF7C5CFF);
  static const Color glowViolet = AppColors.primary; // 0xFF4B39EF
  static const Color glowTeal = AppColors.secondary; // 0xFF39D2C0
  // Soft indigo for fine constellation links on the auth hero (login_hero_view).
  static const Color glowLink = Color(0xFF6E7BFF);

  // Error / danger on the dark auth surface (signup wizard, reset pages).
  static const Color dangerText = Color(0xFFFF8DA1); // error text + icons
  static const Color dangerGlow = Color(
    0xFFE24B6A,
  ); // danger fill / border / shadow
  static const Color dangerBorder = Color(0xFFFF6B81); // unfocused error border

  // Text on dark.
  static const Color textPrimary = Color(0xFFF6F6FF);
  static const Color textSecondary = Color(0xFFC2C0DC);
  static const Color textMuted = Color(0xFF8A87A8);

  // Glass fills / borders (alpha over white).
  static final Color glassFill = Colors.white.withValues(alpha: 0.04);
  static final Color glassFillStrong = Colors.white.withValues(alpha: 0.07);
  static final Color glassBorder = Colors.white.withValues(alpha: 0.10);

  /// Max readable content width; sections center within this.
  static const double maxContentWidth = 1180;

  static const LinearGradient pageGradient = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [bgTop, bgMid, bgBottom],
  );

  /// Purple → violet → teal brand sweep, used for headlines, CTAs, accents.
  static const LinearGradient brandGradient = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [glowPurple, glowViolet, glowTeal],
  );

  /// OPTIONAL hero Lottie. Paste a LottieFiles `.json` URL here (the CDN sends
  /// CORS headers, so `Lottie.network` works on web) and the hero will show it
  /// with a graceful fallback. Left empty by default so there is no broken
  /// network call until an animation is chosen.
  static const String heroLottieUrl = '';

  /// Standard glass decoration for cards / panels.
  static BoxDecoration glass({
    double radius = AppRadius.lg,
    bool strong = false,
  }) {
    return BoxDecoration(
      color: strong ? glassFillStrong : glassFill,
      borderRadius: BorderRadius.circular(radius),
      border: Border.all(color: glassBorder),
    );
  }
}

/// Responsive breakpoints (Finalblueprint §1: mobile <768, tablet 768–1279,
/// desktop ≥1280).
class Breakpoints {
  Breakpoints._();
  static const double mobile = 768;
  static const double desktop = 1280;

  static bool isMobile(BuildContext c) => MediaQuery.sizeOf(c).width < mobile;
  static bool isDesktop(BuildContext c) =>
      MediaQuery.sizeOf(c).width >= desktop;
}

/// Wraps section content: the caller paints the full-bleed background, this
/// centers the inner content to [LandingStyle.maxContentWidth] with responsive
/// vertical + horizontal padding.
class SectionShell extends StatelessWidget {
  const SectionShell({
    super.key,
    required this.child,
    this.vertical = 96,
    this.maxWidth = LandingStyle.maxContentWidth,
  });

  final Widget child;
  final double vertical;
  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final isMobile = Breakpoints.isMobile(context);
    return Padding(
      padding: EdgeInsets.symmetric(
        horizontal: isMobile ? AppSpacing.xl : AppSpacing.xxl,
        vertical: isMobile ? vertical * 0.6 : vertical,
      ),
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: child,
        ),
      ),
    );
  }
}

/// Paints [text] with [LandingStyle.brandGradient] (or a custom [gradient]).
class GradientText extends StatelessWidget {
  const GradientText(
    this.text, {
    super.key,
    required this.style,
    this.gradient = LandingStyle.brandGradient,
    this.textAlign,
  });

  final String text;
  final TextStyle style;
  final Gradient gradient;
  final TextAlign? textAlign;

  @override
  Widget build(BuildContext context) {
    return ShaderMask(
      blendMode: BlendMode.srcIn,
      shaderCallback: (bounds) => gradient.createShader(
        Rect.fromLTWH(0, 0, bounds.width, bounds.height),
      ),
      child: Text(
        text,
        textAlign: textAlign,
        style: style.copyWith(color: Colors.white),
      ),
    );
  }
}

/// A small uppercase "eyebrow" pill used above section headings.
class EyebrowChip extends StatelessWidget {
  const EyebrowChip(this.label, {super.key, this.icon});
  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: LandingStyle.glowPurple.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: LandingStyle.glowPurple.withValues(alpha: 0.30),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 14, color: LandingStyle.glowPurple),
            const SizedBox(width: AppSpacing.sm),
          ],
          Text(
            label.toUpperCase(),
            style: const TextStyle(
              color: LandingStyle.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
              letterSpacing: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

/// Fades + lifts its [child] into view the first time it scrolls on-screen.
/// Keeps layout space reserved (no jump) by rendering an invisible copy until
/// revealed. Uses [VisibilityDetector] so it works inside a long scroll view.
class Reveal extends StatefulWidget {
  const Reveal({super.key, required this.child, this.delayMs = 0});
  final Widget child;
  final int delayMs;

  @override
  State<Reveal> createState() => _RevealState();
}

class _RevealState extends State<Reveal> {
  // Unique + stable per State instance — VisibilityDetector requires it.
  final Key _detectorKey = UniqueKey();
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    return VisibilityDetector(
      key: _detectorKey,
      onVisibilityChanged: (info) {
        if (!_shown && mounted && info.visibleFraction > 0.10) {
          setState(() => _shown = true);
        }
      },
      child: _shown
          ? widget.child
                .animate()
                .fadeIn(duration: 600.ms, delay: widget.delayMs.ms)
                .slideY(
                  begin: 0.14,
                  end: 0,
                  duration: 600.ms,
                  delay: widget.delayMs.ms,
                  curve: Curves.easeOutCubic,
                )
          : Opacity(opacity: 0, child: widget.child),
    );
  }
}
