import 'package:flutter/material.dart';

import '../widgets/app_chip.dart';
import 'theme.dart';

/// Canonical correction `final_status` → colour + label + icon. The SINGLE source for the
/// history-page badges AND the admin-queue chips, so the wording is identical everywhere
/// (mirrors the `AttendanceStatusStyle.of` pattern). Only the 5 REACHABLE states are
/// modelled — `company_approved` was dropped Day 58 (company-approve writes `applied`
/// directly). An unknown value falls through to a neutral "Processing…" pill — never a
/// blank "—" or a crash. Labels are FROZEN per decisions/correction-flow.md.
///
/// [variant] is the shared-[AppChip] mapping so every
/// correction surface renders the SAME centralized pill; [color] still drives the card's
/// top accent stripe.
class CorrectionStatusStyle {
  const CorrectionStatusStyle(this.color, this.label, this.icon, this.variant);

  final Color color;
  final String label;
  final IconData icon;
  final AppChipVariant variant;

  static CorrectionStatusStyle of(String? status) {
    switch (status) {
      case 'pending':
        return const CorrectionStatusStyle(
          AppColors.warning,
          'Pending review',
          Icons.hourglass_top_rounded,
          AppChipVariant.warning,
        );
      case 'branch_approved':
        return const CorrectionStatusStyle(
          AppColors.primary,
          'Approved by branch — awaiting company',
          Icons.done_rounded,
          AppChipVariant.info,
        );
      case 'applied':
        return const CorrectionStatusStyle(
          AppColors.success,
          'Approved & applied',
          Icons.check_circle_rounded,
          AppChipVariant.success,
        );
      case 'branch_rejected':
        return const CorrectionStatusStyle(
          AppColors.error,
          'Rejected (branch)',
          Icons.cancel_rounded,
          AppChipVariant.danger,
        );
      case 'company_rejected':
        return const CorrectionStatusStyle(
          AppColors.error,
          'Rejected (company)',
          Icons.cancel_rounded,
          AppChipVariant.danger,
        );
      default:
        return const CorrectionStatusStyle(
          AppColors.secondaryText,
          'Processing…',
          Icons.sync_rounded,
          AppChipVariant.neutral,
        );
    }
  }
}
