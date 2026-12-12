import 'package:flutter/material.dart';

import '../../../core/theme.dart';
import '../landing_style.dart';
import '../landing_widgets.dart';

/// The closing call-to-action band: a glowing panel that nudges visitors to
/// sign up.
class CtaSection extends StatelessWidget {
  const CtaSection({
    super.key,
    required this.onPrimary,
    required this.onSecondary,
  });

  final VoidCallback onPrimary;
  final VoidCallback onSecondary;

  @override
  Widget build(BuildContext context) {
    final isMobile = Breakpoints.isMobile(context);
    return SectionShell(
      vertical: 64,
      child: Reveal(
        child: Container(
          width: double.infinity,
          padding: EdgeInsets.symmetric(
            horizontal: AppSpacing.xl,
            vertical: isMobile ? AppSpacing.xxl : 56,
          ),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [
                LandingStyle.glowViolet.withValues(alpha: 0.35),
                LandingStyle.glowTeal.withValues(alpha: 0.16),
              ],
            ),
            borderRadius: BorderRadius.circular(28),
            border: Border.all(
              color: LandingStyle.glowPurple.withValues(alpha: 0.45),
            ),
            boxShadow: [
              BoxShadow(
                color: LandingStyle.glowViolet.withValues(alpha: 0.30),
                blurRadius: 60,
                offset: const Offset(0, 24),
              ),
            ],
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Ready to grow with Anvatrix?',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: LandingStyle.textPrimary,
                  fontSize: isMobile ? 28 : 38,
                  height: 1.15,
                  fontWeight: FontWeight.w800,
                  letterSpacing: -0.8,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 520),
                child: const Text(
                  'Start your free workspace in minutes — no credit card '
                  'needed. Your team will thank you.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: LandingStyle.textSecondary,
                    fontSize: 16,
                    height: 1.6,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xl),
              Wrap(
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.md,
                alignment: WrapAlignment.center,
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
              ),
            ],
          ),
        ),
      ),
    );
  }
}
