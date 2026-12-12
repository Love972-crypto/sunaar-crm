import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../pages/landing/landing_style.dart';

/// Numbered progress indicator shared by multi-step flows.
///
/// [dark] flips the colours for the dark "premium glow" auth surface (signup
/// wizard); default `false` keeps the light app look everywhere else.
class StepIndicator extends StatelessWidget {
  const StepIndicator({
    super.key,
    required this.step,
    required this.labels,
    this.dark = false,
  });

  final int step;
  final List<String> labels;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.xs,
      ),
      child: Column(
        children: [
          Row(
            children: [
              for (var i = 0; i < labels.length; i++) ...[
                _dot(i, colors),
                if (i < labels.length - 1) Expanded(child: _connector(i, colors)),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Step ${step + 1} of ${labels.length} - ${labels[step]}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontWeight: FontWeight.w800,
              fontSize: 13,
              color: dark ? LandingStyle.textPrimary : colors.textPrimary,
              letterSpacing: 0,
            ),
          ),
        ],
      ),
    );
  }

  Widget _dot(int i, AppPalette colors) {
    final done = i < step;
    final current = i == step;
    final active = done || current;
    return AnimatedContainer(
      duration: AppDuration.menuOpen,
      width: 30,
      height: 30,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: active ? (dark ? LandingStyle.brandGradient : AppGradients.action) : null,
        color: active
            ? null
            : (dark ? Colors.white.withValues(alpha: 0.04) : colors.surface),
        border: Border.all(
          color: active
              ? Colors.transparent
              : (dark ? LandingStyle.glassBorder : colors.border),
          width: 1.5,
        ),
        boxShadow: current ? AppShadow.glow : null,
      ),
      alignment: Alignment.center,
      child: done
          ? const Icon(Icons.check_rounded, size: 17, color: Colors.white)
          : Text(
              '${i + 1}',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w800,
                color: current
                    ? Colors.white
                    : (dark ? LandingStyle.textMuted : colors.textSecondary),
              ),
            ),
    );
  }

  Widget _connector(int i, AppPalette colors) {
    final filled = i < step;
    return AnimatedContainer(
      duration: AppDuration.menuOpen,
      height: 3,
      margin: const EdgeInsets.symmetric(horizontal: 5),
      decoration: BoxDecoration(
        gradient: filled ? (dark ? LandingStyle.brandGradient : AppGradients.action) : null,
        color: filled ? null : (dark ? LandingStyle.glassBorder : colors.border),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
    );
  }
}
