import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/attendance_status.dart';
import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/snackbars.dart';
import '../core/nav_source.dart';
import '../core/theme.dart';
import '../models/attendance_month.dart';
import '../models/correction.dart';
import '../services/attendance_api.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'brand_loading_view.dart';
import 'correction_request_dialog.dart';
import 'empty_state.dart';

const _months = [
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

const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// The employee attendance calendar + month summary, extracted so it can be hosted both
/// as a full page (`MyAttendancePage`) and embedded as the right-hand panel of the punch
/// screen on wide layouts. Owns its own month state + fetch; never assumes a Scaffold.
///
/// Self mode (the default) renders the caller's own month via `myMonth` and surfaces the
/// self-service shortcuts (corrections + leave cards, and the day-sheet "Request correction"
/// CTA). Admin/manager hosts (the Employee 360 Attendance tab) instead pass [userId] +
/// an injected [fetchMonth] (e.g. `fetchUserMonth`) with [showSelfActions] `false` to view
/// another employee's month read-only — no self-action affordances and no corrections fetch.
class AttendanceHistoryView extends StatefulWidget {
  const AttendanceHistoryView({
    super.key,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.maxWidth = 760,
    this.showHeader = false,
    this.userId,
    this.fetchMonth,
    this.showSelfActions = true,
  });

  /// Outer scroll padding.
  final EdgeInsets padding;

  /// The content is centred and clamped to this width.
  final double maxWidth;

  /// When true (embedded, no AppBar) a compact "My attendance" title is shown on top.
  final bool showHeader;

  /// The employee whose month is being viewed. `null` (the default) = the signed-in caller's
  /// own attendance; when set, the view is showing someone else (an admin/manager drill-in)
  /// and the self-service affordances are suppressed.
  final String? userId;

  /// The month fetcher (`'YYYY-MM'` → [AttendanceMonth]). Defaults to the caller's own
  /// `AttendanceApi.myMonth`; admin hosts inject `fetchUserMonth(userId, month)`.
  final Future<AttendanceMonth> Function(String month)? fetchMonth;

  /// Whether to show the caller's self-service affordances: the corrections + "my leave"
  /// entry cards, the in-sheet "Request correction" CTA, and the best-effort corrections
  /// fetch. `false` for read-only views of another employee.
  final bool showSelfActions;

  @override
  State<AttendanceHistoryView> createState() => _AttendanceHistoryViewState();
}

class _AttendanceHistoryViewState extends State<AttendanceHistoryView> {
  late DateTime _month;
  AttendanceMonth? _data;
  bool _loading = true;
  String? _error;
  bool _didInit = false;

  // Record ids with an OPEN correction (pending/branch_approved) → a "pending" pill
  // replaces the CTA. Advisory (the DB unique index is the real guard); loaded best-effort.
  Set<String> _openCorrections = {};
  CorrectionCap? _cap;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final now = DateTime.now();
    _month = DateTime(now.year, now.month);
    _fetch();
  }

  String get _monthParam =>
      '${_month.year}-${_month.month.toString().padLeft(2, '0')}';

  bool get _atCurrentMonth {
    final now = DateTime.now();
    return _month.year == now.year && _month.month == now.month;
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      // Default to the caller's own month; an admin/manager host injects a fetcher bound to
      // the target employee (`fetchUserMonth`). Both return the same [AttendanceMonth] shape.
      final fetch = widget.fetchMonth ?? context.read<AttendanceApi>().myMonth;
      final data = await fetch(_monthParam);
      if (!mounted) return;
      setState(() {
        _data = data;
        _loading = false;
      });
      // Corrections are a self-only affordance — never pull (or expose) them when viewing
      // someone else's attendance.
      if (widget.showSelfActions) _loadCorrections();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load your attendance. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your attendance. Please try again.';
      });
    }
  }

  // Best-effort: pull the caller's open corrections so the day sheet can show a "pending"
  // pill (and the live cap) — a failure here never breaks the calendar.
  Future<void> _loadCorrections() async {
    try {
      final mine = await context.read<AttendanceApi>().myCorrections();
      if (!mounted) return;
      setState(() {
        _openCorrections = mine.corrections
            .where((c) => c.isPending || c.isBranchApproved)
            .map((c) => c.attendanceRecordId)
            .toSet();
        _cap = mine.cap;
      });
    } catch (_) {
      // Corrections are advisory — the calendar works without them.
    }
  }

  void _shiftMonth(int delta) {
    final next = DateTime(_month.year, _month.month + delta);
    final current = DateTime(DateTime.now().year, DateTime.now().month);
    if (next.isAfter(current)) return;
    setState(() => _month = next);
    _fetch();
  }

  static String _key(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

  static String _fmtTime(DateTime date) {
    final hour = date.hour == 0
        ? 12
        : (date.hour > 12 ? date.hour - 12 : date.hour);
    return '$hour:${date.minute.toString().padLeft(2, '0')} ${date.hour < 12 ? 'AM' : 'PM'}';
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _retry(_error!);
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: widget.padding,
        children: [
          Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: widget.maxWidth),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (widget.showHeader) ...[
                    _inlineHeader(),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  // Self-service shortcuts: only the signed-in caller can act on their own
                  // corrections + leave, so an admin/manager drill-in hides both cards.
                  if (widget.showSelfActions) ...[
                    _correctionsEntry(),
                    const SizedBox(height: AppSpacing.md),
                    _leaveEntry(),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  _monthBar(),
                  const SizedBox(height: AppSpacing.lg),
                  if ((_data?.records ?? const []).isEmpty)
                    _emptyMonth()
                  else ...[
                    _calendar(),
                    const SizedBox(height: AppSpacing.md),
                    _legend(),
                    const SizedBox(height: AppSpacing.xl),
                    _summaryCard(_data!.summary),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _inlineHeader() => Row(
    children: [
      _accentIconWell(Icons.event_note_rounded, dimension: 34, iconSize: 19),
      const SizedBox(width: AppSpacing.sm),
      Expanded(
        child: Text(
          'My attendance',
          style: TextStyle(
            color: context.colors.textPrimary,
            fontWeight: FontWeight.w800,
            fontSize: 16,
            letterSpacing: 0,
          ),
        ),
      ),
    ],
  );

  Widget _accentIconWell(
    IconData icon, {
    double dimension = 40,
    double iconSize = 20,
  }) {
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final surface = clay.semanticSurface(AppColors.primary, strong: true);
    return Container(
      width: dimension,
      height: dimension,
      alignment: Alignment.center,
      decoration: clayEnabled
          ? BoxDecoration(
              color: surface,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: clay.semanticBorder(AppColors.primary)),
            )
          : BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
      child: Icon(
        icon,
        size: iconSize,
        color: clayEnabled
            ? clay.semanticInk(AppColors.primary, background: surface)
            : AppColors.primary,
      ),
    );
  }

  Widget _monthBar() {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(compact: true)
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: AppShadow.sm,
            ),
      child: Row(
        children: [
          _monthNav(
            tooltip: 'Previous month',
            icon: Icons.chevron_left_rounded,
            onPressed: () => _shiftMonth(-1),
          ),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_months[_month.month - 1]} ${_month.year}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: context.sectionTitleSize,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  _atCurrentMonth ? 'Current month' : 'Attendance archive',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          _monthNav(
            tooltip: 'Next month',
            icon: Icons.chevron_right_rounded,
            onPressed: _atCurrentMonth ? null : () => _shiftMonth(1),
          ),
        ],
      ),
    );
  }

  Widget _monthNav({
    required String tooltip,
    required IconData icon,
    required VoidCallback? onPressed,
  }) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final activeSurface = clay.semanticSurface(AppColors.primary, strong: true);
    return Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 42,
        height: 42,
        child: IconButton(
          onPressed: onPressed,
          icon: Icon(icon),
          style: IconButton.styleFrom(
            backgroundColor: clayEnabled
                ? activeSurface
                : AppColors.primary.withValues(alpha: 0.08),
            disabledBackgroundColor: colors.surfaceMuted,
            foregroundColor: clayEnabled
                ? clay.semanticInk(AppColors.primary, background: activeSurface)
                : AppColors.primary,
            disabledForegroundColor: colors.hintText,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
          ),
        ),
      ),
    );
  }

  Widget _emptyMonth() => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.xxl),
    child: EmptyState(
      title: 'No attendance for ${_months[_month.month - 1]}',
      message: 'Your punches will show up here once you start clocking in.',
    ),
  );

  Widget _calendar() {
    final month = _data;
    final byDate = month?.byDate ?? const {};
    final daysInMonth = DateTime(_month.year, _month.month + 1, 0).day;
    final leading = (DateTime(_month.year, _month.month, 1).weekday - 1) % 7;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);

    final cells = <Widget>[
      for (var i = 0; i < leading; i++) const SizedBox.shrink(),
    ];
    for (var day = 1; day <= daysInMonth; day++) {
      final date = DateTime(_month.year, _month.month, day);
      final ymd = _key(date);
      final record = byDate[ymd];
      // For a date with NO attendance row, overlay a holiday (preferred) or an
      // approved-leave span so the cell still reads at a glance and stays tappable.
      final holiday = record == null ? month?.holidayByDate[ymd] : null;
      final leave = (record == null && holiday == null)
          ? month?.leaveOn(ymd)
          : null;
      cells.add(
        _dayCell(
          day,
          ymd,
          record,
          holiday,
          leave,
          date.isAfter(today),
          date == today,
        ),
      );
    }

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration()
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: context.colors.softBorder),
              boxShadow: AppShadow.sm,
            ),
      child: Column(
        children: [
          const SizedBox(
            height: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(gradient: AppGradients.action),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.md,
              AppSpacing.md,
              AppSpacing.md,
              0,
            ),
            child: Row(
              children: [
                for (final weekday in _weekdays)
                  Expanded(
                    child: Center(
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 5,
                        ),
                        decoration: BoxDecoration(
                          color: AppColors.primary.withValues(alpha: 0.06),
                          borderRadius: BorderRadius.circular(AppRadius.pill),
                        ),
                        child: Text(
                          weekday,
                          style: TextStyle(
                            color: context.colors.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.sm,
              0,
              AppSpacing.sm,
              AppSpacing.sm,
            ),
            child: GridView.count(
              crossAxisCount: 7,
              childAspectRatio: 1.18,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              children: cells,
            ),
          ),
        ],
      ),
    );
  }

  Widget _dayCell(
    int day,
    String ymd,
    AttendanceRecord? record,
    HolidayMark? holiday,
    LeaveSpan? leave,
    bool isFuture,
    bool isToday,
  ) {
    // A real punch record wins; otherwise overlay a holiday or approved-leave span.
    final overlayStatus = record == null
        ? (holiday != null ? 'holiday' : (leave != null ? 'leave' : null))
        : null;
    final style = record != null
        ? AttendanceStatusStyle.of(record.status)
        : (overlayStatus != null
              ? AttendanceStatusStyle.of(overlayStatus)
              : null);
    final colors = context.colors;
    final color = style?.color;
    final extraCompact = context.screenWidth <= 359;
    final dayInk = context.isHrmsClay && color != null
        ? context.hrmsClay.semanticInk(
            color,
            background: Color.alphaBlend(
              color.withValues(alpha: 0.16),
              context.hrmsClay.porcelain,
            ),
          )
        : color ?? colors.textPrimary;
    final marked = record != null || overlayStatus != null;
    // A future leave/holiday is still informative → keep it tappable (and lit).
    final tappable = !isFuture || overlayStatus != null;
    return Padding(
      padding: const EdgeInsets.all(2.5),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: ValueKey('attendance-day-$ymd'),
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: !tappable
              ? null
              : (record != null
                    ? () => _openDay(record)
                    : () => _openSyntheticDay(ymd, holiday, leave)),
          child: Opacity(
            opacity: isFuture && overlayStatus == null ? 0.4 : 1,
            child: AnimatedContainer(
              duration: AppDuration.hover,
              curve: AppCurve.standard,
              decoration: BoxDecoration(
                // A clearly-visible status tint — late reads amber, present green,
                // half-day blue, absent red, leave teal, holiday violet, etc.
                // (colour key in [_legend]).
                color: color?.withValues(alpha: 0.16) ?? Colors.transparent,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(
                  color: isToday
                      ? AppColors.primary
                      : color?.withValues(alpha: 0.40) ?? colors.softBorder,
                  width: isToday ? 1.5 : 1,
                ),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Text(
                    '$day',
                    style: TextStyle(
                      color: dayInk,
                      fontSize: extraCompact ? 12 : 13,
                      fontWeight: marked || isToday
                          ? FontWeight.w800
                          : FontWeight.w500,
                    ),
                  ),
                  SizedBox(height: extraCompact ? 1 : 3),
                  SizedBox(
                    height: extraCompact ? 5 : 6,
                    child: !marked
                        ? null
                        : Container(
                            width: extraCompact ? 5 : 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: color,
                              shape: BoxShape.circle,
                            ),
                          ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // A compact colour key so each calendar status reads at a glance.
  Widget _legend() {
    const items = [
      ('present', 'Present'),
      ('late', 'Late'),
      ('late_fined', 'Late + fine'),
      ('half_day', 'Half day'),
      ('absent', 'Absent'),
      ('missing_punch_out', 'Missing punch-out'),
      ('leave', 'Leave'),
      ('holiday', 'Holiday'),
      ('weekly_off', 'Weekly off'),
    ];
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.sm,
      alignment: WrapAlignment.center,
      children: [
        for (final (status, label) in items)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: AttendanceStatusStyle.of(status).color,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 5),
              Text(
                label,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
      ],
    );
  }

  Widget _summaryCard(AttendanceSummary summary) {
    final overtime = summary.overtimeMinutes;
    final overtimeLabel = overtime == 0
        ? '0'
        : (overtime < 60
              ? '${overtime}m'
              : '${overtime ~/ 60}h ${overtime % 60}m');
    // Leave can be a half-day (0.5) — render whole numbers without a decimal.
    final leave = summary.leaveDays;
    final leaveLabel = leave == leave.roundToDouble()
        ? leave.toStringAsFixed(0)
        : leave.toStringAsFixed(1);
    final leaveStyle = AttendanceStatusStyle.of('leave');
    final holidayStyle = AttendanceStatusStyle.of('holiday');
    final absentStyle = AttendanceStatusStyle.of('absent');
    final mpStyle = AttendanceStatusStyle.of('missing_punch_out');
    final colors = context.colors;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(tone: HrmsClayTone.mint)
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(
            height: 4,
            child: DecoratedBox(
              decoration: BoxDecoration(gradient: AppGradients.fresh),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'This month',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                LayoutBuilder(
                  builder: (_, constraints) {
                    final wide = constraints.maxWidth >= 520;
                    final itemWidth = wide
                        ? (constraints.maxWidth - AppSpacing.sm) / 2
                        : constraints.maxWidth;
                    return Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.sm,
                      children: [
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Present',
                            '${summary.presentDays}',
                            AppColors.success,
                            Icons.check_circle_outline_rounded,
                          ),
                        ),
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Late',
                            '${summary.lateDays}',
                            AppColors.warning,
                            Icons.schedule_rounded,
                          ),
                        ),
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Half day',
                            '${summary.halfDays}',
                            AppColors.primary,
                            Icons.timelapse_rounded,
                          ),
                        ),
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Overtime',
                            overtimeLabel,
                            AppColors.secondary,
                            Icons.add_alarm_rounded,
                          ),
                        ),
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Leave',
                            leaveLabel,
                            leaveStyle.color,
                            leaveStyle.icon,
                          ),
                        ),
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Holiday',
                            '${summary.holidayDays}',
                            holidayStyle.color,
                            holidayStyle.icon,
                          ),
                        ),
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Absent (so far)',
                            '${summary.absentDays}',
                            absentStyle.color,
                            absentStyle.icon,
                          ),
                        ),
                        if (summary.missingPunchOutDays > 0)
                          SizedBox(
                            width: itemWidth,
                            child: _summaryStat(
                              'Missing punch-out',
                              '${summary.missingPunchOutDays}',
                              mpStyle.color,
                              mpStyle.icon,
                            ),
                          ),
                        SizedBox(
                          width: itemWidth,
                          child: _summaryStat(
                            'Total fine',
                            '₹${summary.totalFine}',
                            AppColors.error,
                            Icons.currency_rupee_rounded,
                          ),
                        ),
                      ],
                    );
                  },
                ),
                if (_summaryCaption(summary) case final caption?) ...[
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    caption,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 11.5,
                      height: 1.35,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  // One reassuring caption under the stat grid (never two competing lines): the "Absent
  // counts working days up to today" note wins when there are absences — so a mid-month
  // employee doesn't read a red "Absent 18" as an accusation. Otherwise, when there's no
  // leave/holiday to explain the grid, fall back to the plain recorded-days count.
  String? _summaryCaption(AttendanceSummary summary) {
    if (summary.missingPunchOutDays > 0) {
      return 'Missing punch-out days are unpaid until corrected — open the day and request a correction.';
    }
    if (summary.absentDays > 0) {
      return 'Absent counts working days up to today.';
    }
    if (summary.leaveDays + summary.holidayDays == 0) {
      return '${summary.recordedDays} day${summary.recordedDays == 1 ? '' : 's'} recorded this month.';
    }
    return null;
  }

  Widget _summaryStat(String label, String value, Color color, IconData icon) {
    final valueInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            color,
            background: Color.alphaBlend(
              color.withValues(alpha: 0.10),
              context.hrmsClay.mint,
            ),
          )
        : color;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        children: [
          Container(
            width: 30,
            height: 30,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(icon, color: Colors.white, size: 17),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: valueInk,
                    fontSize: context.prominentValueSize,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _openDay(AttendanceRecord record) async {
    final style = AttendanceStatusStyle.of(record.status);
    final closedDay =
        record.status == 'weekly_off' ||
        record.status == 'holiday' ||
        record.status == 'leave';
    final requestCorrection = await showAppFormDialog<bool>(
      context,
      child: Builder(
        builder: (dialogContext) => _dayDetailHost(
          dialogContext,
          detailKey: const ValueKey('attendance-day-detail'),
          date: record.date,
          style: style,
          details: closedDay
              ? [_detailRow(Icons.info_outline_rounded, 'Day', style.label)]
              : [
                  _detailRow(
                    Icons.login_rounded,
                    'Punched in',
                    record.punchInAt != null
                        ? _fmtTime(record.punchInAt!.toLocal())
                        : '-',
                  ),
                  _detailRow(
                    Icons.logout_rounded,
                    'Punched out',
                    record.punchOutAt != null
                        ? _fmtTime(record.punchOutAt!.toLocal())
                        : 'Not punched out',
                  ),
                  if (record.workedMinutes != null && record.workedMinutes! > 0)
                    _detailRow(
                      Icons.timelapse_rounded,
                      'Worked',
                      _duration(record.workedMinutes!),
                    ),
                  if ((record.breakMinutesActual ?? 0) > 0)
                    _detailRow(
                      Icons.local_cafe_rounded,
                      'Break',
                      _duration(record.breakMinutesActual!),
                    ),
                  if ((record.overtimeMinutes ?? 0) > 0)
                    _detailRow(
                      Icons.add_alarm_rounded,
                      'Overtime',
                      _duration(record.overtimeMinutes!),
                    ),
                  if (record.punchInDistanceM != null)
                    _detailRow(
                      Icons.place_outlined,
                      'Location',
                      '${record.punchInDistanceM}m from branch'
                          '${record.punchInWithinGeofence == true ? ' - within geofence' : ''}',
                    ),
                  if (record.hasFine)
                    _detailRow(
                      Icons.currency_rupee_rounded,
                      'Late fee',
                      '₹${record.lateFineAmount}',
                    ),
                ],
          // The correction action remains self-only. Returning a typed result
          // closes this detail host before the correction form is opened.
          footer: !closedDay && widget.showSelfActions
              ? _correctionAffordance(
                  record,
                  onRequest: () => Navigator.of(dialogContext).pop(true),
                )
              : null,
        ),
      ),
    );
    if (requestCorrection == true && mounted) {
      await _requestCorrection(record);
    }
  }

  // The day-sheet for a date with NO punch record that is overlaid as a holiday or an
  // approved-leave span. A holiday/leave day has nothing to correct, so the punch In/Out
  // rows and the "Request correction" CTA are suppressed.
  Future<void> _openSyntheticDay(
    String ymd,
    HolidayMark? holiday,
    LeaveSpan? leave,
  ) async {
    final status = holiday != null ? 'holiday' : 'leave';
    final style = AttendanceStatusStyle.of(status);
    final String detail;
    if (holiday != null) {
      detail = holiday.name.isNotEmpty
          ? 'Holiday · ${holiday.name}'
          : 'Holiday';
    } else {
      final key = leave?.leaveTypeKey ?? '';
      final half = (leave?.isHalfDay ?? false)
          ? ' · half day${(leave?.halfDaySession ?? '').isNotEmpty ? ' ${leave!.halfDaySession}' : ''}'
          : '';
      detail = '${key.isNotEmpty ? 'On leave · $key' : 'On leave'}$half';
    }
    await showAppFormDialog<void>(
      context,
      child: Builder(
        builder: (dialogContext) => _dayDetailHost(
          dialogContext,
          detailKey: const ValueKey('attendance-synthetic-day-detail'),
          date: ymd,
          style: style,
          details: [_detailRow(Icons.info_outline_rounded, 'Day', detail)],
        ),
      ),
    );
  }

  Widget _dayDetailHost(
    BuildContext dialogContext, {
    required Key detailKey,
    required String date,
    required AttendanceStatusStyle style,
    required List<Widget> details,
    Widget? footer,
  }) {
    final colors = dialogContext.colors;
    final clayEnabled = dialogContext.isHrmsClay;
    final iconSurface = clayEnabled
        ? dialogContext.hrmsClay.semanticSurface(style.color, strong: true)
        : style.color.withValues(alpha: 0.14);
    final styleInk = clayEnabled
        ? dialogContext.hrmsClay.semanticInk(
            style.color,
            background: iconSurface,
          )
        : style.color;
    return Column(
      key: detailKey,
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 4,
          child: DecoratedBox(decoration: BoxDecoration(color: style.color)),
        ),
        Flexible(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: iconSurface,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: clayEnabled
                            ? Border.all(
                                color: dialogContext.hrmsClay.semanticBorder(
                                  style.color,
                                ),
                              )
                            : null,
                      ),
                      child: Icon(style.icon, color: styleInk, size: 22),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        date,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xs),
                    Flexible(child: _statusPill(style.label, style.color)),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded),
                      color: colors.textSecondary,
                      onPressed: () => Navigator.of(dialogContext).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                ...details,
              ],
            ),
          ),
        ),
        if (footer != null)
          HrmsClayControlBar(
            fallbackBorderColor: colors.border,
            padding: const EdgeInsets.all(AppSpacing.md),
            child: footer,
          ),
      ],
    );
  }

  // The day-sheet correction affordance: a pending pill if an open correction exists, an
  // honest message when there's nothing to correct or the cap is hit, else the CTA.
  Widget _correctionAffordance(
    AttendanceRecord record, {
    required VoidCallback onRequest,
  }) {
    final clayBackground = context.isHrmsClay
        ? context.hrmsClay.semanticSurface(
            AttendanceStatusStyle.of(record.status).color,
          )
        : null;
    if (_openCorrections.contains(record.id)) {
      return _affordanceInfo(
        Icons.pending_actions_rounded,
        AppColors.primary,
        'Correction request pending.',
        clayBackground: clayBackground,
      );
    }
    final hasPunch = record.punchInAt != null || record.punchOutAt != null;
    if (record.id.isEmpty || !hasPunch) {
      return _affordanceInfo(
        Icons.info_outline_rounded,
        context.colors.textSecondary,
        'This day has no punch to correct — contact your admin.',
        clayBackground: clayBackground,
      );
    }
    final cap = _cap;
    if (cap != null && cap.atLimit) {
      return _affordanceInfo(
        Icons.block_rounded,
        AppColors.error,
        'Monthly correction limit reached (${cap.used} of ${cap.max}). Try again next month.',
        clayBackground: clayBackground,
      );
    }
    return Align(
      alignment: Alignment.centerLeft,
      child: AppButton(
        label: 'Request correction',
        icon: Icons.edit_calendar_rounded,
        variant: AppButtonVariant.secondary,
        keepLabelOnMobile: true,
        onPressed: onRequest,
      ),
    );
  }

  Widget _affordanceInfo(
    IconData icon,
    Color color,
    String text, {
    Color? clayBackground,
  }) {
    final foreground = clayBackground == null
        ? color
        : context.hrmsClay.semanticInk(
            color,
            background: Color.alphaBlend(
              color.withValues(alpha: 0.08),
              clayBackground,
            ),
          );
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Row(
        children: [
          Icon(icon, size: 16, color: foreground),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: TextStyle(
                color: foreground,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _requestCorrection(AttendanceRecord record) async {
    final cap = await showAppFormDialog<CorrectionCap>(
      context,
      child: CorrectionRequestDialog(record: record, cap: _cap),
    );
    if (!mounted) return;
    if (cap != null) {
      AppSnack.success(
        context,
        "We'll notify you when it's reviewed.",
        title: 'Correction requested',
      );
      await _fetch(); // re-derives the open-set → the day now shows the pending pill
    }
  }

  // A tappable entry to the employee's correction-request list — shown above the calendar
  // on BOTH the full-page and the punch-screen-embedded variants (discoverable everywhere).
  Widget _correctionsEntry() {
    final colors = context.colors;
    final pending = _openCorrections.length;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => context.push('/app/attendance/corrections'),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: context.isHrmsClay
              ? context.hrmsClay.raisedDecoration(accent: AppColors.primary)
              : BoxDecoration(
                  gradient: context.colors.isDark
                      ? null
                      : AppGradients.surfaceSheen,
                  color: context.colors.isDark ? context.colors.surface : null,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(color: colors.softBorder),
                  boxShadow: AppShadow.sm,
                ),
          child: Row(
            children: [
              _accentIconWell(Icons.fact_check_outlined),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'My correction requests',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Request + track punch fixes',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              if (pending > 0)
                Container(
                  margin: const EdgeInsets.only(right: 6),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 3,
                  ),
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                  ),
                  child: Text(
                    '$pending pending',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              Icon(Icons.chevron_right_rounded, color: colors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  // A tappable entry to the employee's leave hub (apply + track time off) — sits directly
  // beside the corrections entry on BOTH the full-page and punch-screen-embedded variants,
  // since the leave nav tile is deferred and these cards are the only desktop way in.
  Widget _leaveEntry() {
    final colors = context.colors;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        // Leave history is a canonical nav leaf — the validated source renders
        // the shared back icon only for this widget-opened context (§4.7).
        // Push the leaf route directly: the bare `/app/leave` redirect would
        // strip the `?source=` query.
        onTap: () =>
            context.push(withNavSource('/app/leave/history', 'attendance')),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: Container(
          padding: const EdgeInsets.all(AppSpacing.md),
          decoration: context.isHrmsClay
              ? context.hrmsClay.raisedDecoration(accent: AppColors.primary)
              : BoxDecoration(
                  gradient: context.colors.isDark
                      ? null
                      : AppGradients.surfaceSheen,
                  color: context.colors.isDark ? context.colors.surface : null,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(color: colors.softBorder),
                  boxShadow: AppShadow.sm,
                ),
          child: Row(
            children: [
              _accentIconWell(Icons.event_available_outlined),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      'My leave',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14.5,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Apply & track your time off',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded, color: colors.textSecondary),
            ],
          ),
        ),
      ),
    );
  }

  Widget _statusPill(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 5,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: color.withValues(alpha: 0.22)),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w800,
          fontSize: 12,
        ),
      ),
    );
  }

  static String _duration(int minutes) =>
      minutes < 60 ? '${minutes}m' : '${minutes ~/ 60}h ${minutes % 60}m';

  Widget _detailRow(IconData icon, String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        children: [
          Container(
            width: 28,
            height: 28,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: AppColors.primary.withValues(alpha: 0.07),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: Icon(icon, size: 15, color: colors.textSecondary),
          ),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 96,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _retry(String message) => DecoratedBox(
    decoration: BoxDecoration(
      gradient: context.colors.isDark ? null : AppGradients.pageWash,
      color: context.colors.isDark ? context.colors.canvas : null,
    ),
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: 40),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: TextButton.icon(
            onPressed: _fetch,
            icon: const Icon(Icons.refresh_rounded),
            label: const Text('Retry'),
          ),
        ),
      ],
    ),
  );
}
