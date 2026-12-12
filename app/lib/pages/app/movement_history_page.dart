import 'dart:async';

import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/movement_request.dart';
import '../../services/branch_api.dart';
import '../../services/movement_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/movement_ui.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';
import 'sheets.dart';

/// The page header that carries the W4 workforce body inset
/// (`context.workforceHeaderPadding`, `D-401`, frames `92:799` desktop /
/// `93:1127` tablet). Keyed so the banded gutter is measurable from a test
/// rather than inferred from a screenshot.
const Key movementHistoryHeaderKey = ValueKey<String>(
  'movement-history-header',
);

/// Everything under that header — the workspace nav, the workflow strip and the
/// table/card body — at `context.workforceBodyPadding`. Keyed separately so a
/// body that kept the old inherited inset cannot hide behind a correct header.
const Key movementHistoryBodyKey = ValueKey<String>('movement-history-body');

/// Branch-scoped field-trip history and full-filter CSV export for manager-tier
/// users. Large screens use one natural-height table shell with an attached
/// control band; compact screens use employee cards and the shared filter FAB.
class MovementHistoryPage extends StatefulWidget {
  const MovementHistoryPage({super.key});

  @override
  State<MovementHistoryPage> createState() => _MovementHistoryPageState();
}

class _MovementHistoryPageState extends State<MovementHistoryPage> {
  List<MovementReportRow> _rows = const [];
  int _total = 0;
  int _page = 1;
  static const int _limit = 50;
  bool _loading = true;
  bool _exporting = false;
  String? _error;
  bool _didInit = false;
  bool _isAdmin = false;
  String? _selectedBranchId;
  String? _requestStatus;
  String? _tripStatus;
  DateTime? _from;
  DateTime? _to;
  List<Branch> _branches = const [];
  final TextEditingController _search = TextEditingController();
  final PagedListController _tableController = PagedListController();
  Timer? _searchDebounce;
  int _fetchSeq = 0;
  bool? _lastUseDataTable;
  bool _hasLoadedAny = false;

  static const _requestStatusOptions = <AppSearchableItem<String?>>[
    AppSearchableItem<String?>('pending', 'Pending request'),
    AppSearchableItem<String?>('approved', 'Approved request'),
    AppSearchableItem<String?>('rejected', 'Rejected request'),
    AppSearchableItem<String?>('cancelled', 'Cancelled request'),
  ];
  static const _tripStatusOptions = <AppSearchableItem<String?>>[
    AppSearchableItem<String?>('active', 'Active trip'),
    AppSearchableItem<String?>('completed', 'Completed trip'),
    AppSearchableItem<String?>('force_stopped', 'Force-stopped trip'),
    AppSearchableItem<String?>('auto_completed', 'Auto-completed trip'),
    AppSearchableItem<String?>('review_required', 'Awaiting manager review'),
  ];

  @override
  void initState() {
    super.initState();
    _search.addListener(_onSearch);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final useDataTable = context.useDataTable;
    if (_didInit) {
      final switchedToCompact = _lastUseDataTable == true && !useDataTable;
      _lastUseDataTable = useDataTable;
      if (switchedToCompact) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !context.useDataTable) unawaited(_fetchCompact());
        });
      }
      return;
    }
    _didInit = true;
    _lastUseDataTable = useDataTable;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    unawaited(_loadBranches());
    if (!useDataTable) unawaited(_fetchCompact());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _tableController.dispose();
    _search
      ..removeListener(_onSearch)
      ..dispose();
    super.dispose();
  }

  void _onSearch() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      setState(() => _page = 1);
      if (!context.useDataTable) unawaited(_fetchCompact());
    });
  }

  Future<void> _loadBranches() async {
    if (!_isAdmin) return;
    try {
      final branches = await context.read<BranchApi>().listAll();
      if (mounted) setState(() => _branches = branches);
    } catch (_) {
      // The report remains server-scoped. A later page refresh/re-entry retries
      // this authoritative catalog instead of inferring options from 50 rows.
    }
  }

  static String? _ymd(DateTime? date) => date == null
      ? null
      : '${date.year.toString().padLeft(4, '0')}-'
            '${date.month.toString().padLeft(2, '0')}-'
            '${date.day.toString().padLeft(2, '0')}';

  Future<({List<MovementReportRow> rows, int total})> _reportPage({
    required int page,
    required int limit,
  }) => context.read<MovementApi>().reports(
    page: page,
    limit: limit,
    requestStatus: _requestStatus,
    tripStatus: _tripStatus,
    branchId: _isAdmin ? _selectedBranchId : null,
    from: _ymd(_from),
    to: _ymd(_to),
    search: _search.text.trim(),
  );

  Future<PagedResult<MovementReportRow>> _fetchTablePage(
    int page,
    int limit,
  ) async {
    final result = await _reportPage(page: page, limit: limit);
    return PagedResult(result.rows, result.total);
  }

  Future<void> _fetchCompact() async {
    final seq = ++_fetchSeq;
    final requestedPage = _page;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _reportPage(page: requestedPage, limit: _limit);
      if (!mounted || seq != _fetchSeq) return;
      final pageCount = result.total == 0
          ? 1
          : ((result.total + _limit - 1) ~/ _limit);
      if (requestedPage > pageCount) {
        setState(() => _page = pageCount);
        await _fetchCompact();
        return;
      }
      setState(() {
        _rows = result.rows;
        _total = result.total;
        _loading = false;
        _hasLoadedAny = true;
      });
    } on DioException catch (error) {
      if (!mounted || seq != _fetchSeq) return;
      setState(() {
        _loading = false;
        _error = error.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load trip reports. Please try again.';
      });
    } catch (_) {
      if (!mounted || seq != _fetchSeq) return;
      setState(() {
        _loading = false;
        _error = 'Could not load trip reports. Please try again.';
      });
    }
  }

  void _applyScopeChange(VoidCallback update) {
    setState(() {
      update();
      _page = 1;
    });
    if (!context.useDataTable) unawaited(_fetchCompact());
  }

  void _setRequestStatus(String? value) =>
      _applyScopeChange(() => _requestStatus = value);

  void _setTripStatus(String? value) =>
      _applyScopeChange(() => _tripStatus = value);

  void _setBranch(String? value) =>
      _applyScopeChange(() => _selectedBranchId = value);

  void _setDateFilter(String? value) {
    if (value == null) {
      _applyScopeChange(() {
        _from = null;
        _to = null;
      });
      return;
    }
    if (value == 'choose') _pickRange();
  }

  Future<void> _pickRange() async {
    final now = DateTime.now();
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      title: 'Trip report date range',
      firstDate: DateTime(2020),
      lastDate: now,
      initialRange: DateTimeRange(
        start: _from ?? DateTime(now.year, now.month, 1),
        end: _to ?? now,
      ),
    );
    if (picked == null) return;
    _applyScopeChange(() {
      _from = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _to = DateTime(picked.end.year, picked.end.month, picked.end.day);
    });
  }

  Future<void> _refreshCurrent() async {
    if (context.useDataTable) {
      _tableController.refresh();
      return;
    }
    await _fetchCompact();
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await context.read<MovementApi>().exportReportsCsv(
        requestStatus: _requestStatus,
        tripStatus: _tripStatus,
        branchId: _isAdmin ? _selectedBranchId : null,
        from: _ymd(_from),
        to: _ymd(_to),
        search: _search.text.trim(),
      );
      await saveBytes(
        name: 'trip-report-${_ymd(_from) ?? 'all'}-to-${_ymd(_to) ?? 'all'}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Downloaded the trip report.');
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not download the trip report. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  bool get _hasDateRange => _from != null && _to != null;

  bool get _hasFilters =>
      _search.text.trim().isNotEmpty ||
      _requestStatus != null ||
      _tripStatus != null ||
      _selectedBranchId != null ||
      _hasDateRange;

  int get _pageCount => _total == 0 ? 1 : ((_total + _limit - 1) ~/ _limit);

  String get _rangeLabel =>
      _hasDateRange ? '${formatDate(_from)} - ${formatDate(_to)}' : 'Any date';

  Object get _reportScopeKey => (
    _selectedBranchId,
    _requestStatus,
    _tripStatus,
    _ymd(_from),
    _ymd(_to),
    _search.text.trim(),
  );

  List<FilterSpec> get _filters => [
    if (_isAdmin)
      FilterSpec(
        label: 'Branch',
        allLabel: 'All branches',
        value: _selectedBranchId,
        options: [
          for (final branch in _branches)
            AppSearchableItem<String?>(branch.id, branch.name),
        ],
        icon: Icons.apartment_outlined,
        onChanged: _setBranch,
      ),
    FilterSpec(
      label: 'Request status',
      allLabel: 'All request statuses',
      value: _requestStatus,
      options: _requestStatusOptions,
      icon: Icons.fact_check_outlined,
      onChanged: _setRequestStatus,
    ),
    FilterSpec(
      label: 'Trip status',
      allLabel: 'All trip statuses',
      value: _tripStatus,
      options: _tripStatusOptions,
      icon: Icons.route_outlined,
      onChanged: _setTripStatus,
    ),
    FilterSpec(
      label: 'Requested date',
      allLabel: 'Any requested date',
      value: _hasDateRange ? 'current' : null,
      options: [
        AppSearchableItem<String?>(
          'choose',
          _hasDateRange ? 'Change date range...' : 'Choose date range...',
        ),
        if (_hasDateRange) AppSearchableItem<String?>('current', _rangeLabel),
      ],
      icon: Icons.date_range_rounded,
      onChanged: _setDateFilter,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return AppShell(activeNav: 'movement-reports', child: _body());
  }

  /// Extra scroll room under the body so the floating filter FAB never sits on
  /// top of the last card. The body's own bottom pad supplies the rest.
  static const double _fabClearance = 80;

  /// The page-level gutter is the W4 workforce body (`D-401`).
  ///
  /// It used to be inherited: the page passed no `horizontalPadding`, so
  /// `AttendanceContent` fell back to `context.isCompact ? 16 : 24` — a TWO-way
  /// switch on `Responsive`, whose edge is 900. The contract's edges are 600 and
  /// 1024, so a 700px tablet took a phone's 16 and a 1000px window took a
  /// desktop's 24, where `92:799` and `93:1127` both pad 28. The header owns the
  /// body's top pad and the gap below it; everything under it starts at 0 and
  /// spends the bottom pad.
  Widget _body() {
    final desktop = context.useDataTable;
    return Stack(
      children: [
        RefreshIndicator(
          onRefresh: _refreshCurrent,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: EdgeInsets.only(bottom: desktop ? 0 : _fabClearance),
            children: [
              AttendanceContent(
                // The gutter is named by the contract below, not inherited from
                // this widget's `isCompact` default.
                horizontalPadding: 0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      key: movementHistoryHeaderKey,
                      padding: context.workforceHeaderPadding,
                      child: MovementPageHeader(
                        title: 'Trip reports',
                        icon: Icons.route_outlined,
                        countLabel: _hasLoadedAny ? '$_total records' : null,
                        actions: desktop
                            ? const []
                            : [
                                AppButton(
                                  label: _exporting
                                      ? 'Preparing report'
                                      : 'Download CSV',
                                  icon: Icons.download_rounded,
                                  variant: AppButtonVariant.secondary,
                                  forceIconOnly: true,
                                  loading: _exporting,
                                  onPressed: _exporting ? null : _export,
                                ),
                              ],
                      ),
                    ),
                    Padding(
                      key: movementHistoryBodyKey,
                      padding: context.workforceBodyPadding,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const MovementWorkspaceNav(
                            active: 'movement-reports',
                          ),
                          const SizedBox(height: AppSpacing.md),
                          const MovementWorkflowStrip(currentStep: 3),
                          const SizedBox(height: AppSpacing.md),
                          if (desktop)
                            _desktopTableShell()
                          else
                            _compactContent(),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!desktop && !_loading && _error == null)
          Positioned(
            right: AppSpacing.lg,
            bottom: AppSpacing.lg,
            child: FilterFab(filters: _filters, heroTag: 'trip-report-filters'),
          ),
      ],
    );
  }

  Widget _desktopTableShell() {
    final filters = _filters;
    final filtersByLabel = {for (final filter in filters) filter.label: filter};
    return AppPagedDataTable<MovementReportRow>(
      controller: _tableController,
      refreshKey: _reportScopeKey,
      pageSize: _limit,
      fetch: _fetchTablePage,
      naturalHeight: true,
      minTableWidth: 1380,
      padding: EdgeInsets.zero,
      controlBand: FilterToolbar(
        searchController: _search,
        searchHint: 'Search employee, Emp code, branch, or purpose',
        fieldWidth: 178,
        actions: [
          AppButton(
            label: _exporting ? 'Preparing report...' : 'Download CSV',
            icon: Icons.download_rounded,
            variant: AppButtonVariant.secondary,
            loading: _exporting,
            onPressed: _exporting ? null : _export,
          ),
        ],
      ),
      columnFilters: {
        if (filtersByLabel['Branch'] != null) 2: filtersByLabel['Branch']!,
        3: filtersByLabel['Requested date']!,
        5: filtersByLabel['Request status']!,
        6: filtersByLabel['Trip status']!,
      },
      loadErrorMessage:
          'Could not load trip reports. Check your connection and retry.',
      errorBuilder: (_, _, retry) => AppErrorState(
        message: 'Could not load trip reports. Please try again.',
        onRetry: retry,
      ),
      emptyBuilder: (_) => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
        child: _emptyState(),
      ),
      columns: const [
        DataColumn(label: Text('EMP CODE')),
        DataColumn(label: Text('EMPLOYEE')),
        DataColumn(label: Text('BRANCH')),
        DataColumn(label: Text('REQUESTED')),
        DataColumn(label: Text('PURPOSE')),
        DataColumn(label: Text('REQUEST STATUS')),
        DataColumn(label: Text('TRIP STATUS')),
        DataColumn(label: Text('STARTED')),
        DataColumn(label: Text('DISTANCE'), numeric: true),
        DataColumn(label: Text('GPS POINTS'), numeric: true),
      ],
      cellsBuilder: (_, row, _) => _dataCells(row),
      onTotalChanged: (total) {
        if (!mounted || (_hasLoadedAny && _total == total)) return;
        setState(() {
          _total = total;
          _hasLoadedAny = true;
        });
      },
    );
  }

  Widget _compactContent() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        FilterToolbar(
          searchController: _search,
          searchHint: 'Search trips',
          filters: _filters,
          externalCompactFilterTrigger: true,
        ),
        const SizedBox(height: AppSpacing.md),
        if (_loading)
          const SizedBox(height: 240, child: BrandLoadingView())
        else if (_error != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: AppErrorState(message: _error!, onRetry: _fetchCompact),
          )
        else if (_rows.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
            child: _emptyState(),
          )
        else ...[
          for (var index = 0; index < _rows.length; index++) ...[
            if (index > 0) const SizedBox(height: AppSpacing.md),
            _card(_rows[index]),
          ],
          if (_pageCount > 1) ...[
            const SizedBox(height: AppSpacing.sm),
            _compactPager(),
          ],
        ],
      ],
    );
  }

  Widget _emptyState() => _hasFilters
      ? const EmptyState(
          title: 'No matching trips',
          message:
              'Clear an active field with its x or choose a different date range.',
        )
      : const EmptyState(
          title: 'No trip records',
          message: 'Approved field trips will appear here after they are used.',
        );

  Future<void> _openRow(MovementReportRow row) async {
    await openMovementSheet(context, row.requestId, onChanged: _refreshCurrent);
  }

  List<DataCell> _dataCells(MovementReportRow row) {
    void open() => unawaited(_openRow(row));
    return [
      DataCell(
        SizedBox(
          width: 96,
          child: Text(
            _valueOrDash(row.employeeCode),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        onTap: open,
      ),
      DataCell(
        SizedBox(
          width: 160,
          child: Text(
            _valueOrDash(row.employeeName),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        onTap: open,
      ),
      DataCell(
        SizedBox(
          width: 140,
          child: Text(
            _valueOrDash(row.branchName),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        onTap: open,
      ),
      DataCell(
        Text(row.createdAt == null ? '—' : formatDate(row.createdAt)),
        onTap: open,
      ),
      DataCell(
        SizedBox(
          width: 220,
          child: Text(
            row.purpose,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        onTap: open,
      ),
      DataCell(_requestChip(row.requestStatus), onTap: open),
      DataCell(_tripChip(row), onTap: open),
      DataCell(
        Text(row.startedAt == null ? '—' : formatDateTime(row.startedAt)),
        onTap: open,
      ),
      DataCell(
        Text(row.distanceM == null ? '—' : _distance(row.distanceM!)),
        onTap: open,
      ),
      DataCell(
        Text(row.pointCount == null ? '—' : '${row.pointCount}'),
        onTap: open,
      ),
    ];
  }

  Widget _compactPager() {
    final colors = context.colors;
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        IconButton(
          tooltip: 'Previous page',
          onPressed: _page > 1
              ? () {
                  setState(() => _page -= 1);
                  unawaited(_fetchCompact());
                }
              : null,
          icon: const Icon(Icons.chevron_left_rounded),
        ),
        Flexible(
          child: Text(
            'Page $_page of $_pageCount - $_total records',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        IconButton(
          tooltip: 'Next page',
          onPressed: _page < _pageCount
              ? () {
                  setState(() => _page += 1);
                  unawaited(_fetchCompact());
                }
              : null,
          icon: const Icon(Icons.chevron_right_rounded),
        ),
      ],
    );
  }

  Widget _card(MovementReportRow row) {
    final colors = context.colors;
    return MovementClayCard(
      onTap: () async {
        await _openRow(row);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    EmployeeCodeChip(row.employeeCode),
                    if ((row.employeeCode ?? '').trim().isNotEmpty)
                      const SizedBox(height: AppSpacing.xs),
                    Text(
                      _valueOrDash(row.employeeName),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        height: 1.2,
                      ),
                    ),
                    if ((row.branchName ?? '').trim().isNotEmpty) ...[
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        row.branchName!.trim(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Icon(Icons.chevron_right_rounded, color: colors.textTertiary),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [_requestChip(row.requestStatus), _tripChip(row)],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            row.purpose,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.35,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Wrap(
            spacing: AppSpacing.md,
            runSpacing: AppSpacing.sm,
            children: [
              if (row.createdAt != null)
                _metadata(
                  Icons.event_outlined,
                  'Requested ${formatDate(row.createdAt)}',
                ),
              if (row.startedAt != null)
                _metadata(
                  Icons.play_circle_outline_rounded,
                  'Started ${formatDateTime(row.startedAt)}',
                ),
              if (row.distanceM != null)
                _metadata(Icons.route_outlined, _distance(row.distanceM!)),
              if (row.pointCount != null)
                _metadata(
                  Icons.location_on_outlined,
                  '${row.pointCount} GPS points',
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _requestChip(String status) {
    final visual = MovementStatusVisual.of(status, context.colors);
    return AppChip(
      label: visual.label,
      variant: visual.variant,
      icon: visual.icon,
      dense: true,
    );
  }

  Widget _tripChip(MovementReportRow row) {
    final visual = MovementStatusVisual.of(
      row.completionReviewRequired ? 'review_required' : row.sessionStatus,
      context.colors,
    );
    return AppChip(
      label: visual.label,
      variant: visual.variant,
      icon: visual.icon,
      dense: true,
    );
  }

  Widget _metadata(IconData icon, String label) {
    final colors = context.colors;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 220),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: colors.textSecondary),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              label,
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
    );
  }

  static String _valueOrDash(String? value) =>
      (value ?? '').trim().isEmpty ? '—' : value!.trim();

  static String _distance(int metres) =>
      metres >= 1000 ? '${(metres / 1000).toStringAsFixed(1)} km' : '$metres m';
}
