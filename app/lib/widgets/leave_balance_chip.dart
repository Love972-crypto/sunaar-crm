import 'package:flutter/material.dart';

import '../models/leave_balance.dart';
import 'app_chip.dart';

/// The canonical leave-balance pill (was byte-identical private methods in user_detail_page +
/// leave_history_page). The info variant carries the primary-indigo balance pill with the leave
/// glyph so it never relies on colour alone (§5.4). Label rules:
///   • unpaid type            → "no limit" (LWP never counts down — it docks pay, not a quota)
///   • earned type, nothing yet → "earns 1 per N present days" (not a misleading "0 left")
///   • monthly type, nothing yet → "accrues monthly"
///   • otherwise              → "X left"
class LeaveBalanceChip extends StatelessWidget {
  const LeaveBalanceChip({super.key, required this.balance});

  final LeaveBalance balance;

  static String _amount(double n) =>
      n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(1);

  static String labelFor(LeaveBalance b) {
    if (!b.isPaid) return 'no limit';
    if (b.isEarned && b.available <= 0) {
      final n = b.accrualEveryNPresentDays;
      return n != null ? 'earns 1 per $n present days' : 'earned by attendance';
    }
    if (b.isMonthly && b.available <= 0) return 'accrues monthly';
    return '${_amount(b.available)} left';
  }

  @override
  Widget build(BuildContext context) {
    return AppChip(
      label: '${balance.name}: ${labelFor(balance)}',
      variant: AppChipVariant.info,
      icon: Icons.event_available_rounded,
    );
  }
}
