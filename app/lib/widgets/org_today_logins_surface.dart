import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/org_today_logins_filters.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../models/hr_overview.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_searchable_multi_select.dart';
import 'app_searchable_select.dart';
import 'app_table_pagination_footer.dart';
import 'app_table_styles.dart';
import 'attendance_ui.dart';
import 'empty_state.dart';
import 'filter_bar.dart';

/// Reusable Organisation overview "Today logins" surface.
///
/// Desktop renders a bounded atomic-column table with table-footer pagination.
/// Compact widths render a bounded employee list with a sticky search bar,
/// floating filters, and 50-row scroll loading, never a data table on
/// mobile/tablet.
class OrgTodayLoginsSurface extends StatefulWidget {
  const OrgTodayLoginsSurface({
    super.key,
    required this.rows,
    required this.now,
    this.pageSize = 50,
    this.filterController,
  });

  final List<HrTodayLogin> rows;
  final DateTime now;
  final int pageSize;
  final ValueNotifier<OrgTodayLoginsFilterState>? filterController;

  @override
  State<OrgTodayLoginsSurface> createState() => _OrgTodayLoginsSurfaceState();
}

class _OrgTodayLoginsSurfaceState extends State<OrgTodayLoginsSurface> {
  static const double _tableMinWidth = 1280;
  static const double _headerHeight = 54;
  static const double _footerHeight = 54;
  static const double _rowHeight = 74;
  static const double _desktopTableMinHeight = 600;
  static const double _desktopTableMaxHeight = 700;
  static const double _compactSurfaceMinHeight = 390;
  static const double _compactSurfaceMaxHeight = 560;
  static const double _compactGridMinWidth = 580;
  static const double _compactCodeWidth = 88;
  static const double _compactPunchInWidth = 88;
  static const double _compactPunchOutWidth = 96;
  static const double _compactStatusWidth = 88;
  static const List<_LoginColumn> _columns = [
    _LoginColumn('Emp code', 12),
    _LoginColumn('Emp name', 18),
    _LoginColumn('Designation', 14),
    _LoginColumn('Branch', 12),
    _LoginColumn('Shift name', 16),
    _LoginColumn('Late', 9),
    _LoginColumn('Fine', 10),
    _LoginColumn('Punch in', 10),
    _LoginColumn('Punch out', 10),
    _LoginColumn('Timer', 13),
  ];

  int _page = 1;
  late int _compactVisibleCount;
  final ScrollController _bodyScroll = ScrollController();
  final ScrollController _compactScroll = ScrollController();
  late final TextEditingController _compactSearchController;
  late ValueNotifier<OrgTodayLoginsFilterState> _filterController;
  late bool _ownsFilterController;

  int get _pageSize => widget.pageSize < 1 ? 50 : widget.pageSize;
  OrgTodayLoginsFilterState get _filters => _filterController.value;
  int get _activeFilterCount => _filters.activeFilterCount;
  Set<String> get _employeeCodeFilters => _filters.employeeCodes;
  Set<String> get _employeeNameFilters => _filters.employeeNames;
  Set<String> get _designationFilters => _filters.designations;
  Set<String> get _branchFilters => _filters.branches;
  Set<String> get _shiftFilters => _filters.shifts;
  Set<String> get _lateFilters => _filters.late;

  @override
  void initState() {
    super.initState();
    _ownsFilterController = widget.filterController == null;
    _filterController =
        widget.filterController ??
        ValueNotifier<OrgTodayLoginsFilterState>(
          const OrgTodayLoginsFilterState(),
        );
    _compactSearchController = TextEditingController(
      text: _filterController.value.search,
    );
    _compactVisibleCount = _pageSize;
    _compactScroll.addListener(_onCompactScroll);
    _compactSearchController.addListener(_onCompactSearchChanged);
    _filterController.addListener(_onFilterStateChanged);
  }

  @override
  void didUpdateWidget(covariant OrgTodayLoginsSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filterController != widget.filterController) {
      _filterController.removeListener(_onFilterStateChanged);
      if (_ownsFilterController) _filterController.dispose();
      _ownsFilterController = widget.filterController == null;
      _filterController =
          widget.filterController ??
          ValueNotifier<OrgTodayLoginsFilterState>(
            const OrgTodayLoginsFilterState(),
          );
      _filterController.addListener(_onFilterStateChanged);
      _syncSearchController();
      _resetFilteredWindow();
    }
    final pageCount = _pageCountFor(_filteredRows.length);
    if (_page > pageCount) _page = pageCount;
    if (!identical(oldWidget.rows, widget.rows)) {
      _compactVisibleCount = math.min(_pageSize, _filteredRows.length);
    }
  }

  @override
  void dispose() {
    _filterController.removeListener(_onFilterStateChanged);
    _bodyScroll.dispose();
    _compactScroll
      ..removeListener(_onCompactScroll)
      ..dispose();
    _compactSearchController
      ..removeListener(_onCompactSearchChanged)
      ..dispose();
    if (_ownsFilterController) _filterController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, _) {
        if (!context.useDataTable) {
          return _compactSurface();
        }
        return _table();
      },
    );
  }

  void _onCompactSearchChanged() {
    final current = _filters;
    final next = current.copyWith(search: _compactSearchController.text.trim());
    if (next != current) _filterController.value = next;
  }

  void _onFilterStateChanged() {
    if (!mounted) return;
    _syncSearchController();
    setState(_resetFilteredWindow);
  }

  void _syncSearchController() {
    final search = _filters.search;
    if (_compactSearchController.text == search) return;
    _compactSearchController.value = TextEditingValue(
      text: search,
      selection: TextSelection.collapsed(offset: search.length),
    );
  }

  void _onCompactScroll() {
    if (!_compactScroll.hasClients) return;
    final rows = _filteredRows;
    if (_compactVisibleCount >= rows.length) return;
    if (_compactScroll.position.extentAfter > 120) return;
    setState(() {
      _compactVisibleCount = math.min(
        _compactVisibleCount + _pageSize,
        rows.length,
      );
    });
  }

  Widget _table() {
    final rows = _filteredRows;
    final pageCount = _pageCountFor(rows.length);
    final page = _clampedPage(pageCount);
    final start = (page - 1) * _pageSize;
    final end = math.min(start + _pageSize, rows.length);
    final pageRows = rows.isEmpty
        ? const <HrTodayLogin>[]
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
            final tableWidth = constraints.maxWidth < _tableMinWidth
                ? _tableMinWidth
                : constraints.maxWidth;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: tableViewportHeight,
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                      width: tableWidth,
                      height: tableViewportHeight,
                      child: Column(
                        children: [
                          _headerRow(),
                          SizedBox(
                            height: bodyHeight,
                            child: pageRows.isEmpty
                                ? _noDataView(_emptyLabel)
                                : Scrollbar(
                                    controller: _bodyScroll,
                                    thumbVisibility: bodyScrollable,
                                    child: SingleChildScrollView(
                                      controller: _bodyScroll,
                                      primary: false,
                                      child: Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          for (
                                            var i = 0;
                                            i < pageRows.length;
                                            i++
                                          )
                                            _dataRow(pageRows[i], i),
                                        ],
                                      ),
                                    ),
                                  ),
                          ),
                        ],
                      ),
                    ),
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

  double _desktopTableHeight(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final desired = screenHeight - 180;
    return desired.clamp(_desktopTableMinHeight, _desktopTableMaxHeight);
  }

  List<HrTodayLogin> get _filteredRows {
    if (!_filters.hasConstraints) return widget.rows;
    return _filters.filter(widget.rows);
  }

  String get _emptyLabel =>
      widget.rows.isEmpty ? 'No employee login yet' : 'No matching logins';

  String _filterKey(String value) => OrgTodayLoginsFilterState.filterKey(value);

  String _filterLabel(String value, String fallback) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? fallback : trimmed;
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

  void _setFilters({
    Set<String>? employeeCodeFilters,
    Set<String>? employeeNameFilters,
    Set<String>? designationFilters,
    Set<String>? branchFilters,
    Set<String>? shiftFilters,
    Set<String>? lateFilters,
  }) {
    final current = _filters;
    final next = current.copyWith(
      employeeCodes: employeeCodeFilters,
      employeeNames: employeeNameFilters,
      designations: designationFilters,
      branches: branchFilters,
      shifts: shiftFilters,
      late: lateFilters,
    );
    if (next != current) _filterController.value = next;
  }

  void _resetFilteredWindow() {
    _page = 1;
    _compactVisibleCount = math.min(_pageSize, _filteredRows.length);
    if (_bodyScroll.hasClients) _bodyScroll.jumpTo(0);
    if (_compactScroll.hasClients) _compactScroll.jumpTo(0);
  }

  Widget _compactSurface() {
    final rows = _filteredRows;
    final visibleCount = math.min(_compactVisibleCount, rows.length);
    final visibleRows = rows.take(visibleCount).toList(growable: false);
    final height = _compactSurfaceHeight(context);
    return AttendanceCard(
      child: SizedBox(
        height: height,
        child: Stack(
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _compactStickyHeader(),
                Expanded(
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final gridWidth = math.max(
                        constraints.maxWidth,
                        _compactGridMinWidth,
                      );
                      return SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        primary: false,
                        child: SizedBox(
                          width: gridWidth,
                          height: constraints.maxHeight,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              _compactHeaderRow(context.colors),
                              Expanded(
                                child: rows.isEmpty
                                    ? _noDataView(_emptyLabel)
                                    : ListView.builder(
                                        controller: _compactScroll,
                                        primary: false,
                                        padding: const EdgeInsets.only(
                                          bottom: AppSpacing.xxl + 64,
                                        ),
                                        itemCount: visibleRows.length,
                                        itemBuilder: (context, index) => Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            if (index > 0)
                                              Divider(
                                                height: 1,
                                                color: context.colors.divider,
                                              ),
                                            _card(visibleRows[index]),
                                          ],
                                        ),
                                      ),
                              ),
                            ],
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
            if (widget.rows.isNotEmpty)
              Positioned(
                right: AppSpacing.md,
                bottom: AppSpacing.md,
                child: _compactFilterFab(),
              ),
          ],
        ),
      ),
    );
  }

  double _compactSurfaceHeight(BuildContext context) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final desired = screenHeight - 330;
    return desired.clamp(_compactSurfaceMinHeight, _compactSurfaceMaxHeight);
  }

  Widget _compactStickyHeader() {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
      ),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(bottom: BorderSide(color: colors.softBorder)),
      ),
      child: AttendanceSearchField(
        controller: _compactSearchController,
        hintText: 'Search emp code, name, punch in',
        height: 44,
      ),
    );
  }

  Widget _compactHeaderRow(AppPalette colors) => Container(
    height: 40,
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
    decoration: BoxDecoration(
      color: colors.surfaceMuted,
      border: Border(bottom: BorderSide(color: colors.softBorder)),
    ),
    child: Row(
      children: [
        SizedBox(
          width: _compactCodeWidth,
          child: _compactHeading('Emp code', colors),
        ),
        const SizedBox(width: AppSpacing.xs),
        Expanded(child: _compactHeading('Name', colors)),
        const SizedBox(width: AppSpacing.xs),
        SizedBox(
          width: _compactPunchInWidth,
          child: _compactHeading('Punch in', colors),
        ),
        const SizedBox(width: AppSpacing.xs),
        SizedBox(
          width: _compactPunchOutWidth,
          child: _compactHeading('Punch out', colors),
        ),
        const SizedBox(width: AppSpacing.xs),
        SizedBox(
          width: _compactStatusWidth,
          child: Align(
            alignment: Alignment.centerRight,
            child: _compactHeading('Status', colors),
          ),
        ),
      ],
    ),
  );

  Widget _compactHeading(String label, AppPalette colors) => FittedBox(
    fit: BoxFit.scaleDown,
    alignment: Alignment.centerLeft,
    child: Text(
      label,
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.clip,
      style: TextStyle(
        color: colors.textTertiary,
        fontSize: 10,
        fontWeight: FontWeight.w800,
        letterSpacing: 0,
      ),
    ),
  );

  Widget _compactFilterFab() {
    final active = _activeFilterCount;
    return FilterFab.custom(
      activeCount: active,
      compactOnly: false,
      heroTag: 'org-today-logins-filter-fab',
      tooltip: active > 0 ? 'Filters ($active)' : 'Filters',
      onPressed: _showCompactFilterSheet,
    );
  }

  /// Animated "no data" empty state (shared bundled Lottie), used by the
  /// desktop table body and the mobile card list. Centered + scaled to fit so
  /// it never overflows a short viewport; the shared widget dims the artwork
  /// in dark mode and falls back to an icon if the asset can't load.
  Widget _noDataView(String label) {
    final colors = context.colors;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const AppNoDataAnimation(size: 168),
              const SizedBox(height: AppSpacing.sm),
              Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  letterSpacing: 0,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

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
                  Text(
                    'Filters',
                    style: TextStyle(
                      color: sheetContext.colors.textPrimary,
                      fontSize: sheetContext.sectionTitleSize,
                      fontWeight: FontWeight.w800,
                      letterSpacing: 0,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _filterSelect(
                    values: _employeeCodeFilters,
                    label: 'Emp code',
                    allLabel: 'All emp codes',
                    icon: Icons.badge_outlined,
                    items: _optionItems(
                      widget.rows.map((row) => row.employeeCode),
                      'No emp code',
                    ),
                    showLabel: true,
                    onChanged: (values) =>
                        changed(() => _setFilters(employeeCodeFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _filterSelect(
                    values: _employeeNameFilters,
                    label: 'Emp name',
                    allLabel: 'All emp names',
                    icon: Icons.person_search_outlined,
                    items: _optionItems(
                      widget.rows.map((row) => row.employeeName),
                      'No emp name',
                    ),
                    showLabel: true,
                    onChanged: (values) =>
                        changed(() => _setFilters(employeeNameFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _filterSelect(
                    values: _designationFilters,
                    label: 'Designation',
                    allLabel: 'All designations',
                    icon: Icons.work_outline_rounded,
                    items: _optionItems(
                      widget.rows.map((row) => row.designationName),
                      'No designation',
                    ),
                    showLabel: true,
                    onChanged: (values) =>
                        changed(() => _setFilters(designationFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _filterSelect(
                    values: _branchFilters,
                    label: 'Branch',
                    allLabel: 'All branches',
                    icon: Icons.account_tree_outlined,
                    items: _optionItems(
                      widget.rows.map((row) => row.branchName),
                      'No branch',
                    ),
                    showLabel: true,
                    onChanged: (values) =>
                        changed(() => _setFilters(branchFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _filterSelect(
                    values: _shiftFilters,
                    label: 'Shift name',
                    allLabel: 'All shifts',
                    icon: Icons.schedule_rounded,
                    items: _optionItems(
                      widget.rows.map((row) => row.shiftName),
                      'No shift',
                    ),
                    showLabel: true,
                    onChanged: (values) =>
                        changed(() => _setFilters(shiftFilters: values)),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  _filterSelect(
                    values: _lateFilters,
                    label: 'Late',
                    allLabel: 'All late',
                    icon: Icons.access_time_rounded,
                    items: const [
                      AppSearchableItem('late', 'Late'),
                      AppSearchableItem('on_time', 'On time'),
                    ],
                    showLabel: true,
                    onChanged: (values) =>
                        changed(() => _setFilters(lateFilters: values)),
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

  Widget _filterSelect({
    double? width,
    required Set<String> values,
    required String label,
    required String allLabel,
    required IconData? icon,
    required List<AppSearchableItem<String>> items,
    required ValueChanged<Set<String>> onChanged,
    bool showLabel = false,
    double minTriggerHeight = 42,
    double menuMinWidth = 250,
    String searchHint = 'Search...',
    bool showSelectAll = false,
    bool showFooterActions = true,
    bool tableHeaderTrigger = false,
  }) {
    final child = AppSearchableMultiSelect<String>(
      values: values,
      label: label,
      allLabel: allLabel,
      icon: icon,
      searchHint: searchHint,
      items: items,
      onChanged: onChanged,
      showLabel: showLabel,
      minTriggerHeight: minTriggerHeight,
      menuMinWidth: menuMinWidth,
      showSelectAll: showSelectAll,
      showClearButton: false,
      showFooterActions: showFooterActions,
      tableHeaderTrigger: tableHeaderTrigger,
    );
    if (width == null) return child;
    return SizedBox(width: width, child: child);
  }

  Widget _headerRow() {
    final colors = context.colors;
    return Container(
      height: _headerHeight,
      decoration: BoxDecoration(
        color: AppTableColors.header(colors),
        border: Border(bottom: BorderSide(color: colors.softBorder)),
      ),
      child: Row(
        children: [
          for (var i = 0; i < _columns.length; i++)
            _cell(
              _columns[i],
              _headerCell(i, colors),
              first: i == 0,
              last: i == _columns.length - 1,
            ),
        ],
      ),
    );
  }

  Widget _headerCell(int index, AppPalette colors) {
    switch (index) {
      case 0:
        return _headerFilter(
          values: _employeeCodeFilters,
          label: 'Emp code',
          icon: Icons.badge_outlined,
          items: _optionItems(
            widget.rows.map((row) => row.employeeCode),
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
            widget.rows.map((row) => row.employeeName),
            'No emp name',
          ),
          onChanged: (values) => _setFilters(employeeNameFilters: values),
        );
      case 2:
        return _headerFilter(
          values: _designationFilters,
          label: 'Designation',
          icon: Icons.work_outline_rounded,
          items: _optionItems(
            widget.rows.map((row) => row.designationName),
            'No designation',
          ),
          onChanged: (values) => _setFilters(designationFilters: values),
        );
      case 3:
        return _headerFilter(
          values: _branchFilters,
          label: 'Branch',
          icon: Icons.account_tree_outlined,
          items: _optionItems(
            widget.rows.map((row) => row.branchName),
            'No branch',
          ),
          onChanged: (values) => _setFilters(branchFilters: values),
        );
      case 4:
        return _headerFilter(
          values: _shiftFilters,
          label: 'Shift name',
          icon: Icons.schedule_rounded,
          items: _optionItems(
            widget.rows.map((row) => row.shiftName),
            'No shift',
          ),
          onChanged: (values) => _setFilters(shiftFilters: values),
        );
      case 5:
        return _headerFilter(
          values: _lateFilters,
          label: 'Late',
          icon: Icons.access_time_rounded,
          items: const [
            AppSearchableItem('late', 'Late'),
            AppSearchableItem('on_time', 'On time'),
          ],
          onChanged: (values) => _setFilters(lateFilters: values),
        );
      default:
        return _heading(_columns[index].label, colors);
    }
  }

  Widget _headerFilter({
    required Set<String> values,
    required String label,
    required IconData icon,
    required List<AppSearchableItem<String>> items,
    required ValueChanged<Set<String>> onChanged,
  }) {
    return _filterSelect(
      values: values,
      label: label,
      allLabel: label.toUpperCase(),
      icon: icon,
      items: items,
      onChanged: onChanged,
      searchHint: 'Search',
      showSelectAll: true,
      showFooterActions: true,
      tableHeaderTrigger: true,
      minTriggerHeight: 44,
      menuMinWidth: 296,
    );
  }

  Widget _dataRow(HrTodayLogin row, int index) {
    return AppTableHoverRow(
      index: index,
      child: SizedBox(
        height: _rowHeight,
        child: Row(
          children: [
            _cell(
              _columns[0],
              AppChip(
                label: row.employeeCode.isEmpty ? '-' : row.employeeCode,
                variant: AppChipVariant.info,
                icon: Icons.badge_outlined,
                dense: true,
              ),
              first: true,
            ),
            _cell(_columns[1], _tableText(row.employeeName, strong: true)),
            _cell(_columns[2], _tableText(row.designationName)),
            _cell(_columns[3], _tableText(row.branchName)),
            _cell(_columns[4], _tableText(row.shiftName)),
            _cell(_columns[5], _lateChip(row, dense: true)),
            _cell(_columns[6], _tableText(_fineLabel(row), muted: !row.isLate)),
            _cell(_columns[7], _tableText(formatTime(row.punchInAt))),
            _cell(
              _columns[8],
              _tableText(
                formatTime(row.punchOutAt),
                muted: row.punchOutAt == null,
              ),
            ),
            _cell(_columns[9], _timerChip(row, dense: true), last: true),
          ],
        ),
      ),
    );
  }

  Widget _card(HrTodayLogin row) {
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          SizedBox(
            width: _compactCodeWidth,
            child: _compactValue(row.employeeCode, strong: true),
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(child: _compactValue(row.employeeName, strong: true)),
          const SizedBox(width: AppSpacing.xs),
          SizedBox(
            width: _compactPunchInWidth,
            child: _compactValue(formatTime(row.punchInAt)),
          ),
          const SizedBox(width: AppSpacing.xs),
          SizedBox(
            width: _compactPunchOutWidth,
            child: _compactValue(
              formatTime(row.punchOutAt),
              muted: row.punchOutAt == null,
            ),
          ),
          const SizedBox(width: AppSpacing.xs),
          SizedBox(
            width: _compactStatusWidth,
            child: Align(
              alignment: Alignment.centerRight,
              child: _lateChip(row, dense: true),
            ),
          ),
        ],
      ),
    );
  }

  Widget _lateChip(HrTodayLogin row, {bool dense = false}) => AppChip(
    label: row.isLate ? 'Late' : 'On time',
    variant: row.isLate ? AppChipVariant.warning : AppChipVariant.success,
    icon: row.isLate ? Icons.schedule_rounded : Icons.check_rounded,
    dense: dense,
  );

  Widget _timerChip(HrTodayLogin row, {bool dense = false}) {
    final label = _timerLabel(row);
    if (label == '-') return _tableText('-', muted: true);
    return AppChip(
      label: label,
      variant: row.isOpen ? AppChipVariant.info : AppChipVariant.neutral,
      icon: row.isOpen ? Icons.timer_outlined : Icons.task_alt_rounded,
      dense: dense,
    );
  }

  Widget _cell(
    _LoginColumn column,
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

  Widget _compactValue(
    String value, {
    bool strong = false,
    bool muted = false,
  }) {
    final colors = context.colors;
    final label = value.trim().isEmpty ? '-' : value;
    final text = Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: muted || label == '-' ? colors.textTertiary : colors.textPrimary,
        fontSize: strong ? 12.5 : 12,
        fontWeight: strong ? FontWeight.w800 : FontWeight.w700,
        letterSpacing: 0,
      ),
    );
    if (label == '-' || label.length < 14) return text;
    return Tooltip(message: label, child: text);
  }

  Widget _heading(String label, AppPalette colors) => Text(
    label.toUpperCase(),
    style: TextStyle(
      color: AppTableColors.headerInk,
      fontSize: 10.5,
      fontWeight: FontWeight.w800,
      letterSpacing: 0,
    ),
  );

  Widget _tableText(String value, {bool strong = false, bool muted = false}) {
    final colors = context.colors;
    final label = value.trim().isEmpty ? '-' : value;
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

  String _fineLabel(HrTodayLogin row) {
    if (!row.isLate) return '-';
    final value = row.lateFineAmount.trim();
    return value.isEmpty ? 'Rs. 0.00' : 'Rs. $value';
  }

  String _timerLabel(HrTodayLogin row) {
    final d = row.durationUntil(widget.now);
    if (d == null) return '-';
    return _fmtDuration(d);
  }

  String _fmtDuration(Duration d) {
    final hours = d.inHours.toString().padLeft(2, '0');
    final minutes = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final seconds = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$hours:$minutes:$seconds';
  }

  int _pageCountFor(int total) => math.max(1, (total / _pageSize).ceil());

  int _clampedPage(int pageCount) {
    if (_page < 1) return 1;
    if (_page > pageCount) return pageCount;
    return _page;
  }
}

class _LoginColumn {
  const _LoginColumn(this.label, this.flex);

  final String label;
  final int flex;
}
