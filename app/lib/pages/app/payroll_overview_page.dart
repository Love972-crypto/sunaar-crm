import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../models/payroll_run.dart';
import '../../services/payroll_run_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/attendance_ui.dart'
    show AttendanceContent, AttendancePageHeader;
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import 'app_shell.dart';

/// One quick-action tile on the overview.
class _QuickAction {
  const _QuickAction({
    required this.icon,
    required this.tint,
    required this.title,
    required this.subtitle,
    required this.route,
  });
  final IconData icon;
  final Color tint;
  final String title;
  final String subtitle;
  final String route;
}

/// PayrollOverviewPage — the Payroll HOME (Hub Overview workspace, hrms.md §0.3).
///
/// One landing that answers "is this month's payroll ready / draft / finalized /
/// paid?" and links to every payroll task, so an admin never has to hunt the
/// scattered Payroll nav accordion. Opened via `/app/payroll?workspace=overview`
/// (bare `/app/payroll` still opens Run Payroll — deep link preserved). Shows only
/// LIVE run data; readiness aggregation is not faked (no backend for it yet).
///
/// Page gutter: the W4 workforce body contract (`D-401`) —
/// `context.workforceHeaderPadding` for the header block and
/// `context.workforceBodyPadding` for everything under it. Frames: Money ›
/// Payroll runs Desktop `104:3` / DARK `107:3111`, Tablet `107:583`, Mobile
/// `107:2213` / DARK `107:4009`.
///
/// Banded by `anvBandFor` (edges 600 / 1024), NOT by `Responsive` (edge 900).
/// The page used to inherit `AttendanceContent`'s app-wide default inset, a
/// two-way switch on 900, so a 700px window got a phone's 16 where the frame
/// asks for 28, and a 1000px window got 24 for the same 28. Those two widths are
/// the only ones that can tell the two schemes apart, which is why the band test
/// pins them. The ancestor inset is handed over with `horizontalPadding: 0` so
/// the two keyed blocks own the one gutter between them.
class PayrollOverviewPage extends StatefulWidget {
  const PayrollOverviewPage({super.key, this.now, this.workspace = 'overview'});

  /// Injectable clock for deterministic tests/goldens; defaults to
  /// [DateTime.now] in production.
  final DateTime? now;

  /// Which Hub workspace to open initially: `'overview'` or `'setup'`
  /// (from `/app/payroll?workspace=…`). Tab switches after mount are in-page.
  final String workspace;

  @override
  State<PayrollOverviewPage> createState() => _PayrollOverviewPageState();
}

/// The page header block that carries the page-level W4 gutter
/// (`context.workforceHeaderPadding`): the gutter both sides, the body's top pad
/// above the title and the body's section gap below it. Tests read the inset
/// through this key and measure the rectangle it renders as.
const Key payrollOverviewHeaderKey = ValueKey<String>('payroll-overview-header');

/// Everything under that header — the workspace tabs, the This-month card, the
/// quick-action grid and the recent-runs list — at the SAME gutter
/// (`context.workforceBodyPadding`). It opens at zero because the header block
/// already spent the body's top pad.
const Key payrollOverviewBodyKey = ValueKey<String>('payroll-overview-body');

/// The This-month status card — the first card the user sees under the tabs.
/// Its left/right edges are what prove the gutter reaches the CONTENT, not just
/// the (full-bleed) block that declares it.
const Key payrollOverviewThisMonthKey = ValueKey<String>(
  'payroll-overview-this-month',
);

class _PayrollOverviewPageState extends State<PayrollOverviewPage> {
  static const _months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];

  bool _loading = true;
  String? _error;
  List<PayrollRun> _runs = const [];
  late String _workspace;

  DateTime get _now => widget.now ?? DateTime.now();

  @override
  void initState() {
    super.initState();
    _workspace = widget.workspace == 'setup' ? 'setup' : 'overview';
    WidgetsBinding.instance.addPostFrameCallback((_) => _fetch());
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final runs = await context.read<PayrollRunApi>().list(limit: 12);
      if (!mounted) return;
      setState(() {
        _runs = runs;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _error = 'Could not load payroll. Please try again.';
        _loading = false;
      });
    }
  }

  /// The run whose period starts in the current calendar month (list is newest
  /// first, so the first match is the latest such run); null if none started.
  PayrollRun? get _thisMonthRun {
    final now = _now;
    final ym =
        '${now.year.toString().padLeft(4, '0')}-${now.month.toString().padLeft(2, '0')}';
    for (final r in _runs) {
      if (r.periodStart.startsWith(ym)) return r;
    }
    return null;
  }

  String get _thisMonthLabel {
    final now = _now;
    return '${_months[now.month - 1]} ${now.year}';
  }

  void _go(String route) {
    context.push('$route?source=payroll-overview');
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(activeNav: 'payroll-overview', child: _body());
  }

  Widget _body() {
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // The scroll view keeps only its tail. The body's top pad now belongs to
        // the header block (`workforceHeaderPadding`), so a top pad here would
        // double it.
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          AttendanceContent(
            // The shared content cap stays; its own inset is handed over,
            // because that switch bands on 900 and the contract bands on
            // 600 / 1024.
            // ATTACK A2: horizontalPadding handed back to AttendanceContent
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  key: payrollOverviewHeaderKey,
                  padding: context.workforceHeaderPadding,
                  child: AttendancePageHeader(
                    icon: Icons.space_dashboard_outlined,
                    title: 'Payroll',
                    trailingWidth: context.isCompact ? 120 : 160,
                    trailingStackBreakpoint: 0,
                    trailing: AppButton(
                      label: context.isCompact ? 'Run' : 'Run payroll',
                      icon: Icons.play_arrow_rounded,
                      keepLabelOnMobile: true,
                      onPressed: () => _go('/app/payroll'),
                    ),
                  ),
                ),
                Padding(
                  key: payrollOverviewBodyKey,
                  padding: context.workforceBodyPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: _workspaceTabs(),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      if (_workspace == 'setup')
                        ..._setupContent()
                      else
                        ..._overviewContent(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Overview vs Setup workspace switch (in-page; deep-linkable via
  /// `?workspace=`). More Hub workspaces (Run / Adjustments / History) land here.
  Widget _workspaceTabs() {
    Widget seg(String label, IconData icon, String ws) {
      final active = _workspace == ws;
      return AppButton(
        label: label,
        icon: icon,
        variant: active ? AppButtonVariant.primary : AppButtonVariant.secondary,
        keepLabelOnMobile: true,
        onPressed: () {
          if (!active) setState(() => _workspace = ws);
        },
      );
    }

    // A `Wrap`, not a `Row`: both segments keep their label on mobile, and on a
    // 320px phone the pair is 35px wider than the body between its gutters —
    // an overflow this screen has always had and no test covered, because the
    // page's render test only ever pumped 360 and 1024. Wrapping drops `Setup`
    // to a second line at that one width and leaves every wider band's geometry
    // byte-identical to the single row it was.
    return Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      children: [
        seg('Overview', Icons.space_dashboard_outlined, 'overview'),
        seg('Setup', Icons.tune_rounded, 'setup'),
      ],
    );
  }

  List<Widget> _overviewContent() {
    if (_loading) {
      return const [
        Padding(
          padding: EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: BrandLoadingView(),
        ),
      ];
    }
    if (_error != null) {
      return [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
          child: EmptyState(
            icon: Icons.cloud_off_outlined,
            title: 'Could not load payroll',
            message: _error!,
            actionLabel: 'Retry',
            onAction: _fetch,
          ),
        ),
      ];
    }
    return [
      _thisMonthCard(),
      const SizedBox(height: AppSpacing.lg),
      _sectionLabel('Quick actions'),
      const SizedBox(height: AppSpacing.sm),
      _actionGrid(_actions),
      const SizedBox(height: AppSpacing.lg),
      _sectionLabel('Recent payroll runs'),
      const SizedBox(height: AppSpacing.sm),
      _recentRuns(),
    ];
  }

  List<Widget> _setupContent() {
    return [
      _sectionLabel('Payroll setup'),
      const SizedBox(height: AppSpacing.sm),
      _actionGrid(_setupActions),
    ];
  }

  // ── this month status ──────────────────────────────────────────────────────
  Widget _thisMonthCard() {
    final colors = context.colors;
    final run = _thisMonthRun;
    return HrmsClaySurface(
      // The first card under the tabs. A block is full-bleed by construction, so
      // an assertion on the body block alone cannot see content that has moved
      // inside it; the band test measures this card's edges against the block's.
      key: payrollOverviewThisMonthKey,
      padding: const EdgeInsets.all(AppSpacing.lg),
      tone: HrmsClayTone.lilac,
      radius: AppRadius.md,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'THIS MONTH',
                      style: TextStyle(
                        color: colors.textTertiary,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0.6,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _thisMonthLabel,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: context.sectionTitleSize,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _statusChip(run),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (run == null)
            Text(
              'No payroll run started yet for $_thisMonthLabel.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 13,
                height: 1.35,
              ),
            )
          else
            Row(
              children: [
                Expanded(
                  child: _miniStat(
                    'Employees',
                    '${run.totals.employeeCount}',
                    colors.textPrimary,
                  ),
                ),
                Container(width: 1, height: 34, color: colors.softBorder),
                Expanded(
                  child: _miniStat(
                    'Net payable',
                    '₹${inr(run.totals.netPayable)}',
                    AppColors.primary,
                  ),
                ),
              ],
            ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: run == null
                ? "Start this month's run"
                : (run.isLocked ? 'View run' : 'Open draft run'),
            icon: Icons.arrow_forward_rounded,
            fullWidth: context.isCompact,
            onPressed: () => _go('/app/payroll'),
          ),
        ],
      ),
    );
  }

  Widget _miniStat(String label, String value, Color valueColor) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label.toUpperCase(),
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 10.5,
            fontWeight: FontWeight.w800,
            letterSpacing: 0.6,
          ),
        ),
        const SizedBox(height: 4),
        FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerLeft,
          child: Text(
            value,
            style: TextStyle(
              color: valueColor,
              fontSize: context.prominentValueSize,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
      ],
    );
  }

  Widget _statusChip(PayrollRun? run) {
    if (run == null) {
      return const AppChip(
        label: 'Not started',
        variant: AppChipVariant.neutral,
        icon: Icons.remove_circle_outline_rounded,
      );
    }
    if (run.isPaid) {
      return const AppChip(
        label: 'Paid',
        variant: AppChipVariant.success,
        icon: Icons.verified_rounded,
      );
    }
    if (run.isFinalized) {
      return const AppChip(
        label: 'Finalized',
        variant: AppChipVariant.info,
        icon: Icons.lock_outline_rounded,
      );
    }
    return const AppChip(
      label: 'Draft',
      variant: AppChipVariant.warning,
      icon: Icons.edit_outlined,
    );
  }

  // ── quick actions ──────────────────────────────────────────────────────────
  List<_QuickAction> get _actions => const [
    _QuickAction(
      icon: Icons.point_of_sale_outlined,
      tint: AppColors.primary,
      title: 'Run payroll',
      subtitle: 'Calculate & finalize this month',
      route: '/app/payroll',
    ),
    _QuickAction(
      icon: Icons.badge_outlined,
      tint: AppColors.accentViolet,
      title: 'Set salaries',
      subtitle: 'Employee pay in Compensation',
      route: '/app/users',
    ),
    _QuickAction(
      icon: Icons.grid_on_rounded,
      tint: AppColors.secondary,
      title: 'Attendance',
      subtitle: 'Present days & muster',
      route: '/app/attendance/register',
    ),
    _QuickAction(
      icon: Icons.workspaces_outline,
      tint: AppColors.accentBlue,
      title: 'Payroll groups',
      subtitle: 'Divisor & pay rules',
      route: '/app/payroll-groups',
    ),
    _QuickAction(
      icon: Icons.inventory_2_outlined,
      tint: AppColors.tertiary,
      title: 'Payslips & history',
      subtitle: 'Finalized & paid runs',
      route: '/app/payroll/finalized',
    ),
  ];

  List<_QuickAction> get _setupActions => const [
    _QuickAction(
      icon: Icons.badge_outlined,
      tint: AppColors.accentViolet,
      title: 'Employee salaries',
      subtitle: 'Set monthly / daily pay in Compensation',
      route: '/app/users',
    ),
    _QuickAction(
      icon: Icons.workspaces_outline,
      tint: AppColors.accentBlue,
      title: 'Payroll groups',
      subtitle: 'Divisor, earning heads & policy',
      route: '/app/payroll-groups',
    ),
    _QuickAction(
      icon: Icons.event_available_outlined,
      tint: AppColors.secondary,
      title: 'Leave types',
      subtitle: 'Paid / unpaid & flexible offs',
      route: '/app/leave-types',
    ),
  ];

  Widget _actionGrid(List<_QuickAction> actions) {
    return LayoutBuilder(
      builder: (context, c) {
        final cols = c.maxWidth >= 1024 ? 3 : (c.maxWidth >= 600 ? 2 : 1);
        const gap = AppSpacing.md;
        final cardW = cols == 1
            ? c.maxWidth
            : (c.maxWidth - gap * (cols - 1)) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final a in actions)
              SizedBox(width: cardW, child: _actionCard(a)),
          ],
        );
      },
    );
  }

  Widget _actionCard(_QuickAction a) {
    final colors = context.colors;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () => _go(a.route),
      child: HrmsClaySurface(
        padding: const EdgeInsets.all(AppSpacing.md),
        radius: AppRadius.md,
        compact: true,
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: a.tint.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadius.sm),
              ),
              child: Icon(a.icon, color: a.tint, size: 22),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    a.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    a.subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12,
                      height: 1.25,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Icon(
              Icons.chevron_right_rounded,
              size: 18,
              color: colors.textTertiary,
            ),
          ],
        ),
      ),
    );
  }

  // ── recent runs ────────────────────────────────────────────────────────────
  Widget _recentRuns() {
    final colors = context.colors;
    final runs = _runs.take(5).toList();
    if (runs.isEmpty) {
      return HrmsClaySurface(
        padding: const EdgeInsets.all(AppSpacing.lg),
        radius: AppRadius.md,
        compact: true,
        child: Text(
          "No payroll runs yet — start this month's run above.",
          style: TextStyle(color: colors.textSecondary, fontSize: 13),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < runs.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.sm),
          _runRow(runs[i]),
        ],
      ],
    );
  }

  Widget _runRow(PayrollRun r) {
    final colors = context.colors;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () => _go(r.isLocked ? '/app/payroll/finalized' : '/app/payroll'),
      child: HrmsClaySurface(
        padding: const EdgeInsets.all(AppSpacing.md),
        radius: AppRadius.md,
        compact: true,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${formatDate(r.periodStart)} → ${formatDate(r.periodEnd)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${r.totals.employeeCount} employees · ₹${inr(r.totals.netPayable)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.textSecondary, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            _statusChip(r),
          ],
        ),
      ),
    );
  }

  Widget _sectionLabel(String text) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        text.toUpperCase(),
        style: TextStyle(
          color: colors.textTertiary,
          fontSize: 11,
          fontWeight: FontWeight.w800,
          letterSpacing: 0.6,
        ),
      ),
    );
  }
}
