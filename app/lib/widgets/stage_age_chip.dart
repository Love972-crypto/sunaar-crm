import 'package:flutter/material.dart';

import 'liquid_glass.dart';

/// A small pill showing how long a lead has dwelled in its CURRENT pipeline stage
/// (Day-19 stage-aging). A fast visual cue for stale leads, colour-coded by the
/// blueprint thresholds: green < 1 day, amber 1–3 days, red > 3 days.
///
/// Renders NOTHING when [enteredAt] is null — e.g. a legacy row, or before the
/// backend's `stage_entered_at` reaches the list response — so it degrades cleanly
/// (no "—" / no empty gap; the caller gates the surrounding spacing on non-null).
class StageAgeChip extends StatelessWidget {
  const StageAgeChip(this.enteredAt, {super.key});

  final DateTime? enteredAt;

  @override
  Widget build(BuildContext context) {
    if (enteredAt == null) return const SizedBox.shrink();
    final days = _daysInStage(enteredAt!);
    final (label, color) = _ageStyle(days);
    return LiquidGlassPill(
      label: label,
      accent: color,
      ink: color,
      height: 26,
      horizontalPadding: 8,
      fontSize: 11,
      leading: Icon(Icons.schedule_rounded, size: 12, color: color),
    );
  }
}

/// Whole days since [enteredAt] (compared in LOCAL time), floored; never negative
/// (a clock-skewed future timestamp reads as 0 = "Today", not "-1d").
int _daysInStage(DateTime enteredAt) {
  final d = DateTime.now().difference(enteredAt.toLocal());
  return d.isNegative ? 0 : d.inDays;
}

/// (label, colour) for a dwell of [days]. Dark, legible shades over a 12%-alpha
/// tint of the same colour. Thresholds (blueprint §7.5 Day-19): green < 1 day,
/// amber 1–3 days, red > 3 days.
(String, Color) _ageStyle(int days) {
  if (days < 1) return ('Today', const Color(0xFF0E7A6E)); // green/teal
  final label = '${days}d in stage';
  if (days <= 3) return (label, const Color(0xFFB45309)); // amber
  return (label, const Color(0xFFB91C1C)); // red — stale, needs attention
}
