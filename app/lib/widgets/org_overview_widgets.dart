import 'package:flutter/material.dart';

import '../core/attendance_status.dart';
import '../core/theme.dart';
import '../models/hr_overview.dart';
import 'attendance_ui.dart';
import 'empty_state.dart';
import 'stat_grid.dart';

class OrgOverviewKpiGrid extends StatelessWidget {
  const OrgOverviewKpiGrid({super.key, required this.overview});

  final HrOverview overview;

  @override
  Widget build(BuildContext context) {
    return StatGrid(
      spacing: AppSpacing.md,
      desktopCols: 4,
      children: [
        AttendanceStatCard(
          label: 'Employees',
          value: '${overview.headcount}',
          color: AppColors.primary,
          icon: Icons.groups_rounded,
        ),
        AttendanceStatCard(
          label: 'Present',
          value: '${overview.present}',
          color: AppColors.success,
          icon: Icons.login_rounded,
        ),
        AttendanceStatCard(
          label: 'On leave',
          value: '${overview.onLeave}',
          color: AttendanceStatusStyle.of('on_leave').color,
          icon: Icons.beach_access_outlined,
        ),
        AttendanceStatCard(
          label: 'Not yet in',
          value: '${overview.liveNotYet}',
          color: AppColors.warning,
          icon: Icons.schedule_rounded,
        ),
      ],
    );
  }
}

class OrgOverviewEmptyState extends StatelessWidget {
  const OrgOverviewEmptyState({super.key});

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
      children: const [
        SizedBox(height: 40),
        EmptyState(
          title: 'No employees yet',
          message:
              'Add employees and branches to see your organisation overview '
              'and today\'s attendance here.',
        ),
      ],
    );
  }
}
