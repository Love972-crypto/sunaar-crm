import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

/// The monthly payroll cycle as a 6-step progress guide (hrms.md §0.6/§0.9):
/// Scope → Attendance → Calculate → Review → Finalize → Pay.
///
/// Purely a VISUAL guide — it reflects the run's live state and never gates an
/// action (the action bar still owns Recompute / Finalize / Pay). Wide screens
/// show the full connected stepper; compact shows a "Step N of 6" progress bar.
class PayrollCycleStepper extends StatelessWidget {
  const PayrollCycleStepper({
    super.key,
    required this.currentStep,
    this.allComplete = false,
  });

  /// 1-based active step (1 = Scope … 6 = Pay).
  final int currentStep;

  /// True once the run is PAID — every step reads complete.
  final bool allComplete;

  // 'Approve' (not 'Finalize') is deliberate: it matches hrms.md §0.6's
  // "Approve & finalize" step AND avoids colliding with the Finalize action button.
  static const _labels = <String>[
    'Scope',
    'Attendance',
    'Calculate',
    'Review',
    'Approve',
    'Pay',
  ];

  bool _done(int i) => allComplete || (i + 1) < currentStep;
  bool _active(int i) => !allComplete && (i + 1) == currentStep;

  @override
  Widget build(BuildContext context) {
    return HrmsClaySurface(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.md,
      ),
      radius: AppRadius.md,
      compact: true,
      child: LayoutBuilder(
        builder: (context, c) =>
            c.maxWidth >= 640 ? _wide(context) : _compact(context),
      ),
    );
  }

  Widget _wide(BuildContext context) {
    final colors = context.colors;
    final children = <Widget>[];
    for (var i = 0; i < _labels.length; i++) {
      children.add(_node(context, i));
      if (i < _labels.length - 1) {
        children.add(
          Expanded(
            child: Container(
              height: 2,
              margin: const EdgeInsets.only(bottom: 20),
              color: _done(i) ? AppColors.primary : colors.softBorder,
            ),
          ),
        );
      }
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _node(BuildContext context, int i) {
    final colors = context.colors;
    final done = _done(i);
    final active = _active(i);
    final filled = done || active;
    return SizedBox(
      width: 74,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: filled ? AppColors.primary : colors.surface,
              shape: BoxShape.circle,
              border: Border.all(
                color: filled ? AppColors.primary : colors.softBorder,
                width: 1.5,
              ),
            ),
            child: done
                ? const Icon(Icons.check_rounded, size: 16, color: Colors.white)
                : Text(
                    '${i + 1}',
                    style: TextStyle(
                      color: active ? Colors.white : colors.textTertiary,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
          ),
          const SizedBox(height: 6),
          Text(
            _labels[i],
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: active ? AppColors.primary : colors.textSecondary,
              fontSize: 11,
              fontWeight: active ? FontWeight.w800 : FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _compact(BuildContext context) {
    final colors = context.colors;
    final stepName = allComplete
        ? 'Complete'
        : _labels[(currentStep - 1).clamp(0, _labels.length - 1)];
    final shown = allComplete ? _labels.length : currentStep;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          allComplete
              ? 'Payroll cycle complete'
              : 'Step $currentStep of ${_labels.length} · $stepName',
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 8),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: LinearProgressIndicator(
            value: shown / _labels.length,
            minHeight: 6,
            backgroundColor: colors.softBorder,
            valueColor: const AlwaysStoppedAnimation<Color>(AppColors.primary),
          ),
        ),
      ],
    );
  }
}
