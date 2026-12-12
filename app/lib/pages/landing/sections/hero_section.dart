import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:lottie/lottie.dart';

import '../../../core/theme.dart';
import '../landing_style.dart';
import '../landing_widgets.dart';
import '../product_preview.dart';

/// The hero: gradient headline, value prop, primary/secondary CTAs and an
/// animated glass "product preview" card floating amid brand-coloured glow.
class HeroSection extends StatelessWidget {
  const HeroSection({
    super.key,
    required this.onPrimary,
    required this.onSecondary,
  });

  /// "Start for free" → /signup.
  final VoidCallback onPrimary;

  /// "Login" → /login.
  final VoidCallback onSecondary;

  @override
  Widget build(BuildContext context) {
    final isMobile = Breakpoints.isMobile(context);

    return Stack(
      children: [
        // Ambient brand glow behind everything.
        Positioned(
          top: -140,
          left: -90,
          child: _orb(LandingStyle.glowViolet, 440),
        ),
        Positioned(
          top: 30,
          right: -130,
          child: _orb(LandingStyle.glowTeal, 380, delayMs: 700),
        ),
        Padding(
          padding: EdgeInsets.only(
            top: isMobile ? 116 : 150,
            bottom: isMobile ? 60 : 110,
            left: isMobile ? AppSpacing.xl : AppSpacing.xxl,
            right: isMobile ? AppSpacing.xl : AppSpacing.xxl,
          ),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: LandingStyle.maxContentWidth,
              ),
              child: isMobile
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        _HeroText(
                          center: true,
                          onPrimary: onPrimary,
                          onSecondary: onSecondary,
                        ),
                        const SizedBox(height: AppSpacing.xxl),
                        const _HeroVisual(),
                      ],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Expanded(
                          flex: 6,
                          child: _HeroText(
                            onPrimary: onPrimary,
                            onSecondary: onSecondary,
                          ),
                        ),
                        const SizedBox(width: AppSpacing.xxl),
                        const Expanded(flex: 5, child: _HeroVisual()),
                      ],
                    ),
            ),
          ),
        ),
      ],
    );
  }
}

/// A soft radial glow that gently breathes.
Widget _orb(Color color, double size, {int delayMs = 0}) {
  return IgnorePointer(
    child:
        Container(
              width: size,
              height: size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(
                  colors: [
                    color.withValues(alpha: 0.45),
                    color.withValues(alpha: 0.0),
                  ],
                ),
              ),
            )
            .animate(onPlay: (c) => c.repeat(reverse: true))
            .fade(
              begin: 0.35,
              end: 0.65,
              duration: 4.seconds,
              delay: delayMs.ms,
            )
            .scale(
              begin: const Offset(0.9, 0.9),
              end: const Offset(1.12, 1.12),
              duration: 5.seconds,
              delay: delayMs.ms,
              curve: Curves.easeInOut,
            ),
  );
}

class _HeroText extends StatelessWidget {
  const _HeroText({
    required this.onPrimary,
    required this.onSecondary,
    this.center = false,
  });

  final VoidCallback onPrimary;
  final VoidCallback onSecondary;
  final bool center;

  @override
  Widget build(BuildContext context) {
    final isMobile = Breakpoints.isMobile(context);
    final headlineSize = isMobile ? 38.0 : 56.0;
    final crossAxis = center
        ? CrossAxisAlignment.center
        : CrossAxisAlignment.start;
    final textAlign = center ? TextAlign.center : TextAlign.start;

    return Column(
      crossAxisAlignment: crossAxis,
      mainAxisSize: MainAxisSize.min,
      children: [
        const EyebrowChip('AI-powered CRM + HRMS', icon: Icons.auto_awesome)
            .animate()
            .fadeIn(duration: 500.ms)
            .slideY(begin: 0.4, end: 0, duration: 500.ms),
        const SizedBox(height: AppSpacing.lg),
        Column(
              crossAxisAlignment: crossAxis,
              children: [
                Text(
                  'The AI CRM built for',
                  textAlign: textAlign,
                  style: TextStyle(
                    color: LandingStyle.textPrimary,
                    fontSize: headlineSize,
                    height: 1.05,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1.2,
                  ),
                ),
                GradientText(
                  'how India sells.',
                  textAlign: textAlign,
                  style: TextStyle(
                    fontSize: headlineSize,
                    height: 1.12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1.2,
                  ),
                ),
              ],
            )
            .animate()
            .fadeIn(duration: 600.ms, delay: 120.ms)
            .slideY(begin: 0.2, end: 0, duration: 600.ms, delay: 120.ms),
        const SizedBox(height: AppSpacing.lg),
        ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: Text(
                'Anvatrix unifies your leads, pipeline, team and payroll into one '
                'intelligent workspace — so you spend less time on busywork and '
                'more time closing.',
                textAlign: textAlign,
                style: const TextStyle(
                  color: LandingStyle.textSecondary,
                  fontSize: 17,
                  height: 1.6,
                ),
              ),
            )
            .animate()
            .fadeIn(duration: 600.ms, delay: 240.ms)
            .slideY(begin: 0.2, end: 0, duration: 600.ms, delay: 240.ms),
        const SizedBox(height: AppSpacing.xl),
        Wrap(
              spacing: AppSpacing.md,
              runSpacing: AppSpacing.md,
              alignment: center ? WrapAlignment.center : WrapAlignment.start,
              children: [
                BrandButton(
                  label: 'Start for free',
                  icon: Icons.arrow_forward_rounded,
                  large: true,
                  onPressed: onPrimary,
                ),
                GhostButton(
                  label: 'Login',
                  large: true,
                  onPressed: onSecondary,
                ),
              ],
            )
            .animate()
            .fadeIn(duration: 600.ms, delay: 360.ms)
            .slideY(begin: 0.2, end: 0, duration: 600.ms, delay: 360.ms),
        const SizedBox(height: AppSpacing.xl),
        Wrap(
          spacing: AppSpacing.lg,
          runSpacing: AppSpacing.sm,
          alignment: center ? WrapAlignment.center : WrapAlignment.start,
          children: const [
            _TrustItem('No credit card'),
            _TrustItem('7-day trial on Starter'),
            _TrustItem('Made for India'),
          ],
        ).animate().fadeIn(duration: 600.ms, delay: 480.ms),
      ],
    );
  }
}

class _TrustItem extends StatelessWidget {
  const _TrustItem(this.label);
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(
          Icons.check_circle_rounded,
          size: 15,
          color: LandingStyle.glowTeal,
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: const TextStyle(color: LandingStyle.textMuted, fontSize: 13),
        ),
      ],
    );
  }
}

/// The floating glass dashboard preview (see [ProductPreview]). A Lottie accent
/// is layered on only when [LandingStyle.heroLottieUrl] is set.
class _HeroVisual extends StatelessWidget {
  const _HeroVisual();

  @override
  Widget build(BuildContext context) {
    if (LandingStyle.heroLottieUrl.isEmpty) {
      return const ProductPreview();
    }
    return Stack(
      clipBehavior: Clip.none,
      children: [
        const ProductPreview(),
        Positioned(
          bottom: -28,
          left: -24,
          child: SizedBox(
            width: 120,
            height: 120,
            child: Lottie.network(
              LandingStyle.heroLottieUrl,
              errorBuilder: (_, _, _) => const SizedBox.shrink(),
            ),
          ),
        ),
      ],
    );
  }
}
