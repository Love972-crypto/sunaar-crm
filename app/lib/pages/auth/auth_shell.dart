import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:lottie/lottie.dart';

import '../../core/theme.dart';
import '../../widgets/login_hero_view.dart';
import '../landing/landing_style.dart';
import '../landing/landing_widgets.dart';
import '../landing/product_preview.dart';

/// Shared dark "glow" shell for the auth screens (Login / Sign up) so they feel
/// like one continuous experience with the public landing page.
///
/// On wide screens it shows a two-column split — an animated brand "visual"
/// panel on the LEFT and the frosted-glass form card on the RIGHT. On narrow
/// screens the visual is dropped and the card centres on its own, which keeps
/// the form comfortable on phones.
///
/// The left visual reuses the same [ProductPreview] dashboard the marketing
/// hero uses, so both halves of the product feel identical. A Lottie animation
/// can be layered in later via [lottieUrl] (a LottieFiles CDN link) or
/// [lottieAsset] (a bundled `.json`); until then the preview shows.
class AuthShell extends StatelessWidget {
  const AuthShell({
    super.key,
    required this.child,
    required this.onHome,
    this.maxWidth = 460,
    this.panelEyebrow = 'AI CRM + HRMS',
    this.panelTitle = 'The AI CRM built for how India sells',
    this.panelSubtitle =
        'Leads, pipeline, AI scoring and your whole team — in one secure workspace.',
    this.panelBullets = const [
      'AI lead scoring on every deal',
      'CRM + HRMS in one workspace',
      'Multi-tenant & secure by design',
    ],
    this.lottieAsset,
    this.lottieUrl,
  });

  /// The form contents rendered inside the glass card.
  final Widget child;

  /// Tapped from the logo and the "Back to home" button.
  final VoidCallback onHome;

  /// Max width of the card column.
  final double maxWidth;

  /// Copy for the left visual panel.
  final String panelEyebrow;
  final String panelTitle;
  final String panelSubtitle;
  final List<String> panelBullets;

  /// Optional Lottie sources for the left panel. [lottieUrl] takes priority;
  /// if neither is set (or one fails to load) the [ProductPreview] shows.
  final String? lottieAsset;
  final String? lottieUrl;

  /// Below this width we collapse to a single centred card (no visual panel).
  static const double _splitBreakpoint = 940;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: LandingStyle.bgBottom,
      body: DecoratedBox(
        decoration: const BoxDecoration(gradient: LandingStyle.pageGradient),
        child: Stack(
          children: [
            // Ambient brand glow, top-left and bottom-right.
            Positioned(
              top: -90,
              left: -70,
              child: buildAmbientOrb(LandingStyle.glowViolet, 280),
            ),
            Positioned(
              bottom: -110,
              right: -80,
              child: buildAmbientOrb(LandingStyle.glowTeal, 320),
            ),
            SafeArea(
              child: Column(
                children: [
                  _TopBar(onHome: onHome),
                  Expanded(
                    child: LayoutBuilder(
                      builder: (context, constraints) {
                        final wide = constraints.maxWidth >= _splitBreakpoint;
                        if (!wide) return _formArea();
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Expanded(
                              flex: 6,
                              child: _AuthVisual(
                                eyebrow: panelEyebrow,
                                title: panelTitle,
                                subtitle: panelSubtitle,
                                bullets: panelBullets,
                                lottieAsset: lottieAsset,
                                lottieUrl: lottieUrl,
                              ),
                            ),
                            Expanded(flex: 5, child: _formArea()),
                          ],
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// The scrollable, centred glass card that holds the form [child].
  Widget _formArea() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.xl,
          AppSpacing.md,
          AppSpacing.xl,
          AppSpacing.xxl,
        ),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: _Card(child: child)
              .animate()
              .fadeIn(duration: 500.ms)
              .slideY(
                begin: 0.06,
                end: 0,
                duration: 500.ms,
                curve: Curves.easeOutCubic,
              ),
        ),
      ),
    );
  }

}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.onHome});
  final VoidCallback onHome;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        children: [
          LandingLogo(onTap: onHome),
          const Spacer(),
          // Native/mobile app has no marketing landing → no "Back to home"
          // (the router also bounces '/' to login on mobile). Web keeps it.
          if (kIsWeb)
            TextButton.icon(
              onPressed: onHome,
              icon: const Icon(Icons.arrow_back_rounded, size: 18),
              label: const Text('Back to home'),
              style: TextButton.styleFrom(
                foregroundColor: LandingStyle.textSecondary,
              ),
            ),
        ],
      ),
    );
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.xl),
      decoration: BoxDecoration(
        color: LandingStyle.surface.withValues(alpha: 0.65),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: LandingStyle.glassBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.35),
            blurRadius: 40,
            offset: const Offset(0, 20),
          ),
        ],
      ),
      child: child,
    );
  }
}

/// The animated left-hand panel: the shared [ProductPreview] dashboard (or a
/// Lottie animation, if supplied) over a headline + benefit bullets.
class _AuthVisual extends StatelessWidget {
  const _AuthVisual({
    required this.eyebrow,
    required this.title,
    required this.subtitle,
    required this.bullets,
    this.lottieAsset,
    this.lottieUrl,
  });

  final String eyebrow;
  final String title;
  final String subtitle;
  final List<String> bullets;
  final String? lottieAsset;
  final String? lottieUrl;

  @override
  Widget build(BuildContext context) {
    // Full-bleed animated hero fills the space ABOVE the copy, so the panel
    // sizes to its own column — no scroll box, and the animation is never
    // boxed/clipped. Copy sits in a padded band at the bottom.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: _art()),
        Padding(
          padding: const EdgeInsets.fromLTRB(56, 8, 56, 44),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 540),
            child: _AuthTextBlock(
              eyebrow: eyebrow,
              title: title,
              subtitle: subtitle,
              bullets: bullets,
            ),
          ),
        ),
      ],
    );
  }

  Widget _art() {
    if (lottieUrl != null && lottieUrl!.isNotEmpty) {
      return Lottie.network(
        lottieUrl!,
        height: 320,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const ProductPreview(),
      );
    }
    if (lottieAsset != null && lottieAsset!.isNotEmpty) {
      return Lottie.asset(
        lottieAsset!,
        height: 320,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => const ProductPreview(),
      );
    }
    // Default (no Lottie supplied): the transparent WebGL intro on web; the
    // product-preview mockup on native/VM (see login_hero_view.dart).
    return loginHeroView();
  }
}

/// Headline + subtitle + tick-mark benefit bullets shown under the visual.
class _AuthTextBlock extends StatelessWidget {
  const _AuthTextBlock({
    required this.eyebrow,
    required this.title,
    required this.subtitle,
    required this.bullets,
  });

  final String eyebrow;
  final String title;
  final String subtitle;
  final List<String> bullets;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        EyebrowChip(eyebrow),
        const SizedBox(height: AppSpacing.lg),
        Text(
          title,
          style: const TextStyle(
            color: LandingStyle.textPrimary,
            fontSize: 30,
            height: 1.15,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        Text(
          subtitle,
          style: const TextStyle(
            color: LandingStyle.textSecondary,
            fontSize: 15,
            height: 1.5,
          ),
        ),
        const SizedBox(height: AppSpacing.xl),
        for (final b in bullets)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.md),
            child: _bullet(b),
          ),
      ],
    )
        .animate()
        .fadeIn(duration: 520.ms, delay: 350.ms)
        .slideY(
          begin: 0.12,
          end: 0,
          duration: 520.ms,
          delay: 350.ms,
          curve: Curves.easeOutCubic,
        );
  }

  Widget _bullet(String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 24,
          height: 24,
          decoration: const BoxDecoration(
            gradient: LandingStyle.brandGradient,
            shape: BoxShape.circle,
          ),
          child: const Icon(Icons.check_rounded, size: 15, color: Colors.white),
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Text(
              text,
              style: const TextStyle(
                color: LandingStyle.textSecondary,
                fontSize: 14.5,
                height: 1.4,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Centered card heading: a bold white [title] over a muted [subtitle]. Shared
/// by the Login and Sign up cards.
class AuthHeading extends StatelessWidget {
  const AuthHeading({super.key, required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(
          title,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: LandingStyle.textPrimary,
            fontSize: 26,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.5,
          ),
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: LandingStyle.textSecondary,
            fontSize: 14.5,
            height: 1.4,
          ),
        ),
      ],
    );
  }
}

/// A dark, glass-styled text field that matches the landing aesthetic. Used for
/// every input on the Login / Sign up screens (the app theme is light, so we
/// style the decoration explicitly here rather than relying on the theme).
class AuthField extends StatelessWidget {
  const AuthField({
    super.key,
    required this.controller,
    required this.label,
    required this.icon,
    this.hint,
    this.keyboardType,
    this.textInputAction,
    this.textCapitalization = TextCapitalization.none,
    this.obscureText = false,
    this.suffixIcon,
    this.onSubmitted,
    this.autofillHints,
  });

  final TextEditingController controller;
  final String label;
  final IconData icon;
  final String? hint;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final TextCapitalization textCapitalization;
  final bool obscureText;
  final Widget? suffixIcon;
  final ValueChanged<String>? onSubmitted;
  final Iterable<String>? autofillHints;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      keyboardType: keyboardType,
      textInputAction: textInputAction,
      textCapitalization: textCapitalization,
      obscureText: obscureText,
      onSubmitted: onSubmitted,
      autofillHints: autofillHints,
      cursorColor: LandingStyle.glowPurple,
      style: const TextStyle(color: LandingStyle.textPrimary, fontSize: 15),
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        filled: true,
        fillColor: LandingStyle.glassFill,
        labelStyle: const TextStyle(color: LandingStyle.textMuted),
        floatingLabelStyle: const TextStyle(color: LandingStyle.glowPurple),
        hintStyle: const TextStyle(color: LandingStyle.textMuted),
        prefixIcon: Icon(icon, color: LandingStyle.textMuted, size: 20),
        prefixIconColor: LandingStyle.textMuted,
        suffixIcon: suffixIcon,
        suffixIconColor: LandingStyle.textMuted,
        enabledBorder: _border(LandingStyle.glassBorder),
        border: _border(LandingStyle.glassBorder),
        focusedBorder: _border(
          LandingStyle.glowPurple.withValues(alpha: 0.85),
          width: 1.5,
        ),
      ),
    );
  }

  static OutlineInputBorder _border(Color color, {double width = 1}) {
    return OutlineInputBorder(
      borderRadius: BorderRadius.circular(AppRadius.md),
      borderSide: BorderSide(color: color, width: width),
    );
  }
}
