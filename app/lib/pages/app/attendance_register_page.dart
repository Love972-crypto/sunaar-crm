import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/attendance_register_filters.dart';
import '../../core/attendance_status.dart';
import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/report_export.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/attendance_register.dart';
import '../../models/shift.dart';
import '../../services/attendance_api.dart';
import '../../services/shift_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_download_button.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_multi_select.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_table_pagination_footer.dart';
import '../../widgets/app_table_styles.dart';
import '../../widgets/app_time_picker_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

/// Attendance register view mode: the daily muster (one row per employee-day)
/// vs a per-employee monthly **summary** (Present/Half/Absent/Leave totals) —
/// the summary directly answers "how many days is each employee present".
enum _RegisterView { daily, summary }

/// The page-level header inset. Carries `context.workforceHeaderPadding` — the
/// W4 workforce body contract (`D-401`, Attendance register Desktop `504:2439` /
/// DARK `504:2679`): the `Content` node pads 28 across and 24 down at gap 16 on
/// tablet and desktop alike, 16/16 at gap 12 on a phone.
///
/// Keyed because the number is banded by `anvBandFor` (edges 600 and 1024) while
/// everything this page used to inherit — `AttendanceContent`'s app-wide
/// `isCompact ? 16 : 24` — bands on 900. Tests read the inset through this key.
const Key attendanceRegisterHeaderKey = ValueKey<String>(
  'attendance-register-header',
);

String _formatDayCount(num value) {
  final rounded = value.roundToDouble();
  if ((value.toDouble() - rounded).abs() < 0.000001) {
    return rounded.toInt().toString();
  }
  return value
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

/// AttendanceRegisterPage (HRMS Phase 2 · Day 3) — the all-team muster: an
/// employee × calendar-day matrix of attendance codes (FD/HD/A/WO/LWP/H) for a
/// date range, defaulting to the current calendar month ("June ka muster").
///
/// It consumes the Day-1 backend (`GET /v1/attendance/register`) via the Day-2
/// `AttendanceApi.register` + `musterCodeStyle` adapter — NO backend or adapter
/// work here. Unlike a live roster it is a date-range SNAPSHOT, so it does **not**
/// poll (no Timer.periodic / enablePolling).
///
/// Layout splits on width (the §6.4 mobile-no-horizontal-scroll lock):
///   • ≥1024 (large screen): a frozen name+code first column + one tinted code cell per
///     day, scrolled horizontally INSIDE a bounded [AttendanceContent], with a
///     shared vertical scroll controller syncing the frozen column to the grid.
///   • <1024 (phone/tablet/small window): the MANDATORY per-employee summary list
///     with tap-to-expand day grid — there is NO page-level horizontal scroll.
///
/// Admin/super_admin load all branches by default; a manager is force-scoped
/// server-side. A `range_too_large`
/// (>62 days) reply shows an inline "pick a shorter range" hint, not the error view.
class AttendanceRegisterPage extends StatefulWidget {
  const AttendanceRegisterPage({
    super.key,
    this.filterController,
    this.initialFrom,
    this.initialTo,
  });

  /// Optional parent/test owner for the one shared search/filter predicate.
  /// Production creates and disposes its own controller.
  final ValueNotifier<AttendanceRegisterFilterState>? filterController;

  /// Pins the month the page opens on. Production leaves both null and the page
  /// defaults to the current calendar month, which is what HR expects.
  ///
  /// A VISUAL GOLDEN CANNOT LIVE WITH THAT DEFAULT. The captured image contains
  /// the range chip, so `attendance-register-1024-light-table.png` went red the
  /// moment the month rolled over — and it had been red so long that "2489 pass
  /// / 1 fail" became the suite's normal state, which is exactly how the second
  /// failure goes unnoticed. Pinning the range makes that image stable forever.
  ///
  /// It also makes it HONEST: the golden showed a chip reading `01-Sep-2026 –
  /// 30-Sep-2026` above rows dated `01-Jun`, because the sample register is June
  /// and only the chip followed the wall clock.
  final DateTime? initialFrom;
  final DateTime? initialTo;

  @override
  State<AttendanceRegisterPage> createState() => _AttendanceRegisterPageState();
}

class _AttendanceRegisterPageState extends State<AttendanceRegisterPage> {
  AttendanceRegister? _register;
  bool _loading = true;
  String? _error;
  String? _errorCode;
  bool _didInit = false;
  bool _exporting = false;
  _RegisterView _view = _RegisterView.daily;
  // Bumped on every successful fetch so the summary table (AppPagedDataTable)
  // re-fetches on pull-to-refresh even when the employee count is unchanged.
  int _registerVersion = 0;

  late DateTime _from;
  late DateTime _to;

  final TextEditingController _searchController = TextEditingController();
  final GlobalKey<_RegisterRowsSurfaceState> _registerRowsKey =
      GlobalKey<_RegisterRowsSurfaceState>();
  late final ValueNotifier<AttendanceRegisterFilterState> _filterController;
  late final bool _ownsFilterController;
  List<Shift> _shifts = const [];
  bool _shiftsLoaded = false;

  bool _canEdit = false; // super_admin / admin / manager → may edit row drawer

  @override
  void initState() {
    super.initState();
    _ownsFilterController = widget.filterController == null;
    _filterController =
        widget.filterController ??
        ValueNotifier<AttendanceRegisterFilterState>(
          const AttendanceRegisterFilterState(),
        );
    _searchController.text = _filterController.value.search;
    // HR thinks in months — default to the current calendar month, unless the
    // caller pinned one (see `initialFrom`).
    final now = DateTime.now();
    _from = widget.initialFrom ?? DateTime(now.year, now.month);
    _to = widget.initialTo ?? DateTime(now.year, now.month + 1, 0);
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _canEdit = role == 'super_admin' || role == 'admin' || role == 'manager';
    _fetch();
  }

  @override
  void dispose() {
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    if (_ownsFilterController) _filterController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    final current = _filterController.value;
    final next = current.copyWith(search: _searchController.text.trim());
    if (next != current) _filterController.value = next;
    if (mounted) setState(() {});
  }

  // ── data ────────────────────────────────────────────────────────────────────
  Future<void> _ensureShiftsLoaded() async {
    if (_shiftsLoaded) return;
    try {
      final page = await context.read<ShiftApi>().list(
        active: true,
        limit: 200,
      );
      if (!mounted) return;
      setState(() {
        _shifts = page.items;
        _shiftsLoaded = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _shiftsLoaded = true);
    }
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
      _errorCode = null;
    });
    try {
      final reg = await context.read<AttendanceApi>().register(
        from: _ymd(_from),
        to: _ymd(_to),
      );
      if (!mounted) return;
      setState(() {
        _register = reg;
        _loading = false;
        _registerVersion++;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      setState(() {
        _loading = false;
        _errorCode = code;
        // range_too_large is NOT an error view — it's an inline nudge (see _body).
        _error = code == 'range_too_large'
            ? null
            : (code == 'no_branch_assigned'
                  ? 'You are not assigned to a branch yet. Ask your admin to set your branch.'
                  : (e.type == DioExceptionType.connectionError
                        ? 'Could not reach the server. Check your connection and retry.'
                        : 'Could not load the muster. Please try again.'));
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the muster. Please try again.';
      });
    }
  }

  Future<void> _exportCsv() async {
    if (_exporting) return;
    // WYSIWYG: export matches the active view — the per-employee summary in
    // Summary, the per-day muster in Daily.
    final isSummary = _view == _RegisterView.summary;
    final filters = _filterController.value;
    final table = isSummary
        ? _summaryExportTable()
        : buildAttendanceRegisterExportTable(
            rangeLabel: _rangeLabel,
            rows: _exportRows,
            filters: filters,
          );
    if (table.rows.isEmpty) {
      AppSnack.warning(context, 'No matching attendance records to download.');
      return;
    }
    setState(() => _exporting = true);
    try {
      await saveReport(
        table: table,
        format: ReportExportFormat.csv,
        filename: attendanceRegisterExportFilename(
          from: _ymd(_from),
          to: _ymd(_to),
          filtered: filters.hasConstraints,
          summary: isSummary,
        ),
      );
      if (mounted) {
        AppSnack.success(
          context,
          isSummary
              ? 'Downloaded attendance summary for $_rangeLabel.'
              : 'Downloaded muster for $_rangeLabel.',
        );
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  /// Per-employee monthly summary CSV (matches the on-screen Summary view).
  ReportTable _summaryExportTable() {
    return ReportTable(
      title: 'Attendance summary',
      subtitle: _rangeLabel,
      headers: const [
        'Emp code',
        'Employee',
        'Branch',
        'Present',
        'Half',
        'Absent',
        'Leave',
        'Week-off',
        'Holiday',
      ],
      rows: [
        for (final r in _filteredRows)
          [
            r.empCode,
            r.name,
            r.branch,
            _formatDayCount(r.fullDays + r.halfDays),
            _formatDayCount(r.halfDays),
            _formatDayCount(r.absentDays),
            _formatDayCount(r.leaves),
            r.weekOff.toString(),
            r.holidays.toString(),
          ],
      ],
    );
  }

  Future<void> _pickDateRange() async {
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      title: 'Muster range',
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 2, 12, 31),
      initialRange: DateTimeRange(start: _from, end: _to),
    );
    if (picked == null) return;
    setState(() {
      _from = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _to = DateTime(picked.end.year, picked.end.month, picked.end.day);
    });
    await _fetch();
  }

  // ── client filter ─────────────────────────────────────────────────────────────
  String get _searchText => _searchController.text.trim();

  List<MusterRow> get _filteredRows {
    final rows = _register?.rows ?? const <MusterRow>[];
    final filters = _filterController.value;
    if (_searchText.isEmpty) return rows;
    return rows
        .where(
          (row) => filters.matchesSearch(
            employeeCode: row.empCode,
            employeeName: row.name,
            branch: row.branch,
            department: row.department,
            designation: row.designation,
          ),
        )
        .toList(growable: false);
  }

  // ── formatting ─────────────────────────────────────────────────────────────────
  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Day-of-month number for a 'YYYY-MM-DD' column header.
  static String _dayNum(String ymd) {
    final p = ymd.split('-');
    return p.length == 3 ? (int.tryParse(p[2])?.toString() ?? p[2]) : ymd;
  }

  String get _rangeLabel =>
      '${formatDate(_ymd(_from))} - ${formatDate(_ymd(_to))}';

  String? _shownCode(MusterRow r, String day) => r.codeOn(day);

  bool _isDirtyCell(String userId, String day) => false;

  bool _isRejectedCell(String userId, String day) => false;

  // ── build ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'attendance-register',
      floatingActionButton: _showCompactTableFilterFab
          ? ValueListenableBuilder<AttendanceRegisterFilterState>(
              valueListenable: _filterController,
              builder: (context, filters, _) => FilterFab.custom(
                activeCount: filters.activeFilterCount,
                compactOnly: false,
                heroTag: 'attendance-register-table-filter-fab',
                tooltip: filters.activeFilterCount > 0
                    ? 'Filters (${filters.activeFilterCount})'
                    : 'Filters',
                onPressed: () =>
                    _registerRowsKey.currentState?.showCompactFilterSheet(),
              ),
            )
          : null,
      child: _body(),
    );
  }

  bool get _showCompactTableFilterFab {
    // The compact filter sheet drives the daily table's column filters only.
    if (_view != _RegisterView.daily) return false;
    if (context.useDataTable || _loading || _error != null) return false;
    final reg = _register;
    if (reg == null || reg.days.isEmpty) return false;
    return _filteredRows.isNotEmpty;
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return _errorCode == 'no_branch_assigned'
          ? Center(
              child: EmptyState(
                icon: Icons.location_off_rounded,
                title: 'No branch assigned',
                message: _error,
              ),
            )
          : _retry(_error!);
    }

    final useDataTable = context.useDataTable;
    final list = RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // `D-401` — the page gutter and the body's top pad now live on the
        // header / body sections themselves, so the scroll view keeps only its
        // tail (scroll room under the last card / the floating filter button).
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          AttendanceContent(
            // `horizontalPadding: 0` leaves AttendanceContent doing only what it
            // is still needed for — the max-width cap — while the inset comes
            // from the W4 contract, so the page title, the KPI strip, the
            // control panel and the muster all start at one measured x.
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageHeader(),
                // The header already spent the body's top pad and the section
                // gap below itself, so this block starts flush under it.
                Padding(
                  padding: context.workforceBodyPadding,
                  child: _errorCode == 'range_too_large'
                      ? _rangeTooLargeHint()
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            _statsStrip(),
                            SizedBox(height: context.workforceGap),
                            _controlPanel(),
                            SizedBox(height: context.workforceGap),
                            _content(useDataTable),
                          ],
                        ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return list;
  }

  Widget _pageHeader() => Padding(
    key: attendanceRegisterHeaderKey,
    padding: context.workforceHeaderPadding,
    child: AttendancePageHeader(
      icon: Icons.grid_on_rounded,
      title: 'Attendance register',
      trailing: _headerActions(),
      trailingStackBreakpoint: 0,
    ),
  );

  // Compact keeps filters in the floating button; only date/download stay here.
  // The date range label collapses to a tooltip-backed icon on phones.
  List<Widget> _toolbarActions({required bool forceIconOnly}) => [
    AppButton(
      label: _rangeLabel,
      icon: Icons.date_range_rounded,
      variant: AppButtonVariant.secondary,
      keepLabelOnMobile: false,
      forceIconOnly: forceIconOnly,
      onPressed: _pickDateRange,
    ),
    AppDownloadButton(
      label: _exporting ? 'Preparing...' : 'Download',
      loading: _exporting,
      forceIconOnly: forceIconOnly,
      onPressed: _exporting ? null : _exportCsv,
    ),
  ];

  Widget _headerActions() => Wrap(
    alignment: WrapAlignment.end,
    spacing: AppSpacing.sm,
    runSpacing: AppSpacing.sm,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: _toolbarActions(forceIconOnly: context.isCompact),
  );

  // The code→label→colour key (an unkeyed wall of 2-letter codes blocks adoption).
  // Drawn from the ONE shared [kMusterLegendCodes] so the register and every Day-6
  // report show the SAME 7-code legend (incl. PL, the fixed bug).
  Widget _controlPanel() {
    return AttendanceCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(alignment: Alignment.centerLeft, child: _viewToggle()),
          const SizedBox(height: AppSpacing.sm),
          AttendanceSearchField(
            controller: _searchController,
            hintText: 'Search employee, code, branch...',
            height: 44,
          ),
        ],
      ),
    );
  }

  /// Daily muster vs per-employee monthly summary — the summary view directly
  /// answers "how many days is each employee present this month".
  Widget _viewToggle() {
    Widget seg(String label, IconData icon, _RegisterView v) {
      final active = _view == v;
      return AppButton(
        label: label,
        icon: icon,
        variant: active ? AppButtonVariant.primary : AppButtonVariant.secondary,
        keepLabelOnMobile: true,
        onPressed: () {
          if (!active) setState(() => _view = v);
        },
      );
    }

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        seg('Daily', Icons.calendar_view_day_outlined, _RegisterView.daily),
        const SizedBox(width: AppSpacing.sm),
        seg('Summary', Icons.summarize_outlined, _RegisterView.summary),
      ],
    );
  }

  Widget _statsStrip() {
    final rows = _filteredRows;
    final present = rows.fold<int>(
      0,
      (sum, r) => sum + r.fullDays + r.halfDays,
    );
    final absent = rows.fold<num>(0, (sum, r) => sum + r.absentDays);
    final offOrLeave = rows.fold<num>(
      0,
      (sum, r) => sum + r.weekOff + r.leaves + r.holidays,
    );
    return StatGrid(
      // Four KPIs must never land as an unbalanced 3+1 wrap around the
      // 900/901 shell transition. Keep a balanced 2x2 grid until the content
      // area itself has room for four readable cards.
      tabletCols: 2,
      children: [
        AttendanceStatCard(
          label: rows.length == 1 ? 'Employee' : 'Employees',
          value: rows.length.toString(),
          color: AppColors.primary,
          icon: Icons.badge_outlined,
          compact: true,
        ),
        AttendanceStatCard(
          label: 'Present',
          value: present.toString(),
          color: AppColors.success,
          icon: Icons.check_circle_outline_rounded,
          compact: true,
        ),
        AttendanceStatCard(
          label: 'Absent',
          value: _formatDayCount(absent),
          color: AppColors.error,
          icon: Icons.person_off_outlined,
          compact: true,
        ),
        AttendanceStatCard(
          label: 'Off / leave',
          value: _formatDayCount(offOrLeave),
          color: AppColors.secondary,
          icon: Icons.event_available_outlined,
          compact: true,
        ),
      ],
    );
  }

  Widget _rangeTooLargeHint() {
    final colors = context.colors;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.lg),
      accent: AppColors.warning,
      radius: AppRadius.md,
      compact: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.event_busy_rounded,
            color: AppColors.warning,
            size: 22,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'That range is too long',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Pick a shorter range (max ~2 months) to see the muster.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _content(bool useDataTable) {
    final reg = _register;
    if (reg == null || reg.rows.isEmpty) {
      return _emptyState(searchActive: false);
    }
    final rows = _filteredRows;
    if (rows.isEmpty) return _emptyState(searchActive: true);
    if (_view == _RegisterView.summary) {
      return useDataTable ? _summaryDesktop(rows) : _summaryCompact(rows);
    }
    // Hide FUTURE-dated rows — attendance only exists up to today (inclusive).
    // ISO YYYY-MM-DD strings sort lexicographically, so a string compare IS a
    // date compare and reuses _ymd (local midnight, timezone-stable — no new
    // date math). Also trims future dates from the Date-column filter dropdown,
    // which derives its options from these records.
    final visibleDays = _visibleDays;
    if (visibleDays.isEmpty) return _emptyState(futureRange: true);
    final records = _recordsFor(visibleDays, rows);
    if (records.isEmpty) return _emptyState(searchActive: true);
    return _RegisterRowsSurface(
      key: _registerRowsKey,
      records: records,
      canEdit: _canEdit,
      useDataTable: useDataTable,
      onEdit: _editRecord,
      filterController: _filterController,
    );
  }

  // ── per-employee monthly summary (view = summary) ──────────────────────────────
  // One row per employee with month totals from the SAME muster the daily view
  // uses (MusterRow) — no extra fetch. Desktop uses the canonical paged table;
  // compact uses labelled cards (no data table below 1024, §10.2).
  Future<PagedResult<MusterRow>> _fetchSummaryPage(int page, int limit) async {
    final rows = _filteredRows;
    final start = (page - 1) * limit;
    final items = start >= rows.length
        ? const <MusterRow>[]
        : rows.sublist(start, (start + limit).clamp(0, rows.length));
    return PagedResult(items, rows.length);
  }

  Widget _summaryDesktop(List<MusterRow> rows) {
    return AppPagedDataTable<MusterRow>(
      naturalHeight: true,
      minTableWidth: 1080,
      padding: EdgeInsets.zero,
      refreshKey:
          'summary|$_searchText|$_rangeLabel|${rows.length}|$_registerVersion',
      fetch: _fetchSummaryPage,
      columns: const [
        DataColumn(label: Text('EMP CODE')),
        DataColumn(label: Text('EMPLOYEE')),
        DataColumn(label: Text('BRANCH')),
        // Present = full + half days (days attended) — matches the KPI strip.
        DataColumn(label: Text('PRESENT'), numeric: true),
        DataColumn(label: Text('HALF'), numeric: true),
        DataColumn(label: Text('ABSENT'), numeric: true),
        // MusterRow.leaves is the paid+unpaid leave rollup, so this is total leave.
        DataColumn(label: Text('LEAVE'), numeric: true),
        DataColumn(label: Text('WEEK-OFF'), numeric: true),
        DataColumn(label: Text('HOLIDAY'), numeric: true),
      ],
      cellsBuilder: (context, r, _) => [
        DataCell(_sumText(r.empCode.isEmpty ? '—' : r.empCode, 120)),
        DataCell(_sumText(r.name.isEmpty ? '—' : r.name, 200, strong: true)),
        DataCell(_sumText(r.branch.isEmpty ? '—' : r.branch, 170)),
        DataCell(_sumNum(r.fullDays + r.halfDays)),
        DataCell(_sumNum(r.halfDays)),
        DataCell(_sumNum(r.absentDays)),
        DataCell(_sumNum(r.leaves)),
        DataCell(_sumNum(r.weekOff)),
        DataCell(_sumNum(r.holidays)),
      ],
    );
  }

  Widget _sumText(String text, double width, {bool strong = false}) {
    final colors = context.colors;
    return SizedBox(
      width: width,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          fontSize: 13,
          color: colors.textPrimary,
          fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
        ),
      ),
    );
  }

  Widget _sumNum(num v) {
    final colors = context.colors;
    return Align(
      alignment: Alignment.centerRight,
      child: Text(
        _formatDayCount(v),
        style: TextStyle(
          fontSize: 13,
          color: colors.textPrimary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _summaryCompact(List<MusterRow> rows) {
    // Reveal 50 employees per batch (register compact contract) instead of
    // mounting every card at once — the full set is already in memory.
    return InMemoryWindow<MusterRow>(
      items: rows,
      pageSize: 50,
      refreshKey:
          'summary|$_searchText|$_rangeLabel|${rows.length}|$_registerVersion',
      builder: (context, visible, hasMore, loadMore) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < visible.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpacing.sm),
            _summaryCard(visible[i]),
          ],
          if (hasMore) ...[
            const SizedBox(height: AppSpacing.md),
            InMemoryWindowLoadMore(onPressed: loadMore),
          ],
        ],
      ),
    );
  }

  Widget _summaryCard(MusterRow r) {
    final colors = context.colors;
    return AttendanceCard(
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  r.name.isEmpty ? 'Employee' : r.name,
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
              // Present = full + half days (days attended), consistent with the KPI strip.
              _presentPill(r.fullDays + r.halfDays),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              if (r.empCode.isNotEmpty) ...[
                EmployeeCodeChip(r.empCode, dense: true),
                const SizedBox(width: AppSpacing.sm),
              ],
              if (r.branch.isNotEmpty)
                Flexible(
                  child: Text(
                    r.branch,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            [
              'Half ${_formatDayCount(r.halfDays)}',
              'Absent ${_formatDayCount(r.absentDays)}',
              'Leave ${_formatDayCount(r.leaves)}',
              'Week-off ${r.weekOff}',
              'Holiday ${r.holidays}',
            ].join('  ·  '),
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  Widget _presentPill(num present) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: AppColors.success.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        '${_formatDayCount(present)} present',
        style: const TextStyle(
          color: AppColors.success,
          fontSize: 12,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  List<String> get _visibleDays {
    final today = _ymd(DateTime.now());
    return [
      for (final day in _register?.days ?? const <String>[])
        if (day.compareTo(today) <= 0) day,
    ];
  }

  List<AttendanceRegisterExportRow> get _exportRows => [
    for (final record in _recordsFor(
      _visibleDays,
      _register?.rows ?? const <MusterRow>[],
    ))
      record.exportRow,
  ];

  List<_RegisterRecord> _recordsFor(List<String> days, List<MusterRow> rows) {
    return [
      for (final row in rows)
        for (final day in days)
          _RegisterRecord(
            employee: row,
            day: day,
            code: _shownCode(row, day),
            dirty: _isDirtyCell(row.userId, day),
            rejected: _isRejectedCell(row.userId, day),
          ),
    ];
  }

  Future<void> _editRecord(_RegisterRecord record) async {
    if (!_canEdit) return;
    await _ensureShiftsLoaded();
    if (!mounted) return;
    final api = context.read<AttendanceApi>();
    final changed = await showAppSideSheet<bool>(
      context,
      child: _AttendanceLogDrawer(
        record: record,
        shifts: _shifts,
        onSaveTimes: (punchInAt, punchOutAt) => api.updateRegisterDay(
          userId: record.employee.userId,
          date: record.day,
          punchInAt: punchInAt,
          punchOutAt: punchOutAt,
        ),
        onSaveShift: (shiftId, effectiveFrom) => api.updateRegisterShift(
          userId: record.employee.userId,
          effectiveFrom: effectiveFrom,
          shiftId: shiftId,
        ),
        onApplyStatus: (status) async {
          final result = await api.bulkAdjust([
            AttendanceAdjustment(
              userId: record.employee.userId,
              date: record.day,
              status: status,
            ),
          ]);
          if (!result.allOk) {
            final err = result.results.isEmpty
                ? 'failed'
                : result.results.first.error ?? 'failed';
            throw StateError(err);
          }
        },
      ),
    );
    if (changed != true || !mounted) return;
    await _fetch();
    if (!mounted) return;
    AppSnack.success(context, 'Attendance updated.');
  }

  Widget _emptyState({bool searchActive = false, bool futureRange = false}) {
    final String title;
    final String message;
    if (futureRange) {
      // The whole selected range is in the future (attendance is shown only up
      // to today), so neither "no employees" nor "no match" copy fits.
      title = 'No attendance yet';
      message =
          'The selected dates are in the future — attendance shows up to today only.';
    } else if (searchActive) {
      title = 'No matching employees';
      message = 'Try a different employee name, code, or branch.';
    } else {
      title = 'No employees in this range';
      message = 'No active employees fall in the selected branch and dates.';
    }
    return AttendanceCard(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xxl),
        child: EmptyState(embedded: true, title: title, message: message),
      ),
    );
  }

  // ── mobile: summary list + tap-to-expand grid (NO page-level horizontal scroll) ──
  // ignore: unused_element
  Widget _summaryLine(MusterRow r) {
    final colors = context.colors;
    final parts = <String>[
      if (r.fullDays > 0) 'FD ${r.fullDays}',
      if (r.halfDays > 0) 'HD ${r.halfDays}',
      if (r.absentDays > 0) 'A ${_formatDayCount(r.absentDays)}',
      if (r.leaves > 0) 'LWP ${_formatDayCount(r.leaves)}',
      if (r.weekOff > 0) 'WO ${r.weekOff}',
      if (r.holidays > 0) 'H ${r.holidays}',
    ];
    return Text(
      parts.isEmpty ? 'No records in range' : parts.join('  ·  '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: colors.textSecondary,
        fontSize: 12,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  // The tap-to-expand day grid: a Wrap of fixed-size day chips — no horizontal scroll.
  // ignore: unused_element
  Widget _expandGrid(List<String> days, MusterRow r) {
    return Wrap(
      spacing: 6,
      runSpacing: 6,
      children: [for (final day in days) _dayChip(day, r)],
    );
  }

  Widget _dayChip(String day, MusterRow r) {
    final code = _shownCode(r, day);
    final style = musterCodeStyle(code);
    final colors = context.colors;
    final hasCode = code != null && code.isNotEmpty;
    final dirty = _isDirtyCell(r.userId, day);
    final rejected = _isRejectedCell(r.userId, day);
    return InkWell(
      onTap: () => _showCellSheet(r, day),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      child: Container(
        width: 40,
        padding: const EdgeInsets.symmetric(vertical: 4),
        decoration: BoxDecoration(
          color: hasCode
              ? style.color.withValues(alpha: 0.14)
              : colors.surfaceMuted.withValues(alpha: 0.5),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(
            color: rejected
                ? AppColors.error
                : dirty
                ? AppColors.warning
                : hasCode
                ? style.color.withValues(alpha: 0.28)
                : colors.softBorder,
            width: (dirty || rejected) ? 1.5 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _dayNum(day),
              style: TextStyle(
                color: colors.textTertiary,
                fontSize: 9.5,
                fontWeight: FontWeight.w700,
              ),
            ),
            Text(
              hasCode ? code : '·',
              style: TextStyle(
                color: hasCode ? style.color : colors.textTertiary,
                fontSize: 11,
                fontWeight: FontWeight.w900,
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ── cell drill-down (tooltip/sheet minimum) ───────────────────────────────────
  Future<void> _showCellSheet(MusterRow r, String day) async {
    final style = musterCodeStyle(r.codeOn(day));
    final code = r.codeOn(day);
    await showAppFormDialog<void>(
      context,
      child: Builder(
        builder: (dialogContext) {
          final colors = dialogContext.colors;
          final clayEnabled = dialogContext.isHrmsClay;
          final iconSurface = clayEnabled
              ? dialogContext.hrmsClay.semanticSurface(
                  style.color,
                  strong: true,
                )
              : style.color.withValues(alpha: 0.14);
          final iconInk = clayEnabled
              ? dialogContext.hrmsClay.semanticInk(
                  style.color,
                  background: iconSurface,
                )
              : style.color;
          return SingleChildScrollView(
            key: const ValueKey('attendance-register-day-detail'),
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 40,
                      height: 40,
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
                      child: Icon(style.icon, color: iconInk, size: 20),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            r.name.isEmpty ? 'Employee' : r.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            formatDate(day),
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded),
                      color: colors.textSecondary,
                      onPressed: () => Navigator.of(dialogContext).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  (code == null || code.isEmpty)
                      ? 'No record for this day.'
                      : '${style.label} ($code)',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // Shared error state — replaces the old local retry block.
  Widget _retry(String message) =>
      AppErrorState(message: message, onRetry: _fetch);
}

/// The ≥1024 matrix: a frozen name+code first column beside a horizontally
/// scrolled grid of one tinted code cell per day. A SHARED vertical scroll
/// controller keeps the frozen column locked to the grid rows (the vertical-sync
/// is the main UI trap). The horizontal scroll is bounded INSIDE this component —
/// it never becomes a page-level horizontal scroll.
class _RegisterRecord {
  const _RegisterRecord({
    required this.employee,
    required this.day,
    required this.code,
    required this.dirty,
    required this.rejected,
  });

  final MusterRow employee;
  final String day;
  final String? code;
  final bool dirty;
  final bool rejected;

  String get employeeName =>
      employee.name.trim().isEmpty ? '-' : employee.name.trim();
  String get branch =>
      employee.branch.trim().isEmpty ? '-' : employee.branch.trim();
  String get department =>
      employee.department.trim().isEmpty ? '-' : employee.department.trim();
  String get designation =>
      employee.designation.trim().isEmpty ? '-' : employee.designation.trim();
  String get shiftName => employee.shiftNameOn(day).trim().isEmpty
      ? '-'
      : employee.shiftNameOn(day).trim();
  String get shiftId => employee.shiftIdOn(day).trim();
  String get shiftStartTime => employee.shiftStartTimeOn(day).trim();
  String get shiftEndTime => employee.shiftEndTimeOn(day).trim();
  String get punchIn => _timeLabel(employee.punchInOn(day));
  String get punchOut => _timeLabel(employee.punchOutOn(day));
  int? get breakMinutes => employee.breakMinutesOn(day);
  int? get workedMinutes {
    final stored = employee.workedMinutesOn(day);
    if (stored != null) return stored;
    final inAt = employee.punchInOn(day);
    final outAt = employee.punchOutOn(day);
    if (inAt == null || outAt == null) return null;
    return math.max(0, outAt.difference(inAt).inMinutes - (breakMinutes ?? 0));
  }

  String get totalWorkingHours => _durationLabel(workedMinutes);
  String get breakTime => _durationLabel(breakMinutes);
  bool get hasBreakTime => (breakMinutes ?? 0) > 0;
  String get fine => _fineLabel(employee.fineAmountOn(day));
  String get exportFine {
    final parsed = double.tryParse(employee.fineAmountOn(day).trim());
    return parsed == null || parsed <= 0 ? '' : parsed.toStringAsFixed(2);
  }

  String get normalizedCode => (code ?? '').trim().toUpperCase();
  bool get hasCode => normalizedCode.isNotEmpty;

  AttendanceStatusStyle get style => musterCodeStyle(normalizedCode);

  String get statusLabel {
    if (!hasCode) return 'No record';
    if (dirty) return '${style.label} (pending)';
    if (rejected) return '${style.label} (not saved)';
    return style.label;
  }

  AttendanceRegisterExportRow get exportRow => AttendanceRegisterExportRow(
    employeeCode: employee.empCode.trim().isEmpty
        ? '-'
        : employee.empCode.trim(),
    employeeName: employeeName,
    branch: branch,
    department: department,
    designation: designation,
    dateKey: day,
    date: formatDate(day),
    status: statusLabel,
    shiftName: shiftName,
    shiftStart: _clockLabel(shiftStartTime),
    shiftEnd: _clockLabel(shiftEndTime),
    punchIn: punchIn,
    punchOut: punchOut,
    workingHours: totalWorkingHours,
    breakHours: breakTime,
    fine: exportFine,
  );

  static String _timeLabel(DateTime? value) {
    final label = formatTime(value);
    return label.isEmpty ? '-' : label;
  }

  static String _durationLabel(int? minutes) {
    if (minutes == null) return '-';
    final safeMinutes = minutes < 0 ? 0 : minutes;
    final hours = safeMinutes ~/ 60;
    final mins = safeMinutes % 60;
    return '${hours.toString().padLeft(2, '0')}:'
        '${mins.toString().padLeft(2, '0')}:00';
  }

  static String _clockLabel(String value) {
    final label = formatTime(value);
    return label.isEmpty ? '-' : label;
  }

  static String _fineLabel(String value) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) return '-';
    final parsed = double.tryParse(trimmed.replaceAll(RegExp(r'[^0-9.-]'), ''));
    if (parsed == null || parsed <= 0) return '-';
    return 'Rs. ${parsed.toStringAsFixed(2)}';
  }
}

typedef _SaveRegisterTimes =
    Future<void> Function(DateTime? punchInAt, DateTime? punchOutAt);
typedef _SaveRegisterShift =
    Future<void> Function(String shiftId, String effectiveFrom);
typedef _ApplyRegisterStatus = Future<void> Function(String status);

class _QuickRegisterAction {
  const _QuickRegisterAction({
    required this.code,
    required this.label,
    required this.icon,
    required this.variant,
  });

  final String code;
  final String label;
  final IconData icon;
  final AppButtonVariant variant;
}

class _AttendanceLogDrawer extends StatefulWidget {
  const _AttendanceLogDrawer({
    required this.record,
    required this.shifts,
    required this.onSaveTimes,
    required this.onSaveShift,
    required this.onApplyStatus,
  });

  final _RegisterRecord record;
  final List<Shift> shifts;
  final _SaveRegisterTimes onSaveTimes;
  final _SaveRegisterShift onSaveShift;
  final _ApplyRegisterStatus onApplyStatus;

  @override
  State<_AttendanceLogDrawer> createState() => _AttendanceLogDrawerState();
}

class _AttendanceLogDrawerState extends State<_AttendanceLogDrawer> {
  static const List<_QuickRegisterAction> _quickActions = [
    _QuickRegisterAction(
      code: 'FD',
      label: 'Mark full day',
      icon: Icons.check_circle_outline_rounded,
      variant: AppButtonVariant.secondary,
    ),
    _QuickRegisterAction(
      code: 'HD',
      label: 'Mark half day',
      icon: Icons.timelapse_rounded,
      variant: AppButtonVariant.secondary,
    ),
    _QuickRegisterAction(
      code: 'A',
      label: 'Mark absent',
      icon: Icons.person_off_outlined,
      variant: AppButtonVariant.danger,
    ),
    _QuickRegisterAction(
      code: 'WO',
      label: 'Mark weekly off',
      icon: Icons.weekend_outlined,
      variant: AppButtonVariant.secondary,
    ),
    _QuickRegisterAction(
      code: 'PL',
      label: 'Use paid leave',
      icon: Icons.event_available_outlined,
      variant: AppButtonVariant.secondary,
    ),
    _QuickRegisterAction(
      code: 'LWP',
      label: 'Use unpaid leave',
      icon: Icons.event_busy_outlined,
      variant: AppButtonVariant.secondary,
    ),
  ];

  TimeOfDay? _punchInTime;
  TimeOfDay? _punchOutTime;
  late DateTime _effectiveShiftDate;
  String? _shiftId;
  bool _savingTimes = false;
  bool _savingShift = false;
  bool _quickOpen = false;
  String? _savingStatus;
  String? _error;

  bool get _busy => _savingTimes || _savingShift || _savingStatus != null;

  @override
  void initState() {
    super.initState();
    _punchInTime = timeOfDayFromDateTime(
      widget.record.employee.punchInOn(widget.record.day),
    );
    _punchOutTime = timeOfDayFromDateTime(
      widget.record.employee.punchOutOn(widget.record.day),
    );
    _effectiveShiftDate = _dateFromRecord();
    final currentShiftId = widget.record.shiftId;
    final matchingShift = widget.shifts
        .where((shift) => shift.name.trim() == widget.record.shiftName.trim())
        .toList(growable: false);
    _shiftId = currentShiftId.isNotEmpty
        ? currentShiftId
        : (matchingShift.isEmpty ? null : matchingShift.first.id);
  }

  DateTime _dateFromRecord() {
    final parts = widget.record.day.split('-');
    if (parts.length != 3) return DateTime.now();
    return DateTime(
      int.tryParse(parts[0]) ?? DateTime.now().year,
      int.tryParse(parts[1]) ?? DateTime.now().month,
      int.tryParse(parts[2]) ?? DateTime.now().day,
    );
  }

  String _ymdDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Shift? get _selectedShift {
    final id = _shiftId;
    if (id == null || id.isEmpty) return null;
    for (final shift in widget.shifts) {
      if (shift.id == id) return shift;
    }
    return null;
  }

  List<AppSearchableItem<String>> _shiftItems() {
    final items = [
      for (final shift in widget.shifts)
        AppSearchableItem<String>(
          shift.id,
          shift.name,
          searchText: '${shift.startTime} ${shift.endTime}',
        ),
    ];
    final currentId = widget.record.shiftId;
    if (currentId.isNotEmpty && !items.any((item) => item.value == currentId)) {
      items.add(
        AppSearchableItem<String>(
          currentId,
          widget.record.shiftName,
          searchText:
              '${widget.record.shiftStartTime} ${widget.record.shiftEndTime}',
        ),
      );
    }
    return items;
  }

  String _formatShiftWindow(Shift? shift) {
    final start = shift?.startTime ?? widget.record.shiftStartTime;
    final end = shift?.endTime ?? widget.record.shiftEndTime;
    final startLabel = _time24Label(start);
    final endLabel = _time24Label(end);
    if (startLabel.isEmpty && endLabel.isEmpty) return '-';
    if (startLabel.isEmpty) return endLabel;
    if (endLabel.isEmpty) return startLabel;
    return '$startLabel to $endLabel';
  }

  String _time24Label(String value) {
    final parts = value.split(':');
    if (parts.length < 2) return value;
    final hour = int.tryParse(parts[0]);
    final minute = int.tryParse(parts[1]);
    if (hour == null || minute == null) return value;
    final suffix = hour >= 12 ? 'PM' : 'AM';
    final hour12 = hour % 12 == 0 ? 12 : hour % 12;
    return '${hour12.toString().padLeft(2, '0')}:'
        '${minute.toString().padLeft(2, '0')} $suffix';
  }

  DateTime? _combineTime(TimeOfDay? value) {
    if (value == null) return null;
    final day = _dateFromRecord();
    return DateTime(day.year, day.month, day.day, value.hour, value.minute);
  }

  Future<void> _saveTimes() async {
    if (_busy) return;
    setState(() {
      _error = null;
      _savingTimes = true;
    });
    try {
      final punchInAt = _combineTime(_punchInTime);
      final punchOutAt = _combineTime(_punchOutTime);
      if (punchInAt != null &&
          punchOutAt != null &&
          punchOutAt.isBefore(punchInAt)) {
        throw const FormatException('Punch out cannot be before punch in.');
      }
      await widget.onSaveTimes(punchInAt, punchOutAt);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } on FormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _savingTimes = false;
        _error = e.message;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingTimes = false;
        _error = _errorMessage(e);
      });
    }
  }

  Future<void> _pickEffectiveShiftDate() async {
    if (_busy) return;
    final picked = await showBrandDatePicker(
      context,
      title: 'Shift effective date',
      initial: _effectiveShiftDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 2, 12, 31),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _effectiveShiftDate = DateTime(picked.year, picked.month, picked.day);
    });
  }

  Future<void> _saveShift() async {
    if (_busy) return;
    final shiftId = _shiftId;
    if (shiftId == null || shiftId.isEmpty) {
      setState(() => _error = 'Please select a shift.');
      return;
    }
    setState(() {
      _error = null;
      _savingShift = true;
    });
    try {
      await widget.onSaveShift(shiftId, _ymdDate(_effectiveShiftDate));
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingShift = false;
        _error = _errorMessage(e);
      });
    }
  }

  Future<void> _applyStatus(_QuickRegisterAction action) async {
    if (_busy) return;
    setState(() {
      _error = null;
      _savingStatus = action.code;
    });
    try {
      await widget.onApplyStatus(action.code);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _savingStatus = null;
        _error = _errorMessage(e);
      });
    }
  }

  String _errorMessage(Object e) {
    if (e is DioException) {
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      return switch (code) {
        'out_of_scope' => 'This employee is outside your branch scope.',
        'invalid_body' => 'Please check the entered time values.',
        'no_branch_assigned' => 'This employee has no branch assigned.',
        'shift_not_found' => 'Selected shift is not available.',
        'not_migrated' =>
          'Shift history is not enabled on the server yet. Run the latest migration.',
        _ =>
          e.response?.statusCode == 403
              ? 'You do not have permission to update this attendance.'
              : 'Could not update attendance. Please try again.',
      };
    }
    if (e is StateError && e.message.isNotEmpty) {
      return 'Could not update status (${e.message}).';
    }
    return 'Could not update attendance. Please try again.';
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppSideSheetScaffold(
      title: 'Attendance log',
      onClose: () {
        if (_busy) return;
        Navigator.of(context).maybePop();
      },
      body: SafeArea(
        top: false,
        bottom: false,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '${_employeeCodeLabel()} - ${widget.record.employeeName}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              _identityPanel(),
              const SizedBox(height: AppSpacing.lg),
              _shiftPanel(),
              const SizedBox(height: AppSpacing.lg),
              _timePanel(),
              const SizedBox(height: AppSpacing.lg),
              _quickActionsPanel(),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.md),
                _errorPanel(_error!),
              ],
            ],
          ),
        ),
      ),
      bottomNavigationBar: _footer(),
    );
  }

  Widget _identityPanel() {
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      radius: AppRadius.md,
      compact: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              EmployeeCodeChip(_employeeCodeLabel(), dense: true),
              AppChip(
                label: widget.record.statusLabel,
                icon: widget.record.style.icon,
                variant: _drawerStatusVariant(),
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _metaLine('Date:', formatDate(widget.record.day)),
          _metaLine('Branch:', widget.record.branch),
          _metaLine('Shift name:', widget.record.shiftName, valueMaxLines: 2),
        ],
      ),
    );
  }

  Widget _shiftPanel() {
    final colors = context.colors;
    final items = _shiftItems();
    final selectedShift = _selectedShift;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      radius: AppRadius.md,
      compact: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Shift assignment',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppSearchableSelect<String>(
            value: _shiftId ?? '',
            label: 'Shift name',
            icon: Icons.schedule_outlined,
            searchHint: 'Search shift',
            items: items,
            onChanged: (value) {
              if (_busy) return;
              setState(() => _shiftId = value);
            },
          ),
          const SizedBox(height: AppSpacing.md),
          _durationLine(
            label: 'Shift timing',
            value: _formatShiftWindow(selectedShift),
            icon: Icons.access_time_rounded,
            accent: AppColors.secondary,
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: formatDate(_effectiveShiftDate),
                  icon: Icons.calendar_today_outlined,
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  onPressed: _busy ? null : _pickEffectiveShiftDate,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: _savingShift ? 'Saving...' : 'Save shift',
                  icon: Icons.save_outlined,
                  loading: _savingShift,
                  fullWidth: true,
                  keepLabelOnMobile: true,
                  onPressed: _busy ? null : _saveShift,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _timePanel() {
    final colors = context.colors;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      radius: AppRadius.md,
      compact: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Punch time',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _timeField(
            label: 'Punch in',
            icon: Icons.login_rounded,
            accent: AppColors.success,
            value: _punchInTime,
            onChanged: (value) => setState(() => _punchInTime = value),
          ),
          const SizedBox(height: AppSpacing.md),
          _timeField(
            label: 'Punch out',
            icon: Icons.logout_rounded,
            accent: AppColors.error,
            value: _punchOutTime,
            onChanged: (value) => setState(() => _punchOutTime = value),
          ),
          const SizedBox(height: AppSpacing.md),
          Divider(height: 1, color: colors.divider),
          const SizedBox(height: AppSpacing.md),
          _durationLine(
            label: 'Total working hours',
            value: widget.record.totalWorkingHours,
            icon: Icons.timer_outlined,
            accent: AppColors.primary,
          ),
          if (widget.record.hasBreakTime) ...[
            const SizedBox(height: AppSpacing.sm),
            _durationLine(
              label: 'Break time',
              value: widget.record.breakTime,
              icon: Icons.pause_circle_outline_rounded,
              accent: AppColors.warning,
            ),
          ],
        ],
      ),
    );
  }

  Widget _durationLine({
    required String label,
    required String value,
    required IconData icon,
    required Color accent,
  }) {
    final colors = context.colors;
    final accentInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            accent,
            background: context.hrmsClay.porcelain,
          )
        : accent;
    return Row(
      children: [
        Icon(icon, size: 18, color: accentInk),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          value,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w800,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
      ],
    );
  }

  Widget _timeField({
    required String label,
    required IconData icon,
    required Color accent,
    required TimeOfDay? value,
    required ValueChanged<TimeOfDay?> onChanged,
  }) {
    final colors = context.colors;
    final iconSurface = context.isHrmsClay
        ? Color.alphaBlend(
            accent.withValues(alpha: 0.12),
            context.hrmsClay.porcelain,
          )
        : accent.withValues(alpha: 0.12);
    final iconInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(accent, background: iconSurface)
        : accent;
    return Row(
      children: [
        Container(
          width: 34,
          height: 34,
          decoration: BoxDecoration(
            color: iconSurface,
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
          child: Icon(icon, color: iconInk, size: 19),
        ),
        const SizedBox(width: AppSpacing.sm),
        SizedBox(
          width: 82,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: AppTimePickerField(
            value: value,
            enabled: !_busy,
            helpText: label,
            onChanged: (next) {
              if (_busy) return;
              onChanged(next);
            },
          ),
        ),
      ],
    );
  }

  Widget _quickActionsPanel() {
    final colors = context.colors;
    return HrmsClaySurface(
      radius: AppRadius.md,
      compact: true,
      clip: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: _busy
                ? null
                : () => setState(() => _quickOpen = !_quickOpen),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: AppSpacing.md,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      'Quick actions',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  Icon(
                    _quickOpen
                        ? Icons.keyboard_arrow_up_rounded
                        : Icons.keyboard_arrow_down_rounded,
                    color: colors.textSecondary,
                  ),
                ],
              ),
            ),
          ),
          if (_quickOpen) ...[
            Divider(height: 1, color: colors.divider),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: [
                  for (final action in _quickActions)
                    AppButton(
                      label: action.label,
                      icon: action.icon,
                      variant: action.variant,
                      loading: _savingStatus == action.code,
                      keepLabelOnMobile: true,
                      onPressed: _busy && _savingStatus != action.code
                          ? null
                          : () => _applyStatus(action),
                    ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _errorPanel(String message) {
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      accent: AppColors.error,
      radius: AppRadius.md,
      compact: true,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline_rounded, color: AppColors.error),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              message,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _footer() {
    final colors = context.colors;
    return HrmsClayControlBar(
      safeBottom: true,
      padding: const EdgeInsets.all(AppSpacing.md),
      fallbackBorderColor: colors.softBorder,
      child: Row(
        children: [
          Expanded(
            flex: 4,
            child: AppButton(
              label: 'Cancel',
              variant: AppButtonVariant.tertiary,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: _busy ? null : () => Navigator.of(context).maybePop(),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            flex: 6,
            child: AppButton(
              label: _savingTimes ? 'Saving...' : 'Save attendance',
              icon: Icons.save_outlined,
              loading: _savingTimes,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: _busy ? null : _saveTimes,
            ),
          ),
        ],
      ),
    );
  }

  Widget _metaLine(String label, String value, {int valueMaxLines = 1}) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: 5),
      child: Row(
        children: [
          SizedBox(
            width: 82,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textTertiary,
                fontSize: 12,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              maxLines: valueMaxLines,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  String _employeeCodeLabel() {
    final code = widget.record.employee.empCode.trim();
    return code.isEmpty ? '-' : code;
  }

  AppChipVariant _drawerStatusVariant() {
    switch (widget.record.normalizedCode) {
      case 'FD':
      case 'PL':
        return AppChipVariant.success;
      case 'HD':
      case 'LWP':
        return AppChipVariant.info;
      case 'A':
        return AppChipVariant.danger;
      case 'WO':
      case 'H':
      default:
        return AppChipVariant.neutral;
    }
  }
}

class _RegisterRowsSurface extends StatefulWidget {
  const _RegisterRowsSurface({
    super.key,
    required this.records,
    required this.canEdit,
    required this.useDataTable,
    required this.onEdit,
    required this.filterController,
  });

  final List<_RegisterRecord> records;
  final bool canEdit;
  final bool useDataTable;
  final ValueChanged<_RegisterRecord> onEdit;
  final ValueNotifier<AttendanceRegisterFilterState> filterController;

  @override
  State<_RegisterRowsSurface> createState() => _RegisterRowsSurfaceState();
}

class _RegisterColumn {
  const _RegisterColumn(this.label, this.flex);

  final String label;
  final int flex;
}

class _RegisterRowsSurfaceState extends State<_RegisterRowsSurface> {
  static const double _tableMinWidth = 1740;
  static const double _headerHeight = 54;
  static const double _rowHeight = 74;
  static const double _footerHeight = 54;
  static const double _desktopTableMinHeight = 600;
  static const double _desktopTableMaxHeight = 700;
  static const double _desktopCodeWidth = 116;
  static const double _desktopNameWidth = 190;
  static const double _desktopFrozenWidth =
      _desktopCodeWidth + _desktopNameWidth;
  static const double _desktopScrollableMinWidth =
      _tableMinWidth - _desktopFrozenWidth;
  static const double _compactSurfaceMinHeight = 390;
  static const double _compactSurfaceMaxHeight = 560;
  static const List<_RegisterColumn> _columns = [
    _RegisterColumn('Emp code', 8),
    _RegisterColumn('Emp name', 13),
    _RegisterColumn('Branch', 10),
    _RegisterColumn('Department', 11),
    _RegisterColumn('Designation', 12),
    _RegisterColumn('Shift name', 18),
    _RegisterColumn('Date', 10),
    _RegisterColumn('Status', 12),
    _RegisterColumn('Punch in', 9),
    _RegisterColumn('Punch out', 9),
    _RegisterColumn('Working hours', 11),
    _RegisterColumn('Break hours', 10),
    _RegisterColumn('Fine', 10),
    _RegisterColumn('Action', 9),
  ];

  final ScrollController _bodyScroll = ScrollController();
  final ScrollController _desktopHeaderScroll = ScrollController();
  final ScrollController _desktopBodyHorizontalScroll = ScrollController();
  final ScrollController _compactScroll = ScrollController();
  bool _syncingDesktopHorizontal = false;
  int _page = 1;
  late int _visibleCount;

  static const int _desktopPageSize = 50;
  static const int _mobileBatchSize = 50;

  @override
  void initState() {
    super.initState();
    _visibleCount = math.min(_mobileBatchSize, _filteredRecords.length);
    _compactScroll.addListener(_onCompactScroll);
    widget.filterController.addListener(_onFilterStateChanged);
  }

  @override
  void didUpdateWidget(covariant _RegisterRowsSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    final pageCount = _pageCountFor(_filteredRecords.length);
    if (_page > pageCount) _page = pageCount;
    if (!identical(oldWidget.records, widget.records)) {
      _visibleCount = math.min(_mobileBatchSize, _filteredRecords.length);
      if (_bodyScroll.hasClients) _bodyScroll.jumpTo(0);
      if (_desktopHeaderScroll.hasClients) _desktopHeaderScroll.jumpTo(0);
      if (_desktopBodyHorizontalScroll.hasClients) {
        _desktopBodyHorizontalScroll.jumpTo(0);
      }
      if (_compactScroll.hasClients) _compactScroll.jumpTo(0);
    }
    if (oldWidget.useDataTable != widget.useDataTable ||
        !identical(oldWidget.records, widget.records)) {
      _resetFilteredWindow();
    }
    if (oldWidget.filterController != widget.filterController) {
      oldWidget.filterController.removeListener(_onFilterStateChanged);
      widget.filterController.addListener(_onFilterStateChanged);
      _resetFilteredWindow();
    }
  }

  @override
  void dispose() {
    widget.filterController.removeListener(_onFilterStateChanged);
    _bodyScroll.dispose();
    _desktopHeaderScroll.dispose();
    _desktopBodyHorizontalScroll.dispose();
    _compactScroll
      ..removeListener(_onCompactScroll)
      ..dispose();
    super.dispose();
  }

  void _onFilterStateChanged() {
    if (!mounted) return;
    setState(_resetFilteredWindow);
  }

  void _onCompactScroll() {
    if (!_compactScroll.hasClients) return;
    final rows = _filteredRecords;
    if (_visibleCount >= rows.length) return;
    if (_compactScroll.position.extentAfter > 120) return;
    setState(() {
      _visibleCount = math.min(_visibleCount + _mobileBatchSize, rows.length);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.useDataTable) return _compactList();
    return _desktopTable();
  }

  List<_RegisterRecord> get _filteredRecords {
    final filters = widget.filterController.value;
    if (!filters.hasConstraints) return widget.records;
    return widget.records
        .where((record) => filters.matchesRecord(record.exportRow))
        .toList(growable: false);
  }

  AttendanceRegisterFilterState get _filters => widget.filterController.value;
  Set<String> get _employeeCodeFilters => _filters.employeeCodes;
  Set<String> get _employeeNameFilters => _filters.employeeNames;
  Set<String> get _branchFilters => _filters.branches;
  Set<String> get _departmentFilters => _filters.departments;
  Set<String> get _designationFilters => _filters.designations;
  Set<String> get _shiftNameFilters => _filters.shiftNames;
  Set<String> get _dateFilters => _filters.dates;
  Set<String> get _statusFilters => _filters.statuses;
  int get _activeFilterCount => _filters.activeFilterCount;

  String _filterKey(String value) =>
      AttendanceRegisterFilterState.filterKey(value);

  String _filterLabel(String value, String fallback) {
    final trimmed = value.trim();
    return trimmed.isEmpty || trimmed == '-' ? fallback : trimmed;
  }

  List<AppSearchableItem<String>> _optionItems(
    Iterable<String> values,
    String fallback,
  ) {
    final labelsByKey = <String, String>{};
    for (final value in values) {
      labelsByKey.putIfAbsent(
        _filterKey(value),
        () => _filterLabel(value, fallback),
      );
    }
    final entries = labelsByKey.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return [
      for (final entry in entries)
        AppSearchableItem<String>(
          entry.key,
          entry.value,
          searchText: entry.value,
        ),
    ];
  }

  List<AppSearchableItem<String>> _dateOptionItems() {
    final labelsByKey = <String, String>{};
    for (final record in widget.records) {
      labelsByKey.putIfAbsent(record.day, () => formatDate(record.day));
    }
    final entries = labelsByKey.entries.toList()
      ..sort((a, b) => a.key.compareTo(b.key));
    return [
      for (final entry in entries)
        AppSearchableItem<String>(
          entry.key,
          entry.value,
          searchText: entry.value,
        ),
    ];
  }

  void _setFilters({
    Set<String>? employeeCodeFilters,
    Set<String>? employeeNameFilters,
    Set<String>? branchFilters,
    Set<String>? departmentFilters,
    Set<String>? designationFilters,
    Set<String>? shiftNameFilters,
    Set<String>? dateFilters,
    Set<String>? statusFilters,
  }) {
    final current = _filters;
    final next = current.copyWith(
      employeeCodes: employeeCodeFilters,
      employeeNames: employeeNameFilters,
      branches: branchFilters,
      departments: departmentFilters,
      designations: designationFilters,
      shiftNames: shiftNameFilters,
      dates: dateFilters,
      statuses: statusFilters,
    );
    if (next != current) widget.filterController.value = next;
  }

  void _clearAllFilters() {
    final current = _filters;
    widget.filterController.value = current.copyWith(
      employeeCodes: const {},
      employeeNames: const {},
      branches: const {},
      departments: const {},
      designations: const {},
      shiftNames: const {},
      dates: const {},
      statuses: const {},
    );
  }

  void _resetFilteredWindow() {
    _page = 1;
    _visibleCount = math.min(_mobileBatchSize, _filteredRecords.length);
    if (_bodyScroll.hasClients) _bodyScroll.jumpTo(0);
    if (_desktopHeaderScroll.hasClients) _desktopHeaderScroll.jumpTo(0);
    if (_desktopBodyHorizontalScroll.hasClients) {
      _desktopBodyHorizontalScroll.jumpTo(0);
    }
    if (_compactScroll.hasClients) _compactScroll.jumpTo(0);
  }

  Widget _desktopTable() {
    final rows = _filteredRecords;
    final pageCount = _pageCountFor(rows.length);
    final page = _clampedPage(pageCount);
    final start = (page - 1) * _desktopPageSize;
    final end = math.min(start + _desktopPageSize, rows.length);
    final pageRows = rows.isEmpty
        ? const <_RegisterRecord>[]
        : rows.sublist(start, end);
    final tableHeight = _desktopTableHeight(context);

    return SizedBox(
      height: tableHeight,
      child: AttendanceCard(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final contentHeight = constraints.maxHeight.isFinite
                ? constraints.maxHeight
                : tableHeight - 2;
            final tableViewportHeight = math.max(
              _headerHeight + _rowHeight,
              contentHeight - _footerHeight,
            );
            final bodyHeight = tableViewportHeight - _headerHeight;
            final bodyScrollable = pageRows.length * _rowHeight > bodyHeight;
            final frozenWidth = math.min(
              _desktopFrozenWidth,
              math.max(1.0, constraints.maxWidth - 1),
            );
            final frozenScale = frozenWidth / _desktopFrozenWidth;
            final codeWidth = _desktopCodeWidth * frozenScale;
            final nameWidth = _desktopNameWidth * frozenScale;
            final scrollViewportWidth = math.max(
              1.0,
              constraints.maxWidth - frozenWidth,
            );
            final scrollContentWidth = math.max(
              scrollViewportWidth,
              _desktopScrollableMinWidth,
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: tableViewportHeight,
                  child: Column(
                    children: [
                      _desktopHeaderRow(
                        codeWidth: codeWidth,
                        nameWidth: nameWidth,
                        frozenWidth: frozenWidth,
                        scrollViewportWidth: scrollViewportWidth,
                        scrollContentWidth: scrollContentWidth,
                      ),
                      SizedBox(
                        height: bodyHeight,
                        child: pageRows.isEmpty
                            // Shared animated no-data body — header filters
                            // above stay reachable to clear a filtered-empty.
                            ? const Center(
                                child: EmptyState(
                                  embedded: true,
                                  title: 'No matching records',
                                  message:
                                      'Try different header filters or search.',
                                ),
                              )
                            : Scrollbar(
                                controller: _bodyScroll,
                                thumbVisibility: bodyScrollable,
                                child: SingleChildScrollView(
                                  controller: _bodyScroll,
                                  primary: false,
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      SizedBox(
                                        width: frozenWidth,
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            for (
                                              var i = 0;
                                              i < pageRows.length;
                                              i++
                                            )
                                              _desktopFrozenDataRow(
                                                pageRows[i],
                                                i,
                                                codeWidth,
                                                nameWidth,
                                              ),
                                          ],
                                        ),
                                      ),
                                      SizedBox(
                                        width: scrollViewportWidth,
                                        child:
                                            NotificationListener<
                                              ScrollNotification
                                            >(
                                              onNotification: (notification) =>
                                                  _syncDesktopHorizontal(
                                                    notification,
                                                    _desktopHeaderScroll,
                                                  ),
                                              child: SingleChildScrollView(
                                                controller:
                                                    _desktopBodyHorizontalScroll,
                                                scrollDirection:
                                                    Axis.horizontal,
                                                primary: false,
                                                child: SizedBox(
                                                  width: scrollContentWidth,
                                                  child: Column(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      for (
                                                        var i = 0;
                                                        i < pageRows.length;
                                                        i++
                                                      )
                                                        _desktopScrollableDataRow(
                                                          pageRows[i],
                                                          i,
                                                        ),
                                                    ],
                                                  ),
                                                ),
                                              ),
                                            ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
                SizedBox(
                  height: _footerHeight,
                  child: AppTablePaginationFooter(
                    page: page,
                    pageCount: pageCount,
                    totalRecords: rows.length,
                    onPageChanged: (next) {
                      if (_bodyScroll.hasClients) _bodyScroll.jumpTo(0);
                      setState(() => _page = next);
                    },
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _desktopHeaderRow({
    required double codeWidth,
    required double nameWidth,
    required double frozenWidth,
    required double scrollViewportWidth,
    required double scrollContentWidth,
  }) {
    final colors = context.colors;
    return SizedBox(
      height: _headerHeight,
      child: Row(
        children: [
          Container(
            width: frozenWidth,
            decoration: BoxDecoration(
              color: AppTableColors.header(colors),
              border: Border(bottom: BorderSide(color: colors.softBorder)),
            ),
            child: Row(
              children: [
                _fixedCell(codeWidth, _headerCell(0, colors), first: true),
                _fixedCell(nameWidth, _headerCell(1, colors)),
              ],
            ),
          ),
          SizedBox(
            width: scrollViewportWidth,
            child: NotificationListener<ScrollNotification>(
              onNotification: (notification) => _syncDesktopHorizontal(
                notification,
                _desktopBodyHorizontalScroll,
              ),
              child: SingleChildScrollView(
                controller: _desktopHeaderScroll,
                scrollDirection: Axis.horizontal,
                primary: false,
                child: Container(
                  width: scrollContentWidth,
                  height: _headerHeight,
                  decoration: BoxDecoration(
                    color: AppTableColors.header(colors),
                    border: Border(
                      bottom: BorderSide(color: colors.softBorder),
                    ),
                  ),
                  child: Row(
                    children: [
                      for (var i = 2; i < _columns.length; i++)
                        _cell(
                          _columns[i],
                          _headerCell(i, colors),
                          last: i == _columns.length - 1,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopFrozenDataRow(
    _RegisterRecord record,
    int index,
    double codeWidth,
    double nameWidth,
  ) {
    final bg = _rowBackground(record, index);
    return AppTableHoverRow(
      index: index,
      baseColor: bg,
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          children: [
            _fixedCell(codeWidth, _employeeCode(record), first: true),
            _fixedCell(
              nameWidth,
              _tableText(record.employeeName, strong: true),
            ),
          ],
        ),
      ),
    );
  }

  Widget _desktopScrollableDataRow(_RegisterRecord record, int index) {
    final bg = _rowBackground(record, index);
    return AppTableHoverRow(
      index: index,
      baseColor: bg,
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          children: [
            _cell(_columns[2], _tableText(record.branch)),
            _cell(_columns[3], _tableText(record.department)),
            _cell(_columns[4], _tableText(record.designation)),
            _cell(_columns[5], _tableText(record.shiftName)),
            _cell(_columns[6], _tableText(formatDate(record.day))),
            _cell(_columns[7], _statusChip(record)),
            _cell(
              _columns[8],
              _tableText(record.punchIn, muted: record.punchIn == '-'),
            ),
            _cell(
              _columns[9],
              _tableText(record.punchOut, muted: record.punchOut == '-'),
            ),
            _cell(
              _columns[10],
              _tableText(
                record.totalWorkingHours,
                muted: record.totalWorkingHours == '-',
              ),
            ),
            _cell(
              _columns[11],
              _tableText(record.breakTime, muted: record.breakTime == '-'),
            ),
            _cell(
              _columns[12],
              _tableText(record.fine, muted: record.fine == '-'),
            ),
            _cell(
              _columns[13],
              _actionCell(record, background: bg),
              last: true,
            ),
          ],
        ),
      ),
    );
  }

  double _desktopTableHeight(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final desired = screenHeight - 180;
    return desired.clamp(_desktopTableMinHeight, _desktopTableMaxHeight);
  }

  Widget _headerCell(int index, AppPalette colors) {
    switch (index) {
      case 0:
        return _headerFilter(
          values: _employeeCodeFilters,
          label: 'Emp code',
          icon: Icons.badge_outlined,
          items: _optionItems(
            widget.records.map((record) => record.employee.empCode),
            'No emp code',
          ),
          onChanged: (values) => _setFilters(employeeCodeFilters: values),
        );
      case 1:
        return _headerFilter(
          values: _employeeNameFilters,
          label: 'Emp name',
          icon: Icons.person_search_outlined,
          items: _optionItems(
            widget.records.map((record) => record.employeeName),
            'No emp name',
          ),
          onChanged: (values) => _setFilters(employeeNameFilters: values),
        );
      case 2:
        return _headerFilter(
          values: _branchFilters,
          label: 'Branch',
          icon: Icons.account_tree_outlined,
          items: _optionItems(
            widget.records.map((record) => record.branch),
            'No branch',
          ),
          onChanged: (values) => _setFilters(branchFilters: values),
        );
      case 3:
        return _headerFilter(
          values: _departmentFilters,
          label: 'Department',
          icon: Icons.groups_2_outlined,
          items: _optionItems(
            widget.records.map((record) => record.department),
            'No department',
          ),
          onChanged: (values) => _setFilters(departmentFilters: values),
        );
      case 4:
        return _headerFilter(
          values: _designationFilters,
          label: 'Designation',
          icon: Icons.work_outline_rounded,
          items: _optionItems(
            widget.records.map((record) => record.designation),
            'No designation',
          ),
          onChanged: (values) => _setFilters(designationFilters: values),
        );
      case 5:
        return _headerFilter(
          values: _shiftNameFilters,
          label: 'Shift name',
          icon: Icons.schedule_outlined,
          items: _optionItems(
            widget.records.map((record) => record.shiftName),
            'No shift',
          ),
          onChanged: (values) => _setFilters(shiftNameFilters: values),
        );
      case 6:
        return _headerFilter(
          values: _dateFilters,
          label: 'Date',
          icon: Icons.date_range_rounded,
          items: _dateOptionItems(),
          onChanged: (values) => _setFilters(dateFilters: values),
        );
      case 7:
        return _headerFilter(
          values: _statusFilters,
          label: 'Status',
          icon: Icons.verified_outlined,
          items: _optionItems(
            widget.records.map((record) => record.statusLabel),
            'No status',
          ),
          onChanged: (values) => _setFilters(statusFilters: values),
        );
      default:
        return _heading(_columns[index].label, colors);
    }
  }

  Widget _compactList() {
    final filtered = _filteredRecords;
    final visibleCount = math.min(_visibleCount, filtered.length);
    final rows = filtered.take(visibleCount).toList(growable: false);
    final hasMore = visibleCount < filtered.length;
    final height = _compactSurfaceHeight(context);
    return AttendanceCard(
      child: SizedBox(
        height: height,
        child: filtered.isEmpty
            ? _compactEmpty()
            : ListView.separated(
                controller: _compactScroll,
                primary: false,
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.sm,
                  AppSpacing.sm,
                  AppSpacing.sm,
                  AppSpacing.xxl + 64,
                ),
                itemCount: rows.length + (hasMore ? 1 : 0),
                separatorBuilder: (_, _) =>
                    const SizedBox(height: AppSpacing.sm),
                itemBuilder: (context, index) {
                  if (index >= rows.length) return _compactLoadingMore();
                  return _compactRecordCard(rows[index], index);
                },
              ),
      ),
    );
  }

  Widget _compactRecordCard(_RegisterRecord record, int index) {
    final colors = context.colors;
    final bg = _rowBackground(record, index);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(
          color: record.rejected
              ? AppColors.error.withValues(alpha: 0.46)
              : record.dirty
              ? AppColors.warning.withValues(alpha: 0.46)
              : colors.softBorder,
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              _employeeCode(record),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      record.employeeName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 0,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Row(
                      children: [
                        Icon(
                          Icons.account_tree_outlined,
                          size: 14,
                          color: colors.textTertiary,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            record.branch,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Text(
                formatDate(record.day),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textTertiary,
                  fontSize: 11,
                  fontWeight: FontWeight.w800,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                flex: 12,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: _statusChip(record),
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 10,
                child: _compactPunchValue(
                  label: 'Punch in',
                  value: record.punchIn,
                  icon: Icons.login_rounded,
                  accent: AppColors.success,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: 10,
                child: _compactPunchValue(
                  label: 'Punch out',
                  value: record.punchOut,
                  icon: Icons.logout_rounded,
                  accent: AppColors.error,
                ),
              ),
              if (widget.canEdit) ...[
                const SizedBox(width: AppSpacing.xs),
                _actionIcon(
                  label: 'Edit',
                  icon: Icons.edit_outlined,
                  background: bg,
                  onPressed: () => widget.onEdit(record),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _compactPunchValue({
    required String label,
    required String value,
    required IconData icon,
    required Color accent,
  }) {
    final colors = context.colors;
    final muted = value.trim().isEmpty || value.trim() == '-';
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 15, color: muted ? colors.textTertiary : accent),
        const SizedBox(width: 4),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textTertiary,
                  fontSize: 9.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0,
                ),
              ),
              const SizedBox(height: 1),
              Text(
                muted ? '-' : value.trim(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: muted ? colors.textTertiary : colors.textPrimary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                  letterSpacing: 0,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _compactLoadingMore() {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.md),
      child: Center(
        child: Text(
          'Loading more...',
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
    );
  }

  double _compactSurfaceHeight(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final desired = screenHeight - 330;
    return desired.clamp(_compactSurfaceMinHeight, _compactSurfaceMaxHeight);
  }

  Widget _fixedCell(double width, Widget child, {bool first = false}) {
    return SizedBox(
      width: width,
      child: Padding(
        padding: EdgeInsets.only(
          left: first ? AppSpacing.lg : AppSpacing.sm,
          right: AppSpacing.sm,
        ),
        child: Align(alignment: Alignment.centerLeft, child: child),
      ),
    );
  }

  Color _rowBackground(_RegisterRecord record, int index) {
    final colors = context.colors;
    return record.rejected
        ? AppTableColors.errorRow(colors)
        : record.dirty
        ? AppTableColors.warningRow(colors)
        : AppTableColors.row(colors, index);
  }

  bool _syncDesktopHorizontal(
    ScrollNotification notification,
    ScrollController target,
  ) {
    if (notification.metrics.axis != Axis.horizontal ||
        _syncingDesktopHorizontal ||
        !target.hasClients) {
      return false;
    }
    final targetPosition = target.position;
    final nextOffset = notification.metrics.pixels
        .clamp(0.0, targetPosition.maxScrollExtent)
        .toDouble();
    if ((target.offset - nextOffset).abs() < 0.5) return false;
    _syncingDesktopHorizontal = true;
    target.jumpTo(nextOffset);
    _syncingDesktopHorizontal = false;
    return false;
  }

  void showCompactFilterSheet() => _showCompactFilterSheet();

  void _showCompactFilterSheet() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: context.isHrmsClay
          ? context.hrmsClay.porcelain
          : context.colors.surface,
      barrierColor: AppColors.scrim,
      shape: RoundedRectangleBorder(
        borderRadius: const BorderRadius.vertical(
          top: Radius.circular(AppRadius.lg),
        ),
        side: context.isHrmsClay
            ? BorderSide(color: context.hrmsClay.border)
            : BorderSide.none,
      ),
      builder: (sheetContext) => StatefulBuilder(
        builder: (context, setSheet) {
          void changed(VoidCallback apply) {
            apply();
            setSheet(() {});
          }

          return Padding(
            padding: EdgeInsets.only(
              left: AppSpacing.lg,
              right: AppSpacing.lg,
              top: AppSpacing.md,
              bottom:
                  AppSpacing.lg + MediaQuery.viewInsetsOf(sheetContext).bottom,
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Center(
                    child: Container(
                      width: 40,
                      height: 4,
                      decoration: BoxDecoration(
                        color: sheetContext.colors.border,
                        borderRadius: BorderRadius.circular(AppRadius.pill),
                      ),
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Filters',
                          style: TextStyle(
                            color: sheetContext.colors.textPrimary,
                            fontSize: sheetContext.sectionTitleSize,
                            fontWeight: FontWeight.w800,
                            letterSpacing: 0,
                          ),
                        ),
                      ),
                      if (_activeFilterCount > 0)
                        TextButton(
                          onPressed: () => changed(_clearAllFilters),
                          child: const Text('Clear all'),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _employeeCodeFilters,
                    label: 'Emp code',
                    icon: Icons.badge_outlined,
                    items: _optionItems(
                      widget.records.map((record) => record.employee.empCode),
                      'No emp code',
                    ),
                    onChanged: (values) =>
                        changed(() => _setFilters(employeeCodeFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _employeeNameFilters,
                    label: 'Emp name',
                    icon: Icons.person_search_outlined,
                    items: _optionItems(
                      widget.records.map((record) => record.employeeName),
                      'No emp name',
                    ),
                    onChanged: (values) =>
                        changed(() => _setFilters(employeeNameFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _branchFilters,
                    label: 'Branch',
                    icon: Icons.account_tree_outlined,
                    items: _optionItems(
                      widget.records.map((record) => record.branch),
                      'No branch',
                    ),
                    onChanged: (values) =>
                        changed(() => _setFilters(branchFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _departmentFilters,
                    label: 'Department',
                    icon: Icons.groups_2_outlined,
                    items: _optionItems(
                      widget.records.map((record) => record.department),
                      'No department',
                    ),
                    onChanged: (values) =>
                        changed(() => _setFilters(departmentFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _designationFilters,
                    label: 'Designation',
                    icon: Icons.work_outline_rounded,
                    items: _optionItems(
                      widget.records.map((record) => record.designation),
                      'No designation',
                    ),
                    onChanged: (values) =>
                        changed(() => _setFilters(designationFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _shiftNameFilters,
                    label: 'Shift name',
                    icon: Icons.schedule_outlined,
                    items: _optionItems(
                      widget.records.map((record) => record.shiftName),
                      'No shift',
                    ),
                    onChanged: (values) =>
                        changed(() => _setFilters(shiftNameFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _dateFilters,
                    label: 'Date',
                    icon: Icons.date_range_rounded,
                    items: _dateOptionItems(),
                    onChanged: (values) =>
                        changed(() => _setFilters(dateFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _compactFilterSelect(
                    values: _statusFilters,
                    label: 'Status',
                    icon: Icons.verified_outlined,
                    items: _optionItems(
                      widget.records.map((record) => record.statusLabel),
                      'No status',
                    ),
                    onChanged: (values) =>
                        changed(() => _setFilters(statusFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  AppButton(
                    label: 'Done',
                    fullWidth: true,
                    keepLabelOnMobile: true,
                    onPressed: () => Navigator.of(sheetContext).maybePop(),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _compactFilterSelect({
    required Set<String> values,
    required String label,
    required IconData icon,
    required List<AppSearchableItem<String>> items,
    required ValueChanged<Set<String>> onChanged,
  }) {
    return AppSearchableMultiSelect<String>(
      values: values,
      label: label,
      allLabel: label.toUpperCase(),
      icon: icon,
      searchHint: 'Search',
      items: items,
      onChanged: onChanged,
      showLabel: true,
      minTriggerHeight: 42,
      menuMinWidth: 280,
      showSelectAll: true,
      showClearButton: false,
      showFooterActions: true,
    );
  }

  Widget _compactEmpty() {
    return const Center(
      child: EmptyState(
        embedded: true,
        title: 'No matching records',
        message: 'Try different filters or search.',
      ),
    );
  }

  Widget _headerFilter({
    required Set<String> values,
    required String label,
    required IconData icon,
    required List<AppSearchableItem<String>> items,
    required ValueChanged<Set<String>> onChanged,
  }) {
    return AppSearchableMultiSelect<String>(
      values: values,
      label: label,
      allLabel: label.toUpperCase(),
      icon: icon,
      searchHint: 'Search',
      items: items,
      onChanged: onChanged,
      minTriggerHeight: 44,
      menuMinWidth: 296,
      showSelectAll: true,
      showClearButton: false,
      showFooterActions: true,
      tableHeaderTrigger: true,
    );
  }

  Widget _employeeCode(_RegisterRecord record) {
    final code = record.employee.empCode.trim();
    if (code.isEmpty) {
      return Text(
        '-',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: context.colors.textTertiary,
          fontSize: 12,
          fontWeight: FontWeight.w700,
        ),
      );
    }
    return EmployeeCodeChip(code, dense: true);
  }

  Widget _statusChip(_RegisterRecord record) {
    return AppChip(
      label: record.statusLabel,
      icon: record.style.icon,
      variant: _statusVariant(record),
      dense: true,
    );
  }

  AppChipVariant _statusVariant(_RegisterRecord record) {
    if (record.rejected) return AppChipVariant.danger;
    if (record.dirty) return AppChipVariant.warning;
    switch (record.normalizedCode) {
      case 'FD':
      case 'PL':
        return AppChipVariant.success;
      case 'HD':
      case 'LWP':
        return AppChipVariant.info;
      case 'A':
        return AppChipVariant.danger;
      case 'WO':
      case 'H':
      default:
        return AppChipVariant.neutral;
    }
  }

  Widget _actionCell(_RegisterRecord record, {required Color background}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (widget.canEdit)
          _actionIcon(
            label: 'Edit',
            icon: Icons.edit_outlined,
            background: background,
            onPressed: () => widget.onEdit(record),
          ),
      ],
    );
  }

  Widget _actionIcon({
    required String label,
    required IconData icon,
    required Color background,
    required VoidCallback onPressed,
  }) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final hoverBackground = AppTableColors.hover(colors);
    final contrastBackground = clay.isDark
        ? (background.computeLuminance() >= hoverBackground.computeLuminance()
              ? background
              : hoverBackground)
        : (background.computeLuminance() <= hoverBackground.computeLuminance()
              ? background
              : hoverBackground);
    final actionInk = context.isHrmsClay
        ? clay.semanticInk(AppColors.primary, background: contrastBackground)
        : AppColors.primary;
    return Tooltip(
      message: label,
      child: IconButton(
        onPressed: onPressed,
        icon: Icon(icon, size: 19),
        color: actionInk,
        hoverColor: AppColors.primary.withValues(alpha: 0.06),
        focusColor: AppColors.primary.withValues(alpha: 0.10),
        constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
        padding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        style: IconButton.styleFrom(
          foregroundColor: actionInk,
          disabledForegroundColor: colors.textTertiary,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppRadius.sm),
          ),
        ),
      ),
    );
  }

  Widget _cell(
    _RegisterColumn column,
    Widget child, {
    bool first = false,
    bool last = false,
  }) {
    return Expanded(
      flex: column.flex,
      child: Padding(
        padding: EdgeInsets.only(
          left: first ? AppSpacing.lg : AppSpacing.sm,
          right: last ? AppSpacing.lg : AppSpacing.sm,
        ),
        child: Align(alignment: Alignment.centerLeft, child: child),
      ),
    );
  }

  Widget _heading(String label, AppPalette colors) => Text(
    label.toUpperCase(),
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      color: AppTableColors.headerInk,
      fontSize: 10.5,
      fontWeight: FontWeight.w800,
      letterSpacing: 0,
    ),
  );

  Widget _tableText(String value, {bool strong = false, bool muted = false}) {
    final colors = context.colors;
    final label = value.trim().isEmpty ? '-' : value.trim();
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: muted || label == '-' ? colors.textTertiary : colors.textPrimary,
        fontSize: 12.5,
        fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
        letterSpacing: 0,
      ),
    );
    if (label == '-' || label.length < 18) return text;
    return Tooltip(message: label, child: text);
  }

  int _pageCountFor(int total) =>
      total <= 0 ? 1 : ((total + _desktopPageSize - 1) ~/ _desktopPageSize);

  int _clampedPage(int pageCount) {
    final safePageCount = pageCount < 1 ? 1 : pageCount;
    if (_page < 1) return 1;
    if (_page > safePageCount) return safePageCount;
    return _page;
  }
}
