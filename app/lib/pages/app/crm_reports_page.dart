import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/nav_source.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../state/app_state.dart';
import '../../widgets/attendance_ui.dart';
import 'app_shell.dart';

/// The hub's scroll view. It spends NOTHING of its own: the two keyed blocks
/// below own every page-level inset, horizontal and vertical. Keyed so a test
/// can measure the contract's top pad from the viewport rather than from shell
/// chrome (the connectivity strip above it is not the page).
const Key crmReportsScrollKey = ValueKey<String>('crm-reports-scroll');

/// The page-level header block — the "Reports" title. Carries
/// `context.workforceHeaderPadding` (`D-401`): the contract gutter on both
/// sides, the body's top pad above the title, and the section gap below it.
const Key crmReportsHeaderKey = ValueKey<String>('crm-reports-header');

/// Everything under that header — the "Sales reports" eyebrow and the card grid
/// — at the SAME gutter (`context.workforceBodyPadding`). The header block
/// already spent the top pad, so this opens at 0 and closes on the bottom pad.
const Key crmReportsBodyKey = ValueKey<String>('crm-reports-body');

/// The title block itself. Its rendered left edge is the x the user actually
/// reads the page title at — the number no `.padding` assertion can see.
const Key crmReportsTitleKey = ValueKey<String>('crm-reports-title');

/// The "Sales reports" eyebrow — the body block's first child, so its top edge
/// is where the body block opens.
const Key crmReportsSectionLabelKey = ValueKey<String>('crm-reports-section');

/// One report tile on the CRM Reports hub.
class _ReportCard {
  const _ReportCard({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.route,
    required this.accent,
    required this.roles,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String route;
  final Color accent;

  /// Roles allowed to OPEN this report (mirrors the route guard + backend). A card the current user
  /// can't open is never shown, so nobody taps a tile that just bounces them home.
  final Set<String> roles;
}

/// CrmReportsPage (Day 171) — the discoverable **Reports** landing for the CRM/sales side: one card
/// grid that gathers every sales report (Funnel, Source performance, Call report — Agent productivity
/// and SLA breach land on Day 172 / 174) so the surfaces never scatter. It mirrors the HR
/// `ReportsPage` anatomy (AttendancePageHeader + section labels + AttendanceActionCard rows) so the
/// two hubs read as one hand. Cards are role-filtered: an admin sees the strategic whole-tenant
/// reports; a manager sees the branch-scoped ones. Each card opens `/app/reports/<surface>`
/// (or the existing Call report route).
///
/// Body geometry (`D-401`): [crmReportsHeaderKey] carries
/// [ResponsiveContext.workforceHeaderPadding] and [crmReportsBodyKey] carries
/// [ResponsiveContext.workforceBodyPadding], so the page title and the card grid
/// start at the same x on every band. Only the PAGE-level gutter is the
/// contract's — the tiles keep their own internal padding.
class CrmReportsPage extends StatelessWidget {
  const CrmReportsPage({super.key});

  // Role tiers (mirror the router guards): strategic reports are owner/admin; operational ones add
  // the manager (and Call report adds the approver tier).
  static const _admin = {'super_admin', 'admin'};
  static const _mgr = {'super_admin', 'admin', 'manager'};
  static const _callReport = {'super_admin', 'admin', 'manager'};

  List<_ReportCard> get _cards => [
    _ReportCard(
      icon: Icons.filter_alt_outlined,
      title: 'Funnel',
      subtitle: 'Leads → won at each stage',
      route: '/app/reports/funnel',
      accent: AppColors.primary,
      roles: _admin,
    ),
    _ReportCard(
      icon: Icons.insights_outlined,
      title: 'Source performance',
      subtitle: 'Which sources convert + revenue',
      route: '/app/reports/source-performance',
      accent: AppColors.secondary,
      roles: _admin,
    ),
    _ReportCard(
      icon: Icons.leaderboard_outlined,
      title: 'Agent productivity',
      subtitle: 'Meetings, deals & revenue per agent',
      route: '/app/reports/agent-productivity',
      accent: AppColors.accentViolet,
      roles: _mgr,
    ),
    _ReportCard(
      icon: Icons.timer_outlined,
      title: 'SLA breach',
      subtitle: 'Leads past their stage SLA',
      route: '/app/reports/sla-breach',
      accent: AppColors.warning,
      roles: _mgr,
    ),
    _ReportCard(
      icon: Icons.schedule_send_outlined,
      title: 'Scheduled reports',
      subtitle: 'Email reports daily / weekly / monthly',
      route: '/app/reports/schedules',
      accent: AppColors.secondary,
      roles: _admin,
    ),
    _ReportCard(
      icon: Icons.tune_rounded,
      title: 'Custom reports',
      subtitle: 'Build your own — columns, filters, grouping',
      route: '/app/reports/custom',
      accent: AppColors.primary,
      roles: _admin,
    ),
    _ReportCard(
      icon: Icons.public_rounded,
      title: 'Embed dashboards',
      subtitle: 'Public read-only iframe of the Funnel',
      route: '/app/reports/embed',
      accent: AppColors.accentViolet,
      roles: _admin,
    ),
    _ReportCard(
      icon: Icons.assessment_outlined,
      title: 'Call report',
      subtitle: 'Call volume by branch & agent',
      route: '/app/calls/report',
      accent: AppColors.success,
      roles: _callReport,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final role = context.read<AppState>().currentUser?.role ?? '';
    final visible = [
      for (final c in _cards)
        if (c.roles.contains(role)) c,
    ];
    return AppShell(activeNav: 'crm-reports', child: _body(context, visible));
  }

  Widget _body(BuildContext context, List<_ReportCard> cards) {
    // Page gutter: the shared W4/W5/W6 body contract, banded by `anvBandFor` at
    // 600 and 1024 — 28 / 28 / 16 across, 24 / 24 / 16 down, section gap
    // 16 / 16 / 12. What it replaces was `AttendanceContent`'s app-wide two-way
    // switch, whose edge is `Responsive`'s 900: a 700px window took a phone's
    // inset and a 1000px window a desktop's, and both are wrong against the
    // contract's edges. (The superseded expression is deliberately not written
    // out here — a source-text guard grepping for a forbidden token matches the
    // comment explaining its absence as happily as it matches real code.)
    //
    // Figma Insight › Sales reports — Desktop `506:1657` / DARK `506:1800`.
    // There is no tablet or mobile frame for this hub, so the phone row
    // (16 / 16 / 12) is the house convention every other adopted body already
    // uses rather than a frame-backed number — and the route does render on a
    // phone inside the nav shell, so the phone widths are asserted, not skipped.
    final rows = _chunk(cards, 3);
    return ListView(
      key: crmReportsScrollKey,
      physics: const AlwaysScrollableScrollPhysics(),
      // Zero on purpose: the two keyed blocks own the page's insets now. The
      // scroll view used to open with a top pad and close with a tail of its
      // own, both of which would stack on the contract's unseen.
      padding: EdgeInsets.zero,
      children: [
        // `horizontalPadding: 0` leaves AttendanceContent doing only what this
        // hub still wants from it — the centered max-width frame. Its default
        // inset is the superseded scheme, and left on it would render twice the
        // contract on a phone with every declared-inset assertion still green.
        AttendanceContent(
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: crmReportsHeaderKey,
                padding: context.workforceHeaderPadding,
                child: const AttendancePageHeader(
                  key: crmReportsTitleKey,
                  icon: Icons.assessment_rounded,
                  title: 'Reports',
                ),
              ),
              Padding(
                key: crmReportsBodyKey,
                padding: context.workforceBodyPadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const AttendanceSectionLabel(
                      'Sales reports',
                      key: crmReportsSectionLabelKey,
                    ),
                    const SizedBox(height: AppSpacing.sm),
                    // Chunk the role-filtered cards into responsive rows of three (a run aligns to
                    // its tallest tile), matching the HR Reports hub. The run gap sits BETWEEN
                    // rows only — a trailing one would stack on the block's bottom pad.
                    for (var i = 0; i < rows.length; i++) ...[
                      if (i > 0) const SizedBox(height: AppSpacing.md),
                      AttendanceResponsiveRow(
                        children: [for (final c in rows[i]) _card(context, c)],
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  static List<List<T>> _chunk<T>(List<T> items, int size) {
    final out = <List<T>>[];
    for (var i = 0; i < items.length; i += size) {
      out.add(items.sublist(i, (i + size).clamp(0, items.length)));
    }
    return out;
  }

  Widget _card(BuildContext context, _ReportCard c) => AttendanceActionCard(
    icon: c.icon,
    title: c.title,
    subtitle: c.subtitle,
    accent: c.accent,
    // Hub card → push with a validated source so the destination renders
    // the shared in-body back icon and Back returns to this exact hub
    // (§4.7). Covers the canonical leaves (Source performance, Call
    // report) that must NOT show Back when opened from the nav itself.
    onTap: () => context.push(withNavSource(c.route, 'crm-reports')),
  );
}
