import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/inr_format.dart';
import '../../core/report_export.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../services/funnel_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/page_header.dart';
import '../../widgets/report_export_button.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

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

/// A percentage as text — '—' (never 'NaN%') when the denominator was 0.
String _pctStr(double? c) {
  if (c == null) return '—';
  return c % 1 == 0 ? '${c.toStringAsFixed(0)}%' : '${c.toStringAsFixed(1)}%';
}

/// The header block — the date pill + Export row. Keyed so a test can measure the inset the user
/// actually sees, not just the one the widget declares.
const Key funnelReportHeaderKey = ValueKey<String>('funnel-report-header');

/// The scrolling body under that header. Same gutter, no top pad — the header already spent it.
const Key funnelReportBodyKey = ValueKey<String>('funnel-report-body');

/// Manager / owner Funnel report (Day 171). Over a chosen IST window, the sales funnel built on
/// customers.lifecycle_stage (the Pipeline kanban's source of truth): Lead → Opportunity → Customer
/// → Won, each a CUMULATIVE count of leads currently at-or-past it, with step-to-step conversion;
/// 'lost' is shown separately as leakage. Counts come pre-rolled from `GET /v1/reports/funnel`. The
/// Won step reconciles exactly with the Won KPI. Role-gated by the router redirect + the backend
/// route (super_admin / admin = whole tenant).
///
/// PAGE GUTTER — the shared workforce body contract (`D-401`), from Insight › Funnel Desktop
/// `105:564` / DARK `107:3736`, Tablet `107:1702`, Mobile `107:2826` / DARK `107:4395`. The header
/// block takes `context.workforceHeaderPadding` and the scrolling body `context.workforceBodyPadding`,
/// both banded by `anvBandFor` (320-599 / 600-1023 / 1024+) rather than by `Responsive`, whose single
/// edge is 900. The two disagree at 700 and at 1000: the page used to take the app-wide compact
/// header inset above and a flat 24 below, so a 700px window was given a phone's numbers and a
/// 1000px window a desktop's, where the contract asks for one tablet answer across both.
class FunnelReportPage extends StatefulWidget {
  const FunnelReportPage({super.key, this.api});

  /// Test seam: an injected [FunnelApi] (else resolved from the provider tree).
  final FunnelApi? api;

  @override
  State<FunnelReportPage> createState() => _FunnelReportPageState();
}

class _FunnelReportPageState extends State<FunnelReportPage> {
  FunnelApi get _api => widget.api ?? context.read<FunnelApi>();

  late DateTimeRange _range;
  FunnelReport? _report;
  bool _loading = true;
  String? _error;
  int _reqId =
      0; // monotonic guard so an out-of-order response never paints (a slow request resolving late)

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final end = DateTime(now.year, now.month, now.day);
    // Default to the last 90 days — a won deal is low-frequency, so a quarter is the smallest window
    // that reliably shows a non-zero conversion story (current-month would often read 0).
    _range = DateTimeRange(
      start: end.subtract(const Duration(days: 89)),
      end: end,
    );
    _load();
  }

  /// [keepPainted] (a date change with data already on screen) swaps the new report in without a
  /// loader flash; the first load shows [BrandLoadingView].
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
      if (!mounted || reqId != _reqId) {
        return; // a newer request superseded this one
      }
      setState(() {
        _report = r;
        _loading = false;
        _error = null;
      });
    } on DioException catch (_) {
      if (!mounted || reqId != _reqId) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the report. Please try again.';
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
      // Floor at 365 days back so a picked span can never exceed the backend's 366-day cap.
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
      title: 'Funnel',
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
      if (r != null && r.total > 0)
        ReportExportButton(
          buildTable: () => _exportTable(r),
          filenameBase: 'funnel-${r.from}_to_${r.to}',
        ),
    ];
    if (actions.isEmpty) return const SizedBox.shrink();
    return Padding(
      key: funnelReportHeaderKey,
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

  ReportTable _exportTable(FunnelReport r) => ReportTable(
    title: 'Funnel report',
    subtitle:
        '${r.from} to ${r.to}  ·  ${_grp(r.total)} leads · ${_grp(r.won)} won · ${_pctStr(r.conversion)} conversion',
    headers: const ['Stage', 'Reached', '% of entry', 'Step conversion'],
    rows: [
      for (final s in r.steps)
        [
          s.name,
          _grp(s.reached),
          _pctStr(s.pctOfTop),
          s.stepConversion == null ? '—' : _pctStr(s.stepConversion),
        ],
    ],
    footer: r.lost > 0 ? ['Lost (leakage)', _grp(r.lost), '—', '—'] : null,
  );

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
        key: funnelReportBodyKey,
        // Same gutter as the header, 0 at the top: the header block's bottom pad IS the section gap
        // between the two, so a top pad here would spend it twice.
        padding: context.workforceBodyPadding,
        children: [
          if (r.total == 0) ...[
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
            _caption(r),
            const SizedBox(height: AppSpacing.lg),
            _funnelCard(r),
          ],
        ],
      ),
    );
  }

  Widget _kpiGrid(FunnelReport r) {
    return StatGrid(
      spacing: AppSpacing.md,
      children: [
        AttendanceStatCard(
          label: 'Total leads',
          value: _grp(r.total),
          color: AppColors.primary,
          icon: Icons.groups_outlined,
        ),
        AttendanceStatCard(
          label: 'Won',
          value: _grp(r.won),
          color: AppColors.success,
          icon: Icons.emoji_events_outlined,
        ),
        AttendanceStatCard(
          label: 'Conversion',
          value: _pctStr(r.conversion),
          color: AppColors.accentViolet,
          icon: Icons.trending_up_rounded,
        ),
        if (r.hasDealValues)
          AttendanceStatCard(
            label: 'Won value',
            value: formatCompactMoney(r.wonValue),
            color: AppColors.tertiary,
            icon: Icons.payments_outlined,
          ),
      ],
    );
  }

  // Explains the funnel's two non-obvious properties: it counts CURRENT position (cumulative), and a
  // past period's conversion can rise over time as captured leads keep progressing.
  Widget _caption(FunnelReport r) {
    final colors = context.colors;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline_rounded, size: 14, color: colors.textTertiary),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            'Each step counts leads currently at or past that stage. Conversion is point-in-time, so a past '
            'period can rise later as captured leads progress.',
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

  Widget _funnelCard(FunnelReport r) {
    final children = <Widget>[];
    for (var i = 0; i < r.steps.length; i++) {
      children.add(_funnelStep(r.steps[i], i));
    }
    return AttendanceCard(
      title: 'By stage',
      trailing: r.lost > 0 ? _lostChip(r.lost) : null,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.md,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: children,
      ),
    );
  }

  // One funnel step: name + reached count + % of the funnel top, a proportional bar (the narrowing
  // funnel shape), and — from the 2nd step on — the drop-off vs the previous step.
  Widget _funnelStep(FunnelStep s, int index) {
    final colors = context.colors;
    final isWon = s.stageType == 'won';
    final color = isWon ? AppColors.success : AppColors.primary;
    final widthFactor = ((s.pctOfTop ?? 0) / 100).clamp(0.0, 1.0);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  s.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                _grp(s.reached),
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                _pctStr(s.pctOfTop),
                style: TextStyle(color: colors.textTertiary, fontSize: 12),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // The proportional bar. The track is the full width; the fill is pct-of-top — so the bars
          // step DOWN in width and the column reads as a funnel narrowing toward Won.
          ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            child: SizedBox(
              height: 14,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: ColoredBox(color: colors.surfaceMuted),
                  ),
                  FractionallySizedBox(
                    alignment: Alignment.centerLeft,
                    widthFactor: widthFactor == 0
                        ? 0.012
                        : widthFactor, // hairline so a 0% step still shows
                    child: ColoredBox(
                      color: color.withValues(alpha: colors.isDark ? 0.85 : 1),
                    ),
                  ),
                ],
              ),
            ),
          ),
          if (index > 0 && s.stepConversion != null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Icon(
                  Icons.subdirectory_arrow_right_rounded,
                  size: 13,
                  color: colors.textTertiary,
                ),
                const SizedBox(width: 4),
                Flexible(
                  child: Text(
                    '${_pctStr(s.stepConversion)} of previous step',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: colors.textTertiary, fontSize: 11),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  // Leakage chip — how many cohort leads are marked lost (not part of the ladder). Danger variant of
  // the shared AppChip (§1.2 chip system), icon-paired so meaning never rides on colour alone.
  Widget _lostChip(int lost) => AppChip(
    label: '${_grp(lost)} lost',
    variant: AppChipVariant.danger,
    icon: Icons.trending_down_rounded,
  );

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
