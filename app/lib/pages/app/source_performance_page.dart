import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/lead_source.dart';
import '../../core/report_export.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../services/source_performance_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/page_header.dart';
import '../../widgets/report_export_button.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

String _ymd(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Western-grouped integer (1,234) — compact and perfectly readable for Indian audiences too.
String _grp(int n) {
  final s = n.abs().toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return n < 0 ? '-$buf' : buf.toString();
}

/// Compact Indian-format money for the KPI/row (₹0 · ₹950 · ₹4.2K · ₹1.5L · ₹3.20Cr).
String _money(double v) {
  if (v <= 0) return '₹0';
  if (v < 1000) return '₹${v.round()}';
  if (v < 100000) return '₹${(v / 1000).toStringAsFixed(v < 10000 ? 1 : 0)}K';
  if (v < 10000000) {
    return '₹${(v / 100000).toStringAsFixed(v < 1000000 ? 1 : 0)}L';
  }
  return '₹${(v / 10000000).toStringAsFixed(2)}Cr';
}

/// Conversion % as text — '—' (never 'NaN%') when there were no leads.
String _convStr(double? c) {
  if (c == null) return '—';
  return c % 1 == 0 ? '${c.toStringAsFixed(0)}%' : '${c.toStringAsFixed(1)}%';
}

/// The page-level title inset. Carries `context.workforceHeaderPadding` — the contract gutter on
/// both sides, the body's top pad above the title and the body's section gap below it. The band test
/// measures the rectangle this key names, not the getter it was built from.
const Key sourcePerformanceHeaderKey = ValueKey<String>(
  'source-performance-header',
);

/// The title block's own content — the title plus its action cluster — inside that inset. Keyed
/// separately because the header block is full-bleed by construction: only this rectangle can show
/// where the title actually starts, and where the gap to the first body section is measured from.
const Key sourcePerformanceHeaderContentKey = ValueKey<String>(
  'source-performance-header-content',
);

/// Everything under the title — KPI grid, caption and the by-source card — at the SAME gutter
/// (`context.workforceBodyPadding`). The title already spent the top pad, so this block opens at
/// zero and closes on the bottom pad. Its top edge must meet the title block's bottom edge exactly:
/// no spacer sits between them, and the test pins that seam.
const Key sourcePerformanceBodyKey = ValueKey<String>('source-performance-body');

/// Manager / owner Source Performance report. For each lead SOURCE over a chosen IST date window:
/// how many leads were captured (cohort), how many are now won, the conversion %, and won deal value
/// (only when the tenant records deal values). FIRST-TOUCH attribution — a lead is credited to the
/// source that originally created it. Counts come pre-rolled from `GET /v1/reports/source-performance`.
/// Role-gated by the router redirect + the backend route (super_admin / admin = whole tenant).
class SourcePerformancePage extends StatefulWidget {
  const SourcePerformancePage({super.key, this.api});

  /// Test seam: an injected [SourcePerformanceApi] (else resolved from the provider tree).
  final SourcePerformanceApi? api;

  @override
  State<SourcePerformancePage> createState() => _SourcePerformancePageState();
}

class _SourcePerformancePageState extends State<SourcePerformancePage> {
  SourcePerformanceApi get _api =>
      widget.api ?? context.read<SourcePerformanceApi>();

  late DateTimeRange _range;
  SourcePerfReport? _report;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final end = DateTime(now.year, now.month, now.day);
    // Default to the last 90 days: a won deal is a low-frequency event, so a quarter is the smallest
    // window that reliably shows a non-zero conversion story (current-month would often read 0).
    _range = DateTimeRange(
      start: end.subtract(const Duration(days: 89)),
      end: end,
    );
    _load();
  }

  /// [keepPainted] (a date change with data already on screen) swaps the new report in without a
  /// loader flash; the first load shows [BrandLoadingView].
  Future<void> _load({bool keepPainted = false}) async {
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
      if (!mounted) return;
      setState(() {
        _report = r;
        _loading = false;
        _error = null;
      });
    } on DioException catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the report. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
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
      // Floor at 365 days back so a picked span can never exceed the backend's 366-day cap (which
      // would 400 into a generic error). A year is plenty for a leads→won conversion view.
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
      activeNav: 'source-performance',
      floatingActionButton: context.isCompact ? _compactDateAction() : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          // The body repeats the header's gutter and spends the bottom pad. One inset, banded by
          // `anvBandFor` on 600/1024, shared with the title above it (`D-401`).
          Expanded(
            child: Padding(
              key: sourcePerformanceBodyKey,
              padding: context.workforceBodyPadding,
              child: _body(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header() {
    final colors = context.colors;
    final title = AppPageVisualTitle(
      child: Text(
        'Source performance',
        style: TextStyle(
          color: colors.textPrimary,
          fontSize: context.pageTitleSize,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
    final r = _report;
    final actions = <Widget>[
      if (!context.isCompact)
        _tappablePill(Icons.date_range_rounded, _rangeLabel(), _pickDate),
      if (r != null && r.rows.isNotEmpty)
        ReportExportButton(
          buildTable: () => _exportTable(r),
          filenameBase: 'source-performance-${r.from}_to_${r.to}',
        ),
    ];
    return Padding(
      key: sourcePerformanceHeaderKey,
      padding: context.workforceHeaderPadding,
      child: context.isCompact
          ? Column(
              key: sourcePerformanceHeaderContentKey,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                title,
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.md),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: actions,
                  ),
                ],
              ],
            )
          : PageHeaderRow(
              key: sourcePerformanceHeaderContentKey,
              title: title,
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

  ReportTable _exportTable(SourcePerfReport r) {
    final money = r.hasDealValues;
    final t = r.totals;
    return ReportTable(
      title: 'Source performance',
      subtitle: '${r.from} to ${r.to}',
      headers: <String>[
        'Source',
        'Leads',
        'Won',
        'Conversion',
        if (money) 'Won value',
      ],
      rows: [
        for (final row in r.rows)
          <String>[
            leadSourceLabel(row.source),
            _grp(row.leads),
            _grp(row.won),
            _convStr(row.conversion),
            if (money) _money(row.wonValue),
          ],
      ],
      footer: <String>[
        'Total',
        _grp(t.leads),
        _grp(t.won),
        _convStr(t.conversion),
        if (money) _money(t.wonValue),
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
        // The page-level inset is spent once, by the keyed block above this list.
        padding: EdgeInsets.zero,
        children: [
          if (r.rows.isEmpty) ...[
            const SizedBox(height: 48),
            EmptyState(
              title: 'No leads in this period',
              message:
                  'No leads were captured in the selected dates. Try a wider range.',
              actionLabel: 'Change date range',
              onAction: _pickDate,
            ),
          ] else ...[
            _kpiGrid(r),
            const SizedBox(height: AppSpacing.md),
            _caption(),
            const SizedBox(height: AppSpacing.lg),
            _sourceCard(r),
          ],
        ],
      ),
    );
  }

  Widget _kpiGrid(SourcePerfReport r) {
    final t = r.totals;
    return StatGrid(
      spacing: AppSpacing.md,
      children: [
        AttendanceStatCard(
          label: 'Total leads',
          value: _grp(t.leads),
          color: AppColors.primary,
          icon: Icons.groups_outlined,
        ),
        AttendanceStatCard(
          label: 'Won',
          value: _grp(t.won),
          color: AppColors.success,
          icon: Icons.emoji_events_outlined,
        ),
        AttendanceStatCard(
          label: 'Conversion',
          value: _convStr(t.conversion),
          color: AppColors.accentViolet,
          icon: Icons.trending_up_rounded,
        ),
        // Only when the tenant actually records deal values — else this is a wall of ₹0 (Day 119 gate).
        if (r.hasDealValues)
          AttendanceStatCard(
            label: 'Won value',
            value: _money(t.wonValue),
            color: AppColors.tertiary,
            icon: Icons.payments_outlined,
          ),
      ],
    );
  }

  // Explains the two things a founder will otherwise misread: WHY the report's source can differ from
  // the inbox chip (first-touch vs last-touch), and WHY a past period's conversion can rise over time.
  Widget _caption() {
    final colors = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline_rounded, size: 14, color: colors.textTertiary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'First-touch attribution — each lead is credited to the source that originally created it. '
            'Conversion reflects leads’ current status, so a past period can rise over time as older leads close.',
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

  Widget _sourceCard(SourcePerfReport r) {
    final colors = context.colors;
    final children = <Widget>[];
    for (var i = 0; i < r.rows.length; i++) {
      if (i > 0) {
        children.add(
          Divider(height: 1, thickness: 1, color: colors.softBorder),
        );
      }
      children.add(_sourceRow(r.rows[i], r.hasDealValues));
    }
    return AttendanceCard(
      title: 'By source',
      trailing: _countChip('${r.rows.length}'),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  Widget _sourceRow(SourcePerfRow row, bool showValue) {
    final colors = context.colors;
    final color = leadSourceColor(row.source, colors.textSecondary);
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
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: colors.isDark ? 0.22 : 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(leadSourceIcon(row.source), size: 18, color: color),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      leadSourceLabel(row.source),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '${_grp(row.leads)} leads · ${_grp(row.won)} won',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textTertiary,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _convPill(row.conversion),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          _wonBar(row.won, row.leads),
          if (showValue && row.wonValue > 0) ...[
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Icon(
                  Icons.payments_outlined,
                  size: 14,
                  color: colors.textTertiary,
                ),
                const SizedBox(width: 6),
                Text(
                  'Won value',
                  style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
                ),
                const Spacer(),
                Text(
                  _money(row.wonValue),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // A two-segment won-vs-rest bar (green = won). Colour is always paired with the '… won' text above
  // it, so the meaning never rides on colour alone.
  Widget _wonBar(int won, int leads) {
    final colors = context.colors;
    final rest = (leads - won).clamp(0, leads);
    if (leads == 0) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: SizedBox(
          height: 8,
          child: ColoredBox(color: colors.surfaceMuted),
        ),
      );
    }
    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: SizedBox(
        height: 8,
        child: Row(
          children: [
            if (won > 0)
              Expanded(
                flex: won,
                child: const ColoredBox(color: AppColors.success),
              ),
            if (rest > 0)
              Expanded(
                flex: rest,
                child: ColoredBox(color: colors.surfaceMuted),
              ),
          ],
        ),
      ),
    );
  }

  // Conversion pill — shared AppChip graded success (strong) / info (ok) / warning (weak) /
  // neutral (none), with the % text so it reads without relying on colour (§1.2 chip system).
  Widget _convPill(double? c) {
    final variant = c == null || c == 0
        ? AppChipVariant.neutral
        : c >= 20
        ? AppChipVariant.success
        : c >= 10
        ? AppChipVariant.info
        : AppChipVariant.warning;
    return AppChip(label: _convStr(c), variant: variant);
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
              Text(
                label,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
