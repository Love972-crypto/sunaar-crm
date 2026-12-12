import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/report_export.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/sla_breach_api.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/page_header.dart';
import '../../widgets/report_export_button.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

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

/// Compact human duration from minutes: "<1m" · "45m" · "5h 12m" · "2d 5h".
String _dur(int m) {
  if (m < 1) return '<1m';
  if (m < 60) return '${m}m';
  final h = m ~/ 60;
  final mm = m % 60;
  if (h < 24) return mm == 0 ? '${h}h' : '${h}h ${mm}m';
  final d = h ~/ 24;
  final hh = h % 24;
  return hh == 0 ? '${d}d' : '${d}d ${hh}h';
}

/// Title-case a lifecycle key for display ('lead' → 'Lead').
String _stageLabel(String s) =>
    s.isEmpty ? '—' : '${s[0].toUpperCase()}${s.substring(1)}';

/// Test handle for this route's FIRST page-level block — the action row (Refresh
/// + Export). It carries `context.workforceHeaderPadding`, the shared body
/// contract (`D-401`) that W4 and W5 already draw and that W6's own frames were
/// measured onto before this tranche.
///
/// Insight › SLA breach — Desktop `105:650` (DARK twin `107:3789`), Tablet
/// `107:1788`, Mobile `107:2883` (DARK twin `107:4437`). Every block inside
/// `Content` is inset 28 across on the two wide bands and 16 on a phone, opening
/// 24 / 24 / 16 down with a 16 / 16 / 12 gap to the block beneath it.
///
/// This route owns no in-body page title: the title, Back and the shell actions
/// are drawn by [AppShell]'s shared body context bar. The action row is
/// therefore the page's opening block, so the contract's top pad lands on it.
const Key slaBreachHeaderKey = ValueKey<String>('sla-breach-header');

/// Everything under that action row — the capped banner, the KPI strip, the
/// three breakdown cards and the breaching-leads list — at the SAME gutter
/// (`context.workforceBodyPadding`). The block above already spent the top pad,
/// so this one opens at 0 and the two rects meet with no seam.
const Key slaBreachBodyKey = ValueKey<String>('sla-breach-body');

/// Manager / owner SLA breach report (Day 174). A LIVE snapshot of leads currently past their stage
/// SLA (per-lifecycle-stage budget from config.sla.stages, measured from stage_entered_at — mirrors
/// the slaSweeper). Grouped by stage / branch / agent ("who missed"), plus the worst-first detail
/// list. Pre-rolled from `GET /v1/reports/sla-breach`. Branch-scoped server-side. Manager-tier.
class SlaBreachReportPage extends StatefulWidget {
  const SlaBreachReportPage({super.key, this.api});

  /// Test seam: an injected [SlaBreachApi] (else resolved from the provider tree).
  final SlaBreachApi? api;

  @override
  State<SlaBreachReportPage> createState() => _SlaBreachReportPageState();
}

class _SlaBreachReportPageState extends State<SlaBreachReportPage> {
  SlaBreachApi get _api => widget.api ?? context.read<SlaBreachApi>();

  SlaBreachReport? _report;
  bool _loading = true;
  bool _busy =
      false; // a load/refresh is in flight (gates the refresh pill; survives keep-painted)
  String? _error;
  int _reqId = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (_busy) {
      return; // ignore overlapping taps — the in-flight load owns the refresh
    }
    final int reqId = ++_reqId;
    setState(() {
      _busy = true;
      _loading = _report == null; // keep painted on a manual refresh
      _error = null;
    });
    try {
      final r = await _api.fetch();
      if (!mounted || reqId != _reqId) return;
      setState(() {
        _report = r;
        _busy = false;
        _loading = false;
        _error = null;
      });
    } on DioException catch (e) {
      if (!mounted || reqId != _reqId) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      _fail(
        code == 'no_branch_assigned'
            ? 'You are not assigned to a branch yet. Ask your admin to set your branch to see your team here.'
            : 'Could not load the report. Please try again.',
      );
    } catch (_) {
      if (!mounted || reqId != _reqId) return;
      _fail('Could not load the report. Please try again.');
    }
  }

  // Surface a load failure WITHOUT blanking a report that is already on screen — a transient blip on a
  // manual refresh keeps the last snapshot painted; only a first-load failure shows the full error view.
  void _fail(String msg) {
    if (_report == null) {
      setState(() {
        _busy = false;
        _loading = false;
        _error = msg;
      });
    } else {
      setState(() {
        _busy = false;
        _loading = false;
      });
      AppSnack.error(context, 'Couldn’t refresh — showing the last snapshot.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-reports',
      title: 'SLA breach',
      showBack: true,
      backFallback: '/app/reports/crm',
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
      _tappablePill(Icons.refresh_rounded, 'Refresh', _busy ? null : _load),
      if (r != null && r.total > 0)
        ReportExportButton(
          buildTable: () => _exportTable(r),
          filenameBase: 'sla-breach',
        ),
    ];
    return Padding(
      key: slaBreachHeaderKey,
      // The page-level gutter (`D-401`), banded by `anvBandFor` on the
      // contract's 320-599 / 600-1023 / 1024+ edges: 28 / 28 / 16 across,
      // 24 / 24 / 16 down, 16 / 12 below. What it replaces was banded on
      // `Responsive`'s 900, which handed a 700px window a phone's inset and a
      // 1000px window a desktop's.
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

  ReportTable _exportTable(SlaBreachReport r) => ReportTable(
    title: 'SLA breach',
    subtitle:
        '${r.total} breaching · ${r.agentsAffected} agents · worst ${_dur(r.worstOverMinutes)} over'
        '${r.capped ? ' · worst 500 shown' : ''}',
    headers: const ['Lead', 'Stage', 'Agent', 'Branch', 'Over SLA', 'Status'],
    rows: [
      for (final row in r.rows)
        [
          row.name == null || row.name!.isEmpty ? 'Unnamed lead' : row.name!,
          _stageLabel(row.lifecycleStage),
          (row.agentName == null || row.agentName!.isEmpty)
              ? '—'
              : row.agentName!,
          (row.branchName == null || row.branchName!.isEmpty)
              ? '—'
              : row.branchName!,
          '+${_dur(row.overMinutes)}',
          row.alerted ? 'alerted' : 'pending',
        ],
    ],
  );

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
      // The keyed block owns every page-level inset now, so the scroller inside
      // it adds none of its own — the KPI strip starts at the block's own left
      // edge and at its top, not a second gutter further in. Keeping the gutter
      // OUTSIDE the scroller is also what makes an ancestor gutter detectable:
      // the block still spans the whole page area.
      child: Padding(
        key: slaBreachBodyKey,
        padding: context.workforceBodyPadding,
        child: ListView(
          children: [
            if (r.total == 0) ...[
              const SizedBox(height: 48),
              EmptyState(
                icon: Icons.verified_outlined,
                title: 'All caught up',
                message:
                    'No assigned leads are past their stage SLA right now.',
              ),
            ] else ...[
              if (r.capped) ...[
                _cappedBanner(),
                const SizedBox(height: AppSpacing.md),
              ],
              _kpiGrid(r),
              const SizedBox(height: AppSpacing.lg),
              AttendanceResponsiveRow(
                children: [
                  _breakdownCard('By stage', r.byStage, showWorst: true),
                  _breakdownCard('By branch', r.byBranch, showWorst: false),
                  _breakdownCard('Who missed', r.byAgent, showWorst: true),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              _leadsCard(r),
            ],
          ],
        ),
      ),
    );
  }

  Widget _kpiGrid(SlaBreachReport r) {
    return StatGrid(
      spacing: AppSpacing.md,
      children: [
        AttendanceStatCard(
          label: 'Breaching',
          value: _grp(r.total),
          color: AppColors.error,
          icon: Icons.warning_amber_rounded,
        ),
        AttendanceStatCard(
          label: 'Agents affected',
          value: _grp(r.agentsAffected),
          color: AppColors.warning,
          icon: Icons.people_alt_outlined,
        ),
        AttendanceStatCard(
          label: 'Worst overdue',
          value: _dur(r.worstOverMinutes),
          color: AppColors.accentViolet,
          icon: Icons.timelapse_rounded,
        ),
      ],
    );
  }

  Widget _cappedBanner() {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          const Icon(
            Icons.info_outline_rounded,
            size: 18,
            color: AppColors.warning,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'Showing the 500 most overdue leads — narrow by branch to see the rest.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _breakdownCard(
    String title,
    List<SlaGroup> groups, {
    required bool showWorst,
  }) {
    final colors = context.colors;
    final children = <Widget>[];
    if (groups.isEmpty) {
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          child: Text(
            '—',
            style: TextStyle(color: colors.textTertiary, fontSize: 13),
          ),
        ),
      );
    }
    for (var i = 0; i < groups.length; i++) {
      if (i > 0) {
        children.add(
          Divider(height: 1, thickness: 1, color: colors.softBorder),
        );
      }
      final g = groups[i];
      children.add(
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  title == 'By stage' ? _stageLabel(g.label) : g.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (showWorst && g.worstOverMinutes > 0) ...[
                Text(
                  '+${_dur(g.worstOverMinutes)}',
                  style: const TextStyle(
                    color: AppColors.errorInk,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              _countChip('${g.count}'),
            ],
          ),
        ),
      );
    }
    return AttendanceCard(
      title: title,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _leadsCard(SlaBreachReport r) {
    final colors = context.colors;
    final children = <Widget>[];
    for (var i = 0; i < r.rows.length; i++) {
      if (i > 0) {
        children.add(
          Divider(height: 1, thickness: 1, color: colors.softBorder),
        );
      }
      children.add(_leadRow(r.rows[i]));
    }
    return AttendanceCard(
      title: 'Breaching leads',
      trailing: _countChip('${r.rows.length}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _leadRow(SlaBreachRow row) {
    final colors = context.colors;
    final stageColor = row.lifecycleStage == 'opportunity'
        ? AppColors.accentViolet
        : AppColors.primary;
    // Stage leads the subtitle (colour-coded by the bar, but never relies on colour alone). Everything
    // here is flexible/ellipsizing so a long lead name or stage can never push the row past its width.
    final subtitle = [
      _stageLabel(row.lifecycleStage),
      if (row.agentName != null && row.agentName!.isNotEmpty) row.agentName!,
      if (row.branchName != null && row.branchName!.isNotEmpty) row.branchName!,
    ].join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: Row(
        children: [
          Container(
            width: 4,
            height: 34,
            decoration: BoxDecoration(
              color: stageColor,
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  row.name == null || row.name!.isEmpty
                      ? 'Unnamed lead'
                      : row.name!,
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
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '+${_dur(row.overMinutes)}',
                style: const TextStyle(
                  color: AppColors.errorInk,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                row.alerted ? 'alerted' : 'pending',
                style: TextStyle(color: colors.textTertiary, fontSize: 10.5),
              ),
            ],
          ),
        ],
      ),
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
