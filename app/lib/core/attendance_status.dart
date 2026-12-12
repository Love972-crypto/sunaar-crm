import 'package:flutter/material.dart';

import 'theme.dart';

/// Canonical attendance status → colour + label + icon. The SINGLE source for the calendar
/// dots, the summary card, the day-detail sheet, and roster-derived reports — so colours are never
/// hand-rolled per page. Covers the 8 backend CHECK statuses + the 3 roster-derived states.
class AttendanceStatusStyle {
  const AttendanceStatusStyle(this.color, this.label, this.icon);
  final Color color;
  final String label;
  final IconData icon;

  static const _orange = Color(
    0xFFE07A1F,
  ); // late_fined — a distinct "money" signal
  static const _violet = Color(0xFF8E7BEF);
  // paid_leave (muster PL) — an emerald distinct from BOTH 'present' (success green) and
  // 'leave'/LWP (secondary teal), so a paid-leave day never blurs into either on the muster.
  static const _paidLeaveGreen = Color(0xFF0E9F6E);

  static AttendanceStatusStyle of(String? status) {
    switch (status) {
      case 'present':
        return const AttendanceStatusStyle(
          AppColors.success,
          'Present',
          Icons.check_circle_rounded,
        );
      case 'late':
        return const AttendanceStatusStyle(
          AppColors.warning,
          'Late',
          Icons.schedule_rounded,
        );
      case 'late_fined':
        return const AttendanceStatusStyle(
          _orange,
          'Late (fined)',
          Icons.currency_rupee_rounded,
        );
      case 'half_day':
        return const AttendanceStatusStyle(
          AppColors.primary,
          'Half day',
          Icons.hourglass_bottom_rounded,
        );
      case 'absent':
        return const AttendanceStatusStyle(
          AppColors.error,
          'Absent',
          Icons.cancel_rounded,
        );
      case 'missing_punch_out':
        // Forgot punch-out: unpaid like absent, but a distinct amber "needs attention / fixable"
        // signal (correctable) — never the fake 12 AM punch-out or a flat red absent.
        return const AttendanceStatusStyle(
          AppColors.warning,
          'Missing punch-out',
          Icons.timer_off_rounded,
        );
      case 'leave':
        return const AttendanceStatusStyle(
          AppColors.secondary,
          'On leave',
          Icons.beach_access_rounded,
        );
      case 'paid_leave':
        return const AttendanceStatusStyle(
          _paidLeaveGreen,
          'Paid leave',
          Icons.event_available_rounded,
        );
      case 'holiday':
        return const AttendanceStatusStyle(
          _violet,
          'Holiday',
          Icons.celebration_rounded,
        );
      case 'weekly_off':
        return const AttendanceStatusStyle(
          AppColors.secondaryText,
          'Weekly off',
          Icons.weekend_rounded,
        );
      // roster-derived attendance states
      case 'punched_in':
        return const AttendanceStatusStyle(
          AppColors.success,
          'Punched in',
          Icons.login_rounded,
        );
      case 'on_break':
        return const AttendanceStatusStyle(
          AppColors.warning,
          'On break',
          Icons.local_cafe_rounded,
        );
      case 'punched_out':
        return const AttendanceStatusStyle(
          AppColors.secondaryText,
          'Punched out',
          Icons.logout_rounded,
        );
      case 'not_yet':
        return const AttendanceStatusStyle(
          AppColors.warning,
          'Not punched in',
          Icons.schedule_rounded,
        );
      case 'on_leave':
        return const AttendanceStatusStyle(
          AppColors.secondary,
          'On leave',
          Icons.beach_access_rounded,
        );
      case 'on_holiday':
        return const AttendanceStatusStyle(
          _violet,
          'Holiday',
          Icons.celebration_rounded,
        );
      default:
        return const AttendanceStatusStyle(
          AppColors.secondaryText,
          '—',
          Icons.help_outline_rounded,
        );
    }
  }
}
