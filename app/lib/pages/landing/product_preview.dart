import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';

import '../../core/theme.dart';
import 'landing_style.dart';

/// A floating glass "product preview" dashboard — pipeline stats, a mini chart
/// and AI-scored lead rows — purely Flutter-rendered so it never breaks.
///
/// It carries gentle continuous motion (a pulsing live dot, breathing chart
/// bars, a bobbing "AI scored" badge) plus a one-shot entrance. Shared by the
/// marketing hero and the auth screens so both halves of the product feel like
/// one continuous, premium experience.
class ProductPreview extends StatelessWidget {
  const ProductPreview({super.key});

  @override
  Widget build(BuildContext context) {
    return Stack(
          clipBehavior: Clip.none,
          children: [
            _dashboardCard(),
            Positioned(top: -18, right: 0, child: _floatingBadge()),
          ],
        )
        .animate()
        .fadeIn(duration: 700.ms, delay: 200.ms)
        .slideY(begin: 0.12, end: 0, duration: 700.ms, delay: 200.ms);
  }

  Widget _dashboardCard() {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.xl),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            Colors.white.withValues(alpha: 0.09),
            Colors.white.withValues(alpha: 0.02),
          ],
        ),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: LandingStyle.glassBorder),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.55),
            blurRadius: 48,
            offset: const Offset(0, 28),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Text(
                'Pipeline',
                style: TextStyle(
                  color: LandingStyle.textPrimary,
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _liveDot(),
              const Spacer(),
              const Text(
                'This month',
                style: TextStyle(color: LandingStyle.textMuted, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: _statTile('Leads', '1,248', LandingStyle.glowPurple),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: _statTile('Won', '₹42.6L', LandingStyle.glowTeal),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(child: _statTile('Win rate', '32%', AppColors.tertiary)),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _miniChart(),
          const SizedBox(height: AppSpacing.lg),
          _leadRow(
            initials: 'VP',
            name: 'Vipin Panchal',
            subtitle: '3 BHK • Whitefield',
            score: '92',
            gradient: LandingStyle.brandGradient,
          ),
          const SizedBox(height: AppSpacing.sm),
          _leadRow(
            initials: 'AB',
            name: 'Anu Bawa',
            subtitle: '2 BHK • Koramangala',
            score: '87',
            gradient: const LinearGradient(
              colors: [AppColors.tertiary, LandingStyle.glowPurple],
            ),
          ),
        ],
      ),
    );
  }

  Widget _statTile(String label, String value, Color accent) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.04),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: LandingStyle.glassBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: const TextStyle(
              color: LandingStyle.textMuted,
              fontSize: 11,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              color: LandingStyle.textPrimary,
              fontSize: 18,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 6),
          Container(
            height: 3,
            width: double.infinity,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.65),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
  }

  Widget _miniChart() {
    const heights = [0.4, 0.62, 0.5, 0.82, 0.58, 0.95, 0.72];
    return Container(
      height: 120,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: LandingStyle.glassBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (var i = 0; i < heights.length; i++)
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 3),
                child: Align(
                  alignment: Alignment.bottomCenter,
                  child: FractionallySizedBox(
                    heightFactor: heights[i],
                    alignment: Alignment.bottomCenter,
                    child:
                        Container(
                              decoration: BoxDecoration(
                                gradient: const LinearGradient(
                                  begin: Alignment.bottomCenter,
                                  end: Alignment.topCenter,
                                  colors: [
                                    LandingStyle.glowViolet,
                                    LandingStyle.glowPurple,
                                  ],
                                ),
                                borderRadius: BorderRadius.circular(4),
                              ),
                            )
                            .animate(onPlay: (c) => c.repeat(reverse: true))
                            .fade(
                              begin: 0.65,
                              end: 1.0,
                              duration: (1400 + i * 180).ms,
                            ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _leadRow({
    required String initials,
    required String name,
    required String subtitle,
    required String score,
    required Gradient gradient,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.03),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: LandingStyle.glassBorder),
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              gradient: gradient,
            ),
            child: Text(
              initials,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: LandingStyle.textPrimary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                  ),
                ),
                Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: LandingStyle.textMuted,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _scoreChip(score),
        ],
      ),
    );
  }

  Widget _scoreChip(String value) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: LandingStyle.glowTeal.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: LandingStyle.glowTeal.withValues(alpha: 0.4)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(
            Icons.auto_awesome,
            size: 12,
            color: LandingStyle.glowTeal,
          ),
          const SizedBox(width: 4),
          Text(
            'AI $value',
            style: const TextStyle(
              color: LandingStyle.glowTeal,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _liveDot() {
    return Container(
          width: 8,
          height: 8,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: AppColors.success,
          ),
        )
        .animate(onPlay: (c) => c.repeat(reverse: true))
        .fade(begin: 0.4, end: 1, duration: 900.ms)
        .scale(
          begin: const Offset(0.8, 0.8),
          end: const Offset(1.25, 1.25),
          duration: 900.ms,
        );
  }

  Widget _floatingBadge() {
    return Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.md,
            vertical: AppSpacing.sm,
          ),
          decoration: BoxDecoration(
            color: LandingStyle.surface,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: LandingStyle.glassBorder),
            boxShadow: [
              BoxShadow(
                color: LandingStyle.glowPurple.withValues(alpha: 0.4),
                blurRadius: 24,
              ),
            ],
          ),
          child: const Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.auto_awesome,
                size: 14,
                color: LandingStyle.glowPurple,
              ),
              SizedBox(width: AppSpacing.sm),
              Text(
                'AI scored this lead',
                style: TextStyle(
                  color: LandingStyle.textPrimary,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        )
        .animate(onPlay: (c) => c.repeat(reverse: true))
        .moveY(begin: -6, end: 6, duration: 2600.ms, curve: Curves.easeInOut);
  }
}
