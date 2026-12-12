import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';

import '../../core/nav_source.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../widgets/attendance_ui.dart';
import 'app_shell.dart';

/// The page header block — the Reports title — that carries the page-level
/// body gutter (`context.workforceHeaderPadding`). Tests read the inset through
/// this key and measure the block's rendered rectangle through it too.
const Key reportsHeaderKey = ValueKey<String>('reports-header');

/// Everything under that header — both card sections — at the SAME gutter
/// (`context.workforceBodyPadding`). The header already spent the body's top
/// pad and the section gap below itself, so this block opens flush at 0 and
/// spends only the bottom pad.
const Key reportsBodyKey = ValueKey<String>('reports-body');

/// ReportsPage (HRMS Phase-4 · Day 6) — the discoverable **Reports** landing under the
/// People hub: a card grid of every named HR report (R18 — ONE landing so 6+ report
/// surfaces never scatter). Each card opens a filtered report page with the standard list
/// anatomy (FilterToolbar + date range + Download).
///
/// The muster/attendance register lives here too (it is the original report); the rest are
/// the Day-6 additions — Daily Punch, Working Hours, Leave Taken, the Correction report
/// (C1, grouped by reason category) and the OT-hours report (C2, cost column gated until the
/// Day-9 OT payout ships). Navigation uses [GoRouter.go] to `/app/reports/<surface>` (and
/// `/app/attendance/register` for the existing muster) — the Nav agent wires the routes.
///
/// Page gutter: the shared W4/W5/W6 body contract (`D-401`) —
/// [ResponsiveContext.workforceHeaderPadding] on the header block and
/// [ResponsiveContext.workforceBodyPadding] on everything under it. Figma
/// Insight › Reports Desktop `105:234` / DARK `107:3565`, Tablet `107:1351`,
/// Mobile `107:2612` / DARK `107:4286`: 28 across and 24 down at gap 16 on
/// tablet+desktop, 16/16 at gap 12 on mobile. Banded by `anvBandFor` (edges 600
/// and 1024), NOT by `Responsive` (edge 900): the page used to inherit
/// [AttendanceContent]'s app-wide compact-vs-wide default, so a 700px window
/// took a phone's inset and a 1000px window a desktop's — both wrong against a
/// contract that asks for 28 at each. (The superseded expression is deliberately
/// not spelled out here: a source-text guard grepping for a forbidden token
/// matches the comment explaining its absence just as happily as real code.)
/// [AttendanceContent] keeps the centred max-width cap; its horizontal inset is
/// handed over so the two keyed blocks own the single banded gutter, and the
/// scroll view's own vertical pad moves onto those blocks as well.
class ReportsPage extends StatelessWidget {
  const ReportsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return AppShell(activeNav: 'reports', child: _body(context));
  }

  Widget _body(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      // The page's own vertical pad now lives on the two keyed blocks below
      // (`D-401`), so the scroll view itself carries none.
      padding: EdgeInsets.zero,
      children: [
        AttendanceContent(
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: reportsHeaderKey,
                padding: context.workforceHeaderPadding,
                child: const AttendancePageHeader(
                  icon: Icons.assessment_rounded,
                  title: 'Reports',
                ),
              ),
              Padding(
                key: reportsBodyKey,
                padding: context.workforceBodyPadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const AttendanceSectionLabel('Attendance'),
                    const SizedBox(height: AppSpacing.sm),
                    AttendanceResponsiveRow(
                      children: [
                        _card(
                          context,
                          icon: Icons.grid_on_rounded,
                          title: 'Attendance register',
                          subtitle: 'The all-team muster matrix',
                          route: '/app/attendance/register',
                          accent: AppColors.primary,
                        ),
                        _card(
                          context,
                          icon: Icons.fingerprint_rounded,
                          title: 'Daily punch',
                          subtitle: 'First in / last out per day',
                          route: '/app/reports/daily-punch',
                          accent: AppColors.secondary,
                        ),
                        _card(
                          context,
                          icon: Icons.timelapse_rounded,
                          title: 'Working hours',
                          subtitle: 'Worked + OT hours per employee',
                          route: '/app/reports/working-hours',
                          accent: AppColors.success,
                        ),
                      ],
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    const AttendanceSectionLabel('Leave & corrections'),
                    const SizedBox(height: AppSpacing.sm),
                    AttendanceResponsiveRow(
                      children: [
                        _card(
                          context,
                          icon: Icons.beach_access_rounded,
                          title: 'Leave taken',
                          subtitle: 'Approved leave by type',
                          route: '/app/reports/leave-taken',
                          accent: AppColors.secondary,
                        ),
                        _card(
                          context,
                          icon: Icons.rule_rounded,
                          title: 'Corrections',
                          subtitle: 'Why corrections happen + outcomes',
                          route: '/app/reports/corrections',
                          accent: AppColors.warning,
                        ),
                        _card(
                          context,
                          icon: Icons.more_time_rounded,
                          title: 'Overtime hours',
                          subtitle: 'OT hours per employee',
                          route: '/app/reports/overtime',
                          accent: AppColors.primary,
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _card(
    BuildContext context, {
    required IconData icon,
    required String title,
    required String subtitle,
    required String route,
    required Color accent,
  }) => AttendanceActionCard(
    icon: icon,
    title: title,
    subtitle: subtitle,
    accent: accent,
    // Hub card → push with a validated source so the destination renders the
    // shared in-body back icon and Back returns to this exact hub (§4.7).
    onTap: () => context.push(withNavSource(route, 'reports')),
  );
}
