import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/inr_format.dart';
import '../../core/report_export.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../services/agent_productivity_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/page_header.dart';
import '../../widgets/report_export_button.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';
import 'user_role_ui.dart';

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Western-grouped integer (1,234).
String _grp(int n) {
  final s = n.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return n < 0 ? '-$buf' : buf.toString();
}

const _avatarPalette = [
  AppColors.primary,
  AppColors.secondary,
  AppColors.tertiary,
  AppColors.accentBlue,
  AppColors.accentViolet,
  AppColors.success,
];

Color _avatarColor(String seed) {
  var h = 0;
  for (final c in seed.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return _avatarPalette[h % _avatarPalette.length];
}

/// The header block — the date pill + Export row. Keyed so a test can measure the inset the user
/// actually sees, not only the one the widget declares.
const Key agentProductivityHeaderKey = ValueKey<String>(
  'agent-productivity-header',
);

/// The scrolling body under that header. Same gutter, no top pad — the header already spent it.
const Key agentProductivityBodyKey = ValueKey<String>(
  'agent-productivity-body',
);

/// Manager / owner Agent productivity report (Day 172). Per sales agent over a chosen IST window:
/// meetings booked + done (tasks), deals closed + revenue (customers won by won_at — lifecycle_stage
/// is the V1 source of truth). Counts come pre-rolled from `GET /v1/reports/agent-productivity`.
/// Branch-scoped server-side (a manager sees their branch's agents). "Calls made" lives on the
/// Call report. Role-gated by the router redirect + the backend route (manager-tier).
///
/// PAGE GUTTER — the shared workforce body contract (`D-401`), from Insight › Agent productivity
/// Desktop `510:2247` / DARK `510:2393`. The header block takes `context.workforceHeaderPadding`
/// and the scrolling body `context.workforceBodyPadding`, both banded by `anvBandFor`
/// (320-599 / 600-1023 / 1024+) rather than by `Responsive`, whose single edge is 900. The two
/// disagree at 700 and at 1000: the page used to take the app-wide compact header inset above and
/// a flat 24 below, so a 700px window was handed a phone's numbers and a 1000px window a desktop's,
/// where the contract asks for one tablet answer across both.
class AgentProductivityReportPage extends StatefulWidget {
  const AgentProductivityReportPage({super.key, this.api});

  /// Test seam: an injected [AgentProductivityApi] (else resolved from the provider tree).
  final AgentProductivityApi? api;

  @override
  State<AgentProductivityReportPage> createState() =>
      _AgentProductivityReportPageState();
}

class _AgentProductivityReportPageState
    extends State<AgentProductivityReportPage> {
  AgentProductivityApi get _api =>
      widget.api ?? context.read<AgentProductivityApi>();

  late DateTimeRange _range;
  AgentProductivityReport? _report;
  bool _loading = true;
  String? _error;
  int _reqId = 0; // monotonic guard so an out-of-order response never paints

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final end = DateTime(now.year, now.month, now.day);
    // Default to the last 30 days — productivity is read at a monthly cadence; a quarter would dilute it.
    _range = DateTimeRange(
      start: end.subtract(const Duration(days: 29)),
      end: end,
    );
    _load();
  }

  Future<void> _load({bool keepPainted = false}) async {
    final int reqId = ++_reqId;
    if (!keepPainted) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final r = await _api.fetch(
        from: _ymd(_range.start),
        to: _ymd(_range.end),
      );
      if (!mounted || reqId != _reqId) return;
      setState(() {
        _report = r;
        _loading = false;
        _error = null;
      });
    } on DioException catch (e) {
      if (!mounted || reqId != _reqId) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      setState(() {
        _loading = false;
        _error = code == 'no_branch_assigned'
            ? 'You are not assigned to a branch yet. Ask your admin to set your branch to see your team here.'
            : 'Could not load the report. Please try again.';
      });
    } catch (_) {
      if (!mounted || reqId != _reqId) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the report. Please try again.';
      });
    }
  }

  Future<void> _pickDate() async {
    final today = DateTime.now();
    final end = DateTime(today.year, today.month, today.day);
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      initialRange: _range,
      firstDate: end.subtract(const Duration(days: 365)),
      lastDate: end,
      title: 'Report period',
    );
    if (picked == null || !mounted) return;
    setState(() => _range = picked);
    _load(keepPainted: _report != null);
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-reports',
      title: 'Agent productivity',
      showBack: true,
      backFallback: '/app/reports/crm',
      floatingActionButton: context.isCompact ? _compactDateAction() : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _header() {
    final r = _report;
    final actions = <Widget>[
      if (!context.isCompact)
        _tappablePill(Icons.date_range_rounded, _rangeLabel(), _pickDate),
      if (r != null && r.rows.isNotEmpty)
        ReportExportButton(
          buildTable: () => _exportTable(r),
          filenameBase: 'agent-productivity-${r.from}_to_${r.to}',
        ),
    ];
    if (actions.isEmpty) return const SizedBox.shrink();
    return Padding(
      key: agentProductivityHeaderKey,
      padding: context.workforceHeaderPadding,
      child: context.isCompact
          ? Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: actions,
            )
          : PageHeaderRow(
              title: const SizedBox.shrink(),
              actions: actions,
              showPageVisual: false,
            ),
    );
  }

  Widget _compactDateAction() => AppButton(
    label: 'Select date range',
    icon: Icons.date_range_rounded,
    forceIconOnly: true,
    onPressed: _pickDate,
  );

  ReportTable _exportTable(AgentProductivityReport r) {
    final money = r.hasDealValues;
    final t = r.totals;
    return ReportTable(
      title: 'Agent productivity',
      subtitle: '${r.from} to ${r.to}',
      headers: <String>[
        'Agent',
        'Branch',
        'Meetings booked',
        'Meetings done',
        'Deals closed',
        if (money) 'Revenue',
      ],
      rows: [
        for (final a in r.rows)
          <String>[
            a.name.isEmpty ? 'Unnamed' : a.name,
            (a.branchName == null || a.branchName!.isEmpty)
                ? '—'
                : a.branchName!,
            _grp(a.meetingsBooked),
            _grp(a.meetingsCompleted),
            _grp(a.dealsClosed),
            if (money) formatCompactMoney(a.revenue),
          ],
      ],
      footer: <String>[
        'Total',
        '—',
        _grp(t.meetingsBooked),
        _grp(t.meetingsCompleted),
        _grp(t.dealsClosed),
        if (money) formatCompactMoney(t.revenue),
      ],
    );
  }

  // Canonical dd-MMM-yyyy range via the shared date helper.
  String _rangeLabel() => formatDateRange(_range.start, _range.end);

  Widget _body() {
    if (_loading && _report == null) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the report',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    final r = _report;
    if (r == null) return const SizedBox.shrink();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        key: agentProductivityBodyKey,
        // Same gutter as the header, 0 at the top: the header block's bottom pad IS the section gap
        // between the two, so a top pad here would spend it twice.
        padding: context.workforceBodyPadding,
        children: [
          if (r.rows.isEmpty) ...[
            const SizedBox(height: 48),
            EmptyState(
              title: 'No sales agents in view',
              message:
                  'No CRM agents are in your scope. Mark a user as a CRM user to see them here.',
            ),
          ] else ...[
            _kpiGrid(r),
            const SizedBox(height: AppSpacing.md),
            _caption(),
            const SizedBox(height: AppSpacing.lg),
            _agentCard(r),
          ],
        ],
      ),
    );
  }

  Widget _kpiGrid(AgentProductivityReport r) {
    final t = r.totals;
    return StatGrid(
      spacing: AppSpacing.md,
      children: [
        AttendanceStatCard(
          label: 'Deals closed',
          value: _grp(t.dealsClosed),
          color: AppColors.success,
          icon: Icons.emoji_events_outlined,
        ),
        if (r.hasDealValues)
          AttendanceStatCard(
            label: 'Revenue',
            value: formatCompactMoney(t.revenue),
            color: AppColors.tertiary,
            icon: Icons.payments_outlined,
          ),
        AttendanceStatCard(
          label: 'Meetings booked',
          value: _grp(t.meetingsBooked),
          color: AppColors.primary,
          icon: Icons.event_available_outlined,
        ),
        AttendanceStatCard(
          label: 'Meetings done',
          value: _grp(t.meetingsCompleted),
          color: AppColors.accentViolet,
          icon: Icons.task_alt_outlined,
        ),
      ],
    );
  }

  // States the metric definitions so the period isn't misread: booked = meetings SET UP in the window
  // (by created date); done = meetings COMPLETED in it; deals closed = wins by their close date.
  Widget _caption() {
    final colors = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline_rounded, size: 14, color: colors.textTertiary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Booked = meetings set up in this period; Done = meetings completed in it. Deals closed '
            'counts wins by their close date.',
            style: TextStyle(
              color: colors.textTertiary,
              fontSize: 11.5,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }

  Widget _agentCard(AgentProductivityReport r) {
    final colors = context.colors;
    final children = <Widget>[];
    for (var i = 0; i < r.rows.length; i++) {
      if (i > 0) {
        children.add(
          Divider(height: 1, thickness: 1, color: colors.softBorder),
        );
      }
      children.add(_agentRow(r.rows[i], r.hasDealValues));
    }
    return AttendanceCard(
      title: 'By agent',
      trailing: _countChip('${r.rows.length}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _agentRow(AgentProdRow a, bool showRevenue) {
    final colors = context.colors;
    final color = _avatarColor(a.agentId.isNotEmpty ? a.agentId : a.name);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: colors.isDark ? 0.24 : 0.14),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Text(
                  initialsOf(a.name),
                  style: TextStyle(
                    color: color,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      a.name.isEmpty ? 'Unnamed' : a.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (a.branchName != null && a.branchName!.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        a.branchName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textTertiary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.lg,
            runSpacing: AppSpacing.sm,
            children: [
              _metric(
                'Booked',
                _grp(a.meetingsBooked),
                Icons.event_available_outlined,
                AppColors.primary,
              ),
              _metric(
                'Done',
                _grp(a.meetingsCompleted),
                Icons.task_alt_outlined,
                AppColors.accentViolet,
              ),
              _metric(
                'Deals',
                _grp(a.dealsClosed),
                Icons.emoji_events_outlined,
                AppColors.success,
              ),
              if (showRevenue)
                _metric(
                  'Revenue',
                  formatCompactMoney(a.revenue),
                  Icons.payments_outlined,
                  AppColors.tertiary,
                ),
            ],
          ),
        ],
      ),
    );
  }

  // One metric: a small icon + value (bold) over a muted label — meaning never rides on colour alone.
  Widget _metric(String label, String value, IconData icon, Color color) {
    final colors = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: color),
        const SizedBox(width: 6),
        Text(
          value,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 13.5,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
        ),
      ],
    );
  }

  // Count pill = the shared neutral AppChip (§1.2 chip system — no local pill containers).
  Widget _countChip(String label) => AppChip(label: label);

  Widget _tappablePill(IconData icon, String label, VoidCallback? onTap) {
    final colors = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.pill),
            border: Border.all(color: colors.border),
            boxShadow: colors.isDark ? null : AppShadow.sm,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: AppColors.primary),
              const SizedBox(width: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 200),
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
