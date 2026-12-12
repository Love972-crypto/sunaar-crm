import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'liquid_glass.dart';

/// The brand colour for a lifecycle stage. Shared so the inbox, detail page and
/// pipeline all colour a stage identically. Use this for dots / borders / fills.
/// Pass [context] so the neutral (unknown-stage) fallback tracks the theme.
Color stageColor(String stage, [BuildContext? context]) => switch (stage) {
  'lead' => AppColors.primary,
  'opportunity' => AppColors.tertiary,
  'customer' => AppColors.secondary,
  'won' => AppColors.success,
  'lost' => AppColors.error,
  _ => (context?.colors ?? AppPalette.light).textSecondary,
};

/// A dark, WCAG-AA-safe "ink" per stage — use this for TEXT on a light tint of
/// [stageColor] (the bright hue itself fails contrast on a 12–16% tint).
/// Pass [context] so the neutral (unknown-stage) fallback tracks the theme.
Color stageInk(String stage, [BuildContext? context]) => switch (stage) {
  'lead' => AppColors.primary, // #4B39EF — already AA on a light tint
  'opportunity' => const Color(0xFFB5531F),
  'customer' => AppColors.secondaryInk, // dark teal
  'won' => const Color(0xFF136E40),
  'lost' => const Color(0xFFB01E30),
  _ => (context?.colors ?? AppPalette.light).textSecondary,
};

/// An accessible, dimensional stage pill: tinted fill + 1px tinted border +
/// soft shadow + a leading status dot. One implementation, used everywhere a
/// lifecycle stage is shown.
class StageChip extends StatelessWidget {
  const StageChip(this.stage, {super.key});

  final String stage;

  @override
  Widget build(BuildContext context) {
    final color = stageColor(stage, context);
    final ink = stageInk(stage, context);
    final label = stage.isEmpty
        ? 'Lead'
        : stage[0].toUpperCase() + stage.substring(1);
    return LiquidGlassPill(
      label: label,
      accent: color,
      ink: ink,
      selected: true,
      height: 28,
      horizontalPadding: 10,
      fontSize: 12,
    );
  }
}
