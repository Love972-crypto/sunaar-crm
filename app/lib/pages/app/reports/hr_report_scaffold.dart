import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/date_format.dart';
import '../../../core/hrms_clay.dart';
import '../../../core/responsive.dart';
import '../../../core/snackbars.dart';
import '../../../core/theme.dart';
import '../../../models/branch.dart';
import '../../../models/hr_report.dart';
import '../../../services/branch_api.dart';
import '../../../state/app_state.dart';
import '../../../widgets/app_button.dart';
import '../../../widgets/app_paged_data_table.dart';
import '../../../widgets/app_searchable_select.dart';
import '../../../widgets/attendance_ui.dart';
import '../../../widgets/empty_state.dart';
import '../../../widgets/filter_bar.dart';
import '../../../widgets/filter_toolbar.dart';
import '../../../widgets/paged_list_view.dart';
import '../app_shell.dart';

typedef HrReportFetch<T> =
    Future<HrReportPage<T>> Function({
      required String from,
      required String to,
      required int page,
      required int limit,
      String? branchId,
      String? search,
      required Map<String, String?> filters,
    });

typedef HrReportExport =
    Future<Uint8List> Function({
      required String from,
      required String to,
      String? branchId,
      String? search,
      required Map<String, String?> filters,
    });

typedef HrReportOptionsLoader =
    Future<List<AppSearchableItem<String?>>> Function({
      required String from,
      required String to,
      String? branchId,
    });

/// A report-specific categorical filter. Branch and date are owned by the
/// shared scaffold; pages declare only their actual business dimensions.
class HrReportFilterDefinition {
  const HrReportFilterDefinition({
    required this.keyName,
    required this.label,
    required this.allLabel,
    required this.icon,
    this.options = const [],
    this.loadOptions,
  });

  final String keyName;
  final String label;
  final String allLabel;
  final IconData icon;
  final List<AppSearchableItem<String?>> options;
  final HrReportOptionsLoader? loadOptions;
}

/// One atomic report column. [filterKey] is present only when the business
/// field genuinely benefits from a searchable header filter.
class HrReportColumn<T> {
  const HrReportColumn({
    required this.label,
    required this.cellBuilder,
    this.filterKey,
    this.numeric = false,
  });

  final String label;
  final Widget Function(BuildContext context, T row) cellBuilder;
  final String? filterKey;
  final bool numeric;
}

class _ResolvedHrFilter {
  const _ResolvedHrFilter(this.keyName, this.spec);
  final String keyName;
  final FilterSpec spec;
}

/// Shared, exact-paged anatomy for Daily Punch, Working Hours, Leave Taken,
/// Corrections and Overtime. Desktop uses [AppPagedDataTable] at >=1024 with
/// meaningful filters in matching headers. Compact uses one [FilterFab] with
/// the same filter objects/order and a 50-at-a-time card list.
class HrReportScaffold<T> extends StatefulWidget {
  const HrReportScaffold({
    super.key,
    required this.surface,
    required this.title,
    required this.icon,
    required this.subtitle,
    required this.fetch,
    required this.exportCsv,
    required this.columns,
    this.filters = const [],
    this.filterOrder = const ['branch', 'date'],
    this.searchHint = 'Search employee, code, branch...',
    this.emptyTitle = 'No data in this range',
    this.emptyMessage =
        'No matching records fall in the selected branch and dates.',
    this.summaryBuilder,
    this.infoBuilder,
    this.notice,
    this.minTableWidth = 960,
    this.adoptedPageGutter = false,
    this.headerKey,
    this.bodyKey,
  });

  /// Opt-in, one report screen at a time, to the measured page-gutter contract
  /// (`D-401`): the header and the body share ONE inset, banded by `anvBandFor`
  /// on 600/1024 rather than by `Responsive`'s 900 edge.
  ///
  /// Default `false` leaves every report that has not been measured exactly as
  /// it was — `AttendanceContent`'s own inset, the app-wide 16/24 banded on 900
  /// — because applying a contract to a screen whose frames nobody has read
  /// would be a guess. Screens opt in as their wave rebuilds them (`D-016`).
  ///
  /// When `true` the caller also supplies [headerKey] and [bodyKey]; the band
  /// test measures the rendered rectangles those keys name, not this flag.
  final bool adoptedPageGutter;

  /// Keys on the two page-level gutter blocks, owned by the screen so its own
  /// test file can name them. Null on the un-adopted path.
  final Key? headerKey;
  final Key? bodyKey;

  final String surface;
  final String title;
  final IconData icon;
  final String subtitle;

  /// An approved in-product notice rendered directly beneath the header, for
  /// the caveat a report must state about its own data. Opt-in per report:
  /// the attendance-record caveat is TRUE for Working hours, Daily punch and
  /// Corrections, and FALSE for Leave taken, whose query never touches
  /// attendance_records (routes/reports.js:1026 — leave_requests only).
  final Widget? notice;

  final HrReportFetch<T> fetch;
  final HrReportExport exportCsv;
  final List<HrReportColumn<T>> columns;
  final List<HrReportFilterDefinition> filters;

  /// Complete compact sheet order. Reserved keys are `branch` and `date`.
  final List<String> filterOrder;
  final String searchHint;
  final String emptyTitle;
  final String emptyMessage;
  final Widget Function(BuildContext context, HrReportPage<T> page)?
  summaryBuilder;
  final Widget Function(BuildContext context, HrReportPage<T> page)?
  infoBuilder;
  final double minTableWidth;

  @override
  State<HrReportScaffold<T>> createState() => _HrReportScaffoldState<T>();
}

class _HrReportScaffoldState<T> extends State<HrReportScaffold<T>> {
  final TextEditingController _searchController = TextEditingController();
  final PagedListController _pageController = PagedListController();
  final Map<String, String?> _filterValues = {};
  final Map<String, List<AppSearchableItem<String?>>> _loadedOptions = {};

  Timer? _searchDebounce;
  String _appliedSearch = '';
  List<Branch> _branches = const [];
  String? _selectedBranchId;
  bool _isAdmin = false;
  bool _didInit = false;
  bool _exporting = false;
  int _optionsRequest = 0;
  HrReportPage<T>? _lastPage;

  late DateTime _from;
  late DateTime _to;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _from = DateTime(now.year, now.month);
    _to = DateTime(now.year, now.month + 1, 0);
    _searchController.addListener(_onSearchChanged);
    for (final filter in widget.filters) {
      _filterValues[filter.keyName] = null;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    unawaited(_loadBranches());
    unawaited(_loadOptionCatalogs());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    _pageController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final next = _searchController.text.trim();
      if (next == _appliedSearch) return;
      setState(() {
        _appliedSearch = next;
        _lastPage = null;
      });
    });
  }

  Future<void> _loadBranches() async {
    if (!_isAdmin) return;
    try {
      final items = <Branch>[];
      var page = 1;
      while (true) {
        final result = await context.read<BranchApi>().list(
          active: true,
          page: page,
          limit: 200,
        );
        items.addAll(result.items);
        if (result.items.isEmpty || items.length >= result.total) break;
        page += 1;
      }
      if (!mounted) return;
      setState(() => _branches = List<Branch>.unmodifiable(items));
    } catch (_) {
      // Report data remains usable; the scoped catalogue can retry on revisit.
    }
  }

  Future<void> _loadOptionCatalogs() async {
    final request = ++_optionsRequest;
    for (final definition in widget.filters) {
      final loader = definition.loadOptions;
      if (loader == null) continue;
      try {
        final options = await loader(
          from: _ymd(_from),
          to: _ymd(_to),
          branchId: _isAdmin ? _selectedBranchId : null,
        );
        if (!mounted || request != _optionsRequest) return;
        setState(() => _loadedOptions[definition.keyName] = options);
      } catch (_) {
        // The report still loads. A failed option catalogue never fabricates
        // values from the current 50-row page.
      }
    }
  }

  static String _ymd(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  String get _rangeLabel => formatDateRange(_from, _to);

  Future<void> _pickDateRange() async {
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      title: '${widget.title} range',
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialRange: DateTimeRange(start: _from, end: _to),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _from = DateTime(picked.start.year, picked.start.month, picked.start.day);
      _to = DateTime(picked.end.year, picked.end.month, picked.end.day);
      _lastPage = null;
    });
    unawaited(_loadOptionCatalogs());
  }

  void _setBranch(String? branchId) {
    if (branchId == _selectedBranchId) return;
    setState(() {
      _selectedBranchId = branchId;
      _lastPage = null;
    });
    unawaited(_loadOptionCatalogs());
  }

  void _setFilter(String keyName, String? value) {
    if (_filterValues[keyName] == value) return;
    setState(() {
      _filterValues[keyName] = value;
      _lastPage = null;
    });
  }

  List<_ResolvedHrFilter> get _resolvedFilters {
    final definitions = {
      for (final definition in widget.filters) definition.keyName: definition,
    };
    final orderedKeys = <String>[
      ...widget.filterOrder,
      for (final definition in widget.filters)
        if (!widget.filterOrder.contains(definition.keyName))
          definition.keyName,
    ];
    final filters = <_ResolvedHrFilter>[];
    for (final keyName in orderedKeys.toSet()) {
      if (keyName == 'branch') {
        if (!_isAdmin) continue;
        filters.add(
          _ResolvedHrFilter(
            keyName,
            FilterSpec(
              label: 'Branch',
              allLabel: 'All branches',
              icon: Icons.apartment_outlined,
              value: _selectedBranchId,
              options: [
                for (final branch in _branches)
                  AppSearchableItem<String?>(branch.id, branch.name),
              ],
              onChanged: _setBranch,
            ),
          ),
        );
        continue;
      }
      if (keyName == 'date') {
        filters.add(
          _ResolvedHrFilter(
            keyName,
            FilterSpec(
              label: 'Date range',
              allLabel: _rangeLabel,
              icon: Icons.date_range_rounded,
              value: 'current',
              clearable: false,
              options: [
                AppSearchableItem<String?>('current', _rangeLabel),
                const AppSearchableItem<String?>(
                  'choose',
                  'Choose another range...',
                ),
              ],
              onChanged: (value) {
                if (value == 'choose') unawaited(_pickDateRange());
              },
            ),
          ),
        );
        continue;
      }
      final definition = definitions[keyName];
      if (definition == null) continue;
      filters.add(
        _ResolvedHrFilter(
          keyName,
          FilterSpec(
            label: definition.label,
            allLabel: definition.allLabel,
            icon: definition.icon,
            value: _filterValues[keyName],
            options: _loadedOptions[keyName] ?? definition.options,
            onChanged: (value) => _setFilter(keyName, value),
          ),
        ),
      );
    }
    return filters;
  }

  Map<String, String?> get _requestFilters => {
    for (final definition in widget.filters)
      definition.keyName: _filterValues[definition.keyName],
  };

  String get _refreshKey => [
    _ymd(_from),
    _ymd(_to),
    _selectedBranchId ?? '',
    _appliedSearch,
    for (final definition in widget.filters)
      '${definition.keyName}:${_filterValues[definition.keyName] ?? ''}',
  ].join('|');

  Future<PagedResult<T>> _fetchPage(int page, int limit) async {
    final requestedScope = _refreshKey;
    final result = await widget.fetch(
      from: _ymd(_from),
      to: _ymd(_to),
      page: page,
      limit: limit,
      branchId: _isAdmin ? _selectedBranchId : null,
      search: _appliedSearch.isEmpty ? null : _appliedSearch,
      filters: _requestFilters,
    );
    if (mounted && requestedScope == _refreshKey) {
      setState(() => _lastPage = result);
    }
    return PagedResult<T>(result.rows, result.total);
  }

  Future<void> _exportCsv() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await widget.exportCsv(
        from: _ymd(_from),
        to: _ymd(_to),
        branchId: _isAdmin ? _selectedBranchId : null,
        search: _appliedSearch.isEmpty ? null : _appliedSearch,
        filters: _requestFilters,
      );
      await saveBytes(
        name: '${widget.surface}-${_ymd(_from)}-to-${_ymd(_to)}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) AppSnack.success(context, 'Downloaded ${widget.title}.');
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not download the report. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  void _clearOptionalFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _appliedSearch = '';
      _selectedBranchId = null;
      for (final keyName in _filterValues.keys) {
        _filterValues[keyName] = null;
      }
      _lastPage = null;
    });
    unawaited(_loadOptionCatalogs());
  }

  bool get _hasOptionalConstraint =>
      _appliedSearch.isNotEmpty ||
      _selectedBranchId != null ||
      _filterValues.values.any((value) => value != null);

  Map<int, FilterSpec> _columnFilters(List<_ResolvedHrFilter> resolved) {
    final byKey = {for (final filter in resolved) filter.keyName: filter.spec};
    return {
      for (var index = 0; index < widget.columns.length; index++)
        if (widget.columns[index].filterKey case final keyName?)
          index: ?byKey[keyName],
    };
  }

  List<Widget> _desktopScopeControls(List<_ResolvedHrFilter> resolved) {
    final headerKeys = widget.columns
        .map((column) => column.filterKey)
        .whereType<String>()
        .toSet();
    return [
      for (final filter in resolved)
        if (!headerKeys.contains(filter.keyName)) _scopeControl(filter),
    ];
  }

  Widget _scopeControl(_ResolvedHrFilter resolved) {
    if (resolved.keyName == 'date') {
      return AppButton(
        label: _rangeLabel,
        icon: Icons.date_range_rounded,
        variant: AppButtonVariant.secondary,
        onPressed: _pickDateRange,
      );
    }
    final filter = resolved.spec;
    return SizedBox(
      width: 200,
      child: AppSearchableSelect<String?>(
        value: filter.value,
        label: filter.label,
        showLabel: false,
        icon: filter.icon,
        minTriggerHeight: 42,
        menuMinWidth: 260,
        items: [
          if (filter.clearable)
            AppSearchableItem<String?>(null, filter.allLabel),
          ...filter.options,
        ],
        onChanged: filter.onChanged,
        onClear: filter.isActive ? () => filter.onChanged(null) : null,
      ),
    );
  }

  Widget _downloadButton({required bool compact}) => AppButton(
    label: _exporting ? 'Preparing...' : 'Download',
    icon: Icons.download_rounded,
    variant: AppButtonVariant.secondary,
    loading: _exporting,
    forceIconOnly: compact,
    onPressed: _exporting ? null : _exportCsv,
  );

  Widget _desktopControlBand(List<_ResolvedHrFilter> filters) => FilterToolbar(
    searchController: _searchController,
    searchHint: widget.searchHint,
    actions: [
      ..._desktopScopeControls(filters),
      _downloadButton(compact: false),
    ],
  );

  Widget _compactToolbar() => FilterToolbar(
    searchController: _searchController,
    searchHint: widget.searchHint,
    externalCompactFilterTrigger: true,
    actions: [_downloadButton(compact: true)],
  );

  Widget _empty(BuildContext context) => EmptyState(
    embedded: true,
    title: _hasOptionalConstraint ? 'No matching rows' : widget.emptyTitle,
    message: _hasOptionalConstraint
        ? 'No rows match the active search and filters.'
        : widget.emptyMessage,
    actionLabel: _hasOptionalConstraint ? 'Clear search & filters' : null,
    onAction: _hasOptionalConstraint ? _clearOptionalFilters : null,
  );

  Widget _errorBuilder(BuildContext context, Object error, VoidCallback retry) {
    final code = error is DioException && error.response?.data is Map
        ? (error.response!.data as Map)['error']?.toString()
        : null;
    if (code == 'range_too_large') return _rangeTooLargeHint(context);
    if (code == 'no_branch_assigned') {
      return const EmptyState(
        embedded: true,
        icon: Icons.location_off_rounded,
        title: 'No branch assigned',
        message: 'Ask your admin to assign your account to a branch.',
      );
    }
    return EmptyState(
      embedded: true,
      icon: Icons.cloud_off_rounded,
      title: 'Could not load report',
      message: 'Check your connection and retry.',
      actionLabel: 'Retry',
      onAction: retry,
    );
  }

  Widget _rangeTooLargeHint(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: context.isHrmsClay
            ? context.hrmsClay.raisedDecoration(
                accent: AppColors.warning,
                compact: true,
                radius: AppRadius.md,
              )
            : BoxDecoration(
                color: AppColors.warning.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(
                  color: AppColors.warning.withValues(alpha: 0.28),
                ),
              ),
        child: Row(
          children: [
            const Icon(Icons.event_busy_rounded, color: AppColors.warning),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                'Pick a shorter range (maximum 62 days).',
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final filters = _resolvedFilters;
    final adopted = widget.adoptedPageGutter;

    // ADOPTED: the title block carries the whole page-level inset — the gutter
    // on both sides, the body's top pad above it, the body's section gap below
    // it — and the block under it repeats the same gutter and spends the bottom
    // pad. Both come from ONE pair of getters banded on 600/1024.
    //
    // UN-ADOPTED: exactly what this scaffold has always drawn — the inset
    // `AttendanceContent` resolves for itself, a 12px lead-in above the title
    // and a 12px gap under it. Unchanged for every report that has not been
    // measured, which is why the flag exists at all.
    final EdgeInsets headerPadding = adopted
        ? context.workforceHeaderPadding
        : const EdgeInsets.only(top: AppSpacing.md);
    final EdgeInsets bodyPadding = adopted
        ? context.workforceBodyPadding
        : EdgeInsets.zero;
    // Zero switches the ancestor's own banded inset off, so an adopted page is
    // inset once — by the two blocks below — and not twice.
    final double? contentGutter = adopted ? 0 : null;
    // The gap the title used to carry beneath itself. Adopted, that gap is
    // `headerPadding.bottom`, so the body must open flush or the seam doubles.
    final double bodyLeadIn = adopted ? 0 : AppSpacing.md;

    return AppShell(
      activeNav: 'reports',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: [for (final filter in filters) filter.spec],
              onClearAll: _hasOptionalConstraint ? _clearOptionalFilters : null,
              heroTag: '${widget.surface}-filters',
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AttendanceContent(
            horizontalPadding: contentGutter,
            child: Padding(
              key: widget.headerKey,
              padding: headerPadding,
              child: AttendancePageHeader(
                icon: widget.icon,
                title: widget.title,
              ),
            ),
          ),
          Expanded(
            child: AttendanceContent(
              horizontalPadding: contentGutter,
              child: Padding(
                key: widget.bodyKey,
                padding: bodyPadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!context.useDataTable) ...[
                      SizedBox(height: bodyLeadIn),
                      _compactToolbar(),
                    ],
                    if (_lastPage case final page?) ...[
                      if (widget.infoBuilder != null) ...[
                        const SizedBox(height: AppSpacing.md),
                        widget.infoBuilder!(context, page),
                      ],
                      if (widget.summaryBuilder != null) ...[
                        const SizedBox(height: AppSpacing.md),
                        widget.summaryBuilder!(context, page),
                      ],
                    ],
                    const SizedBox(height: AppSpacing.md),
                    Expanded(
                      child: HrReportTable<T>(
                        fetch: _fetchPage,
                        columns: widget.columns,
                        refreshKey: _refreshKey,
                        controller: _pageController,
                        columnFilters: _columnFilters(filters),
                        controlBand: _desktopControlBand(filters),
                        emptyBuilder: _empty,
                        errorBuilder: _errorBuilder,
                        minTableWidth: widget.minTableWidth,
                        notice: widget.notice,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Responsive row host shared by every HR report. Both modes call the same
/// server fetcher, so compact never drifts from desktop filter/count semantics.
class HrReportTable<T> extends StatelessWidget {
  const HrReportTable({
    super.key,
    required this.fetch,
    required this.columns,
    required this.refreshKey,
    required this.controller,
    required this.columnFilters,
    required this.controlBand,
    required this.emptyBuilder,
    required this.errorBuilder,
    this.minTableWidth = 960,
    this.notice,
  });

  final PagedFetcher<T> fetch;
  final List<HrReportColumn<T>> columns;
  final Object refreshKey;
  final PagedListController controller;
  final Map<int, FilterSpec> columnFilters;
  final Widget controlBand;
  final WidgetBuilder emptyBuilder;
  final PagedErrorBuilder errorBuilder;
  final double minTableWidth;

  /// Rendered above the rows. On the TABLE path it rides the control band; on
  /// the compact path it is the list's scrollable header, so a notice that
  /// wraps to several lines steals scroll extent instead of overflowing the
  /// page — it did, by 25px at 360x800.
  final Widget? notice;

  @override
  Widget build(BuildContext context) {
    if (context.useDataTable) {
      return AppPagedDataTable<T>(
        key: const ValueKey('hr-report-desktop-table'),
        fetch: fetch,
        controller: controller,
        refreshKey: refreshKey,
        pageSize: 50,
        minTableWidth: minTableWidth,
        padding: EdgeInsets.zero,
        controlBand: notice == null
            ? controlBand
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  notice!,
                  const SizedBox(height: AppSpacing.md),
                  controlBand,
                ],
              ),
        columnFilters: columnFilters,
        emptyBuilder: emptyBuilder,
        errorBuilder: errorBuilder,
        columns: [
          for (final column in columns)
            DataColumn(
              label: Text(column.label.toUpperCase()),
              numeric: column.numeric,
            ),
        ],
        cellsBuilder: (context, row, _) => [
          for (final column in columns)
            DataCell(column.cellBuilder(context, row)),
        ],
      );
    }

    return PagedListView<T>(
      key: const ValueKey('hr-report-compact-list'),
      fetch: fetch,
      controller: controller,
      refreshKey: refreshKey,
      pageSize: 50,
      padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
      header: notice,
      preserveHeaderInInitialStates: true,
      emptyBuilder: emptyBuilder,
      errorBuilder: errorBuilder,
      itemBuilder: (context, row, index) => AttendanceCard(
        key: ValueKey('hr-report-card-$index'),
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Column(
          children: [
            for (
              var columnIndex = 0;
              columnIndex < columns.length;
              columnIndex++
            ) ...[
              if (columnIndex > 0)
                Divider(
                  height: AppSpacing.lg,
                  color: context.colors.softBorder,
                ),
              _HrReportCardField(
                label: columns[columnIndex].label,
                value: columns[columnIndex].cellBuilder(context, row),
                numeric: columns[columnIndex].numeric,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _HrReportCardField extends StatelessWidget {
  const _HrReportCardField({
    required this.label,
    required this.value,
    required this.numeric,
  });

  final String label;
  final Widget value;
  final bool numeric;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 112,
        child: Text(
          label,
          style: TextStyle(
            color: context.colors.textSecondary,
            fontSize: 12,
            fontWeight: FontWeight.w700,
          ),
        ),
      ),
      const SizedBox(width: AppSpacing.sm),
      Expanded(
        child: Align(
          alignment: numeric ? Alignment.centerRight : Alignment.centerLeft,
          child: value,
        ),
      ),
    ],
  );
}

class HrReportTotal {
  const HrReportTotal(this.label, this.value, {this.color});
  final String label;
  final String value;
  final Color? color;
}

/// Separate totals card used in both modes; the values come from the backend's
/// full filtered set, never only the current 50 rows.
class HrReportTotalsCard extends StatelessWidget {
  const HrReportTotalsCard({super.key, required this.fields});
  final List<HrReportTotal> fields;

  @override
  Widget build(BuildContext context) => AttendanceCard(
    key: const ValueKey('hr-report-totals'),
    title: 'Totals',
    padding: const EdgeInsets.all(AppSpacing.md),
    child: LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 760
            ? fields.length
            : (constraints.maxWidth >= 360 ? 2 : 1);
        final width =
            (constraints.maxWidth - AppSpacing.md * (columns - 1)) / columns;
        return Wrap(
          spacing: AppSpacing.md,
          runSpacing: AppSpacing.md,
          children: [
            for (final field in fields)
              SizedBox(
                width: width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      field.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      field.value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: field.color ?? context.colors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    ),
  );
}

Widget hrText(BuildContext context, String text, {bool strong = false}) => Text(
  text,
  maxLines: 1,
  overflow: TextOverflow.ellipsis,
  style: TextStyle(
    color: context.colors.textPrimary,
    fontSize: 13,
    fontWeight: strong ? FontWeight.w700 : FontWeight.w600,
  ),
);

Widget hrMuted(BuildContext context, String text) => Text(
  text,
  maxLines: 1,
  overflow: TextOverflow.ellipsis,
  style: TextStyle(
    color: context.colors.textSecondary,
    fontSize: 12.5,
    fontWeight: FontWeight.w500,
  ),
);
