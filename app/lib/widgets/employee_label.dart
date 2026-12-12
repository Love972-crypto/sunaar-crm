import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// A compact, code-flavoured chip that renders an employee / agent code
/// (e.g. `EMP-0421`).
///
/// Use it EVERYWHERE an employee appears — user list rows, detail headers,
/// attendance & leave queues, call-report agent breakdowns — so a manager can
/// always identify the person by their stable code, not just a name (names
/// repeat; codes don't). Renders `SizedBox.shrink()` when [code] is null/blank,
/// so it's safe to drop in unconditionally next to a name.
class EmployeeCodeChip extends StatelessWidget {
  const EmployeeCodeChip(this.code, {super.key, this.dense = false});

  final String? code;

  /// Tighter padding/size for crowded rows (queue cards, dense tables).
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final c = code?.trim() ?? '';
    if (c.isEmpty) return const SizedBox.shrink();
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final fill = clayEnabled
        ? clay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: 0.08);
    final ink = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: fill)
        : AppColors.primary;
    // A single-child Text pill (no internal flex) — a code is short, so an icon
    // would only add width and a flex that can overflow in crowded chip rows.
    // The code is rendered as-is — an employee code is an identifier and is NEVER
    // '#'-prefixed.
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: dense ? 7 : AppSpacing.sm,
        vertical: dense ? 2 : 3,
      ),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(
          color: clayEnabled
              ? clay.semanticBorder(AppColors.primary)
              : AppColors.primary.withValues(alpha: 0.22),
        ),
      ),
      child: Text(
        c,
        maxLines: 1,
        softWrap: false,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: ink,
          fontSize: dense ? 10.5 : 11.5,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );
  }
}
