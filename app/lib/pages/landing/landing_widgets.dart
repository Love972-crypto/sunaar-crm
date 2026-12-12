import 'package:flutter/material.dart';

import '../../core/theme.dart';
import '../../widgets/brand_logo.dart';
import 'landing_style.dart';

/// A soft radial "glow orb" for the dark auth / landing background — placed behind
/// the content in a Stack. Shared by [AuthShell] and the signup wizard.
Widget buildAmbientOrb(Color color, double size) => IgnorePointer(
  child: Container(
    width: size,
    height: size,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      gradient: RadialGradient(
        colors: [color.withValues(alpha: 0.22), color.withValues(alpha: 0.0)],
      ),
    ),
  ),
);

/// The primary call-to-action: a gradient-filled, glowing button. Used in the
/// nav, hero, pricing and CTA band.
class BrandButton extends StatelessWidget {
  const BrandButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.large = false,
    this.expand = false,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final bool large;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Ink(
          decoration: BoxDecoration(
            gradient: LandingStyle.brandGradient,
            borderRadius: BorderRadius.circular(AppRadius.md),
            boxShadow: [
              BoxShadow(
                color: LandingStyle.glowViolet.withValues(alpha: 0.45),
                blurRadius: 26,
                offset: const Offset(0, 10),
              ),
            ],
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: large ? AppSpacing.xl : AppSpacing.lg,
              vertical: large ? AppSpacing.lg : AppSpacing.md,
            ),
            child: Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: large ? 16 : 15,
                  ),
                ),
                if (icon != null) ...[
                  const SizedBox(width: AppSpacing.sm),
                  Icon(icon, color: Colors.white, size: large ? 20 : 18),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// A subtle, glassy secondary button for dark backgrounds.
class GhostButton extends StatelessWidget {
  const GhostButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
    this.large = false,
    this.expand = false,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final bool large;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onPressed,
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Ink(
          decoration: BoxDecoration(
            color: Colors.white.withValues(alpha: 0.05),
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: LandingStyle.glassBorder),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: large ? AppSpacing.xl : AppSpacing.lg,
              vertical: large ? AppSpacing.lg : AppSpacing.md,
            ),
            child: Row(
              mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (icon != null) ...[
                  Icon(
                    icon,
                    color: LandingStyle.textPrimary,
                    size: large ? 20 : 18,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                ],
                Text(
                  label,
                  style: TextStyle(
                    color: LandingStyle.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: large ? 16 : 15,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The Anvatrix wordmark + glowing "A" tile.
class LandingLogo extends StatelessWidget {
  const LandingLogo({super.key, this.onTap, this.compact = false});

  final VoidCallback? onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    // The real brand mark, keeping the landing page's violet glow behind it.
    final mark = Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(AppRadius.md),
        boxShadow: [
          BoxShadow(
            color: LandingStyle.glowViolet.withValues(alpha: 0.5),
            blurRadius: 18,
          ),
        ],
      ),
      child: const BrandLogo(size: 36, radius: AppRadius.md),
    );

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xs),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            mark,
            if (!compact) ...[
              const SizedBox(width: AppSpacing.md),
              const Text(
                'Anvatrix',
                style: TextStyle(
                  color: LandingStyle.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 18,
                  letterSpacing: 0.2,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// A centered section heading: small eyebrow pill, a two-tone title (the white
/// [title] followed by a gradient [titleAccent]) and an optional [subtitle].
class SectionHeading extends StatelessWidget {
  const SectionHeading({
    super.key,
    required this.eyebrow,
    required this.title,
    this.titleAccent,
    this.subtitle,
    this.eyebrowIcon,
  });

  final String eyebrow;
  final String title;
  final String? titleAccent;
  final String? subtitle;
  final IconData? eyebrowIcon;

  @override
  Widget build(BuildContext context) {
    final isMobile = Breakpoints.isMobile(context);
    final titleSize = isMobile ? 30.0 : 42.0;
    final titleStyle = TextStyle(
      color: LandingStyle.textPrimary,
      fontSize: titleSize,
      height: 1.15,
      fontWeight: FontWeight.w800,
      letterSpacing: -0.8,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        EyebrowChip(eyebrow, icon: eyebrowIcon),
        const SizedBox(height: AppSpacing.lg),
        Text(title, textAlign: TextAlign.center, style: titleStyle),
        if (titleAccent != null)
          GradientText(
            titleAccent!,
            textAlign: TextAlign.center,
            style: titleStyle,
          ),
        if (subtitle != null) ...[
          const SizedBox(height: AppSpacing.md),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Text(
              subtitle!,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: LandingStyle.textSecondary,
                fontSize: 16.5,
                height: 1.6,
              ),
            ),
          ),
        ],
      ],
    );
  }
}
