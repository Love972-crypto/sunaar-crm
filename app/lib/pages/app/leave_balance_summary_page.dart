import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../services/branch_api.dart';
import '../../services/leave_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_table_header_text_filter.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page-level gutter of the leave-balance report, keyed so the banded
/// padding is measurable at every width. Named on the W4 workforce body
/// contract (`D-401`) — Leave balances Desktop `92:535`, Tablet `93:839`.
const Key leaveBalanceSummaryHeaderKey = ValueKey<String>(
  'leave-balance-summary-header',
);

/// Admin leave-balance report. The API remains read-only; this page adds the
/// missing report controls and turns employee balance blocks into expandable
/// rows with employee code + branch shown in every employee card.
class LeaveBalanceSummaryPage extends StatefulWidget {
  const LeaveBalanceSummaryPage({super.key});

  @override
  State<LeaveBalanceSummaryPage> createState() =>
      _LeaveBalanceSummaryPageState();
}

class _LeaveBalanceSummaryPageState extends State<LeaveBalanceSummaryPage> {
  bool _isAdmin = false;
  bool _isManager = false;
  bool _didInit = false;
  bool _loading = true;
  bool _exporting = false;

  List<Branch>? _branches;
  String? _selectedBranchId;
  String? _selectedLeaveTypeKey;
  String? _selectedAccrualPattern;
  String? _selectedEligibility;
  // Per-column identity funnels (16-Jul-2026 owner order) — desktop headers only.
  // The report loads the complete branch/FY-scoped set, so the contains predicate
  // honestly narrows the full loaded set client-side (like search). Compact
  // widths cover the same fields via search.
  String? _fEmpCode;
  String? _fName;
  LeaveBalanceSummary? _summary;
  String? _error;
  String? _errorCode;

  late DateTime _fyStart;
  final TextEditingController _searchController = TextEditingController();
  final Set<String> _expanded = <String>{};
  int _visibleGroupCount = 50;
  int _dataRevision = 0;

  @override
  void initState() {
    super.initState();
    _fyStart = _currentFyStart();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _isManager = role == 'manager';
    _bootstrap();
  }

  @override
  void dispose() {
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (mounted) {
      setState(() => _visibleGroupCount = 50);
    }
  }

  static DateTime _currentFyStart() {
    final now = DateTime.now();
    final startYear = now.month >= 4 ? now.year : now.year - 1;
    return DateTime(startYear, 4);
  }

  Future<void> _bootstrap() async {
    if (_isManager) {
      await _fetch(initial: true);
      return;
    }
    if (_isAdmin) {
      try {
        final branches = await context.read<BranchApi>().listAll(active: true);
        if (!mounted) return;
        setState(() => _branches = branches);
      } catch (_) {
        if (!mounted) return;
        setState(() => _branches = const []);
      }
      await _fetch(initial: true);
      return;
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      _error = 'You do not have access to the leave balance report.';
    });
  }

  Future<void> _fetch({bool initial = false}) async {
    if (initial) {
      setState(() {
        _loading = true;
        _error = null;
        _errorCode = null;
      });
    }
    try {
      final summary = await context.read<LeaveApi>().balanceSummary(
        branchId: _isManager ? null : _selectedBranchId,
        fyStart: _ymd(_fyStart),
      );
      if (!mounted) return;
      final visibleIds = summary.rows.map((r) => r.userId).toSet();
      setState(() {
        _summary = summary;
        _dataRevision += 1;
        _visibleGroupCount = 50;
        _expanded.removeWhere((id) => !visibleIds.contains(id));
        _loading = false;
        _error = null;
        _errorCode = null;
      });
    } on DioException catch (e) {
      final code = e.response?.data is Map
          ? (e.response!.data['error']?.toString())
          : null;
      if (!mounted) return;
      setState(() {
        _loading = false;
        _errorCode = code;
        _error = code == 'no_branch_assigned'
            ? 'You are not assigned to a branch yet. Contact your admin.'
            : 'Could not load leave balances. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load leave balances. Please try again.';
      });
    }
  }

  void _onPickBranch(String? id) {
    if (id == _selectedBranchId) return;
    setState(() {
      _selectedBranchId = id;
      _summary = null;
      _expanded.clear();
      _visibleGroupCount = 50;
    });
    _fetch(initial: true);
  }

  void _onPickFy(int? year) {
    if (year == null || year == _fyStart.year) return;
    setState(() {
      _fyStart = DateTime(year, 4);
      _summary = null;
      _expanded.clear();
      _visibleGroupCount = 50;
    });
    _fetch(initial: true);
  }

  List<LeaveBalanceRow> get _rows => _summary?.rows ?? const [];

  List<LeaveBalanceRow> get _filteredRows {
    final q = _searchController.text.trim().toLowerCase();
    final empCodeNeedle = _fEmpCode?.trim().toLowerCase();
    final nameNeedle = _fName?.trim().toLowerCase();
    return _rows.where((r) {
      if (_selectedLeaveTypeKey != null &&
          r.leaveTypeKey != _selectedLeaveTypeKey) {
        return false;
      }
      if (_selectedAccrualPattern != null &&
          r.accrualPattern != _selectedAccrualPattern) {
        return false;
      }
      if (!_matchesEligibility(r, _selectedEligibility)) return false;
      // Per-column identity funnels — contains, over the complete loaded set.
      if (empCodeNeedle != null && empCodeNeedle.isNotEmpty) {
        if (!(r.employeeCode ?? '').toLowerCase().contains(empCodeNeedle)) {
          return false;
        }
      }
      if (nameNeedle != null && nameNeedle.isNotEmpty) {
        if (!r.employeeName.toLowerCase().contains(nameNeedle)) {
          return false;
        }
      }
      if (q.isEmpty) return true;
      final haystack = [
        r.employeeName,
        r.employeeCode ?? '',
        r.branchName ?? '',
        r.leaveTypeName,
        r.leaveTypeKey,
      ].join(' ').toLowerCase();
      return haystack.contains(q);
    }).toList();
  }

  bool _matchesEligibility(LeaveBalanceRow row, String? filter) =>
      switch (filter) {
        'restricted' => row.isGenderRestricted,
        'paid' => !row.isGenderRestricted && row.isPaid,
        'unpaid' => !row.isGenderRestricted && !row.isPaid,
        _ => true,
      };

  List<String> get _leaveTypeKeys {
    final keys = _rows.map((row) => row.leaveTypeKey).toSet().toList()..sort();
    return keys;
  }

  String _leaveTypeLabel(String key) {
    for (final row in _rows) {
      if (row.leaveTypeKey == key) return row.leaveTypeName;
    }
    return key;
  }

  void _onPickLeaveType(String? key) {
    if (key == _selectedLeaveTypeKey) return;
    setState(() {
      _selectedLeaveTypeKey = key;
      _visibleGroupCount = 50;
      _expanded.clear();
    });
  }

  List<String> get _accrualPatterns {
    final patterns = _rows.map((row) => row.accrualPattern).toSet().toList()
      ..sort((a, b) => _patternLabel(a).compareTo(_patternLabel(b)));
    return patterns;
  }

  List<_EmployeeGroup> get _groups {
    final order = <String>[];
    final byUser = <String, _EmployeeGroup>{};
    for (final r in _filteredRows) {
      final g = byUser.putIfAbsent(r.userId, () {
        order.add(r.userId);
        return _EmployeeGroup(
          userId: r.userId,
          name: r.employeeName,
          employeeCode: r.employeeCode,
          branchName: r.branchName,
        );
      });
      g.rows.add(r);
    }
    return [for (final id in order) byUser[id]!];
  }

  bool get _hasRestricted => _filteredRows.any((r) => r.isGenderRestricted);

  String get _searchText => _searchController.text.trim();

  String get _fyLabel => _fyLabelFor(_fyStart.year);

  static String _fyLabelFor(int startYear) {
    final next = ((startYear + 1) % 100).toString().padLeft(2, '0');
    return 'FY $startYear-$next';
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _amount(double n) =>
      n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(1);

  Future<void> _exportCsv() async {
    if (_exporting || _filteredRows.isEmpty) return;
    setState(() => _exporting = true);
    try {
      final bytes = Uint8List.fromList(utf8.encode(_buildCsv(_filteredRows)));
      final fyName =
          'leave-balances-FY${_fyStart.year}-${((_fyStart.year + 1) % 100).toString().padLeft(2, '0')}';
      await saveBytes(name: fyName, bytes: bytes, ext: 'csv', mime: 'text/csv');
      if (mounted) {
        final n = _groups.length;
        AppSnack.success(
          context,
          'Exported $n ${n == 1 ? 'employee' : 'employees'} to CSV.',
        );
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not export. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  String _buildCsv(List<LeaveBalanceRow> rows) {
    final sb = StringBuffer()
      ..writeln(
        'Employee code,Employee name,Branch,Leave type,Financial year,Type key,Accrual pattern,Accrued,Used,Available,Pending,Eligibility',
      );
    for (final r in rows) {
      sb.writeln(
        [
          _esc(r.employeeCode),
          _esc(r.employeeName),
          _esc(r.branchName),
          _esc(r.leaveTypeName),
          _esc(_fyLabel),
          _esc(r.leaveTypeKey),
          _esc(_patternLabel(r.accrualPattern)),
          _esc(_amount(r.accrued)),
          _esc(_amount(r.used)),
          // Unpaid types have no cap — "No limit" beats a misleading negative number.
          _esc(r.isPaid ? _amount(r.available) : 'No limit'),
          _esc(_amount(r.pendingDays)),
          _esc(_eligibilityLabel(r)),
        ].join(','),
      );
    }
    return sb.toString();
  }

  static String _esc(String? s) {
    var v = s ?? '';
    if (v.isNotEmpty) {
      final c = v.codeUnitAt(0);
      const danger = {0x3D, 0x2B, 0x2D, 0x40, 0x09, 0x0D};
      if (danger.contains(c)) v = "'$v";
    }
    return '"${v.replaceAll('"', '""')}"';
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'leave-balances',
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasClearableConstraints
                  ? _clearAllConstraints
                  : null,
            )
          : null,
      child: Builder(builder: _body),
    );
  }

  /// The branch filter as a [FilterSpec] for the mobile [FilterFab].
  List<FilterSpec> _filterSpecs() => [
    if (_isAdmin)
      FilterSpec(
        label: 'Branch',
        allLabel: 'All branches',
        icon: Icons.apartment_outlined,
        value: _selectedBranchId,
        options: [
          for (final b in (_branches ?? const <Branch>[]))
            AppSearchableItem<String?>(b.id, b.name),
        ],
        onChanged: _onPickBranch,
      ),
    FilterSpec(
      label: 'Leave type',
      allLabel: 'All leave types',
      icon: Icons.event_note_outlined,
      value: _selectedLeaveTypeKey,
      options: [
        for (final key in _leaveTypeKeys)
          AppSearchableItem<String?>(key, _leaveTypeLabel(key)),
      ],
      onChanged: _onPickLeaveType,
    ),
    FilterSpec(
      label: 'Financial year',
      allLabel: _fyLabel,
      icon: Icons.calendar_month_rounded,
      value: '${_fyStart.year}',
      clearable: false,
      options: [
        for (
          var year = _currentFyStart().year - 4;
          year <= _currentFyStart().year + 1;
          year++
        )
          AppSearchableItem<String?>(
            '$year',
            _fyLabelFor(year),
            icon: Icons.calendar_month_rounded,
          ),
      ],
      onChanged: (value) => _onPickFy(int.tryParse(value ?? '')),
    ),
    FilterSpec(
      label: 'Accrual pattern',
      allLabel: 'All accrual patterns',
      icon: Icons.autorenew_rounded,
      value: _selectedAccrualPattern,
      options: [
        for (final pattern in _accrualPatterns)
          AppSearchableItem<String?>(pattern, _patternLabel(pattern)),
      ],
      onChanged: (value) => setState(() {
        _selectedAccrualPattern = value;
        _visibleGroupCount = 50;
        _expanded.clear();
      }),
    ),
    FilterSpec(
      label: 'Eligibility',
      allLabel: 'All eligibility',
      icon: Icons.verified_user_outlined,
      value: _selectedEligibility,
      options: const [
        AppSearchableItem<String?>('paid', 'Paid'),
        AppSearchableItem<String?>('unpaid', 'Unpaid'),
        AppSearchableItem<String?>('restricted', 'Restricted'),
      ],
      onChanged: (value) => setState(() {
        _selectedEligibility = value;
        _visibleGroupCount = 50;
        _expanded.clear();
      }),
    ),
  ];

  Map<int, FilterSpec> _tableColumnFilters() {
    final filtersByLabel = {
      for (final filter in _filterSpecs()) filter.label: filter,
    };
    return {
      2: ?filtersByLabel['Branch'],
      3: ?filtersByLabel['Leave type'],
      4: ?filtersByLabel['Financial year'],
      6: ?filtersByLabel['Accrual pattern'],
      11: ?filtersByLabel['Eligibility'],
    };
  }

  Widget _body(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      if (_errorCode == 'no_branch_assigned') {
        return _scaffoldList(
          children: [
            const SizedBox(height: 80),
            Padding(
              padding: context.workforceBodyPadding,
              child: const EmptyState(
                icon: Icons.location_off_rounded,
                title: 'No branch assigned',
                message: 'Contact your admin to be assigned to a branch.',
              ),
            ),
          ],
        );
      }
      return _errorView(_error!, retry: _bootstrap);
    }

    final groups = _groups;
    if (context.useDataTable) return _desktopBody();
    final visibleGroups = groups
        .take(_visibleGroupCount)
        .toList(growable: false);
    return RefreshIndicator(
      onRefresh: () => _fetch(),
      child: _scaffoldList(
        children: [
          // The header already spent the body's top pad and the section gap
          // below itself (`D-401`), so the card body starts flush under it.
          _header(),
          Padding(
            padding: context.workforceBodyPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _compactControlRow(),
                if (_hasRestricted) ...[
                  SizedBox(height: context.workforceGap),
                  _restrictedNote(context),
                ],
                SizedBox(height: context.workforceGap),
                if (groups.isEmpty)
                  _emptyState()
                else
                  for (final g in visibleGroups) ...[
                    _employeeCard(context, g),
                    const SizedBox(height: AppSpacing.md),
                  ],
                if (visibleGroups.length < groups.length)
                  AppButton(
                    label: 'Load next 50',
                    icon: Icons.expand_more_rounded,
                    variant: AppButtonVariant.secondary,
                    keepLabelOnMobile: true,
                    onPressed: () => setState(() => _visibleGroupCount += 50),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopBody() {
    return RefreshIndicator(
      onRefresh: () => _fetch(),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          AttendanceContent(
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(),
                if (_hasRestricted)
                  Padding(
                    // Same gutter as the header above and the table below; the
                    // header already spent the top pad (`D-401`).
                    padding: EdgeInsets.fromLTRB(
                      context.workforceGutterX,
                      0,
                      context.workforceGutterX,
                      context.workforceGap,
                    ),
                    child: _restrictedNote(context),
                  ),
              ],
            ),
          ),
          Padding(
            // `D-401` — the table shell is a child of the body at the same
            // inset as the header, not flush to the window edge.
            padding: context.workforceBodyPadding,
            child: AppPagedDataTable<LeaveBalanceRow>(
              naturalHeight: true,
              minTableWidth: 1580,
              refreshKey:
                  '$_dataRevision|$_selectedBranchId|$_selectedLeaveTypeKey|${_fyStart.year}|$_selectedAccrualPattern|$_selectedEligibility|$_searchText|${_fEmpCode ?? ''}|${_fName ?? ''}',
              fetch: _fetchTablePage,
              columnFilters: _tableColumnFilters(),
              controlBand: _filterRow(),
              emptyBuilder: (_) => _tableEmptyState(),
              columns: [
                // Identity columns carry per-column contains funnels (16-Jul-2026
                // owner order) — same trigger visual as the value-set funnels.
                appTableTextFilteredColumn(
                  const DataColumn(label: Text('EMP CODE')),
                  label: 'Emp code',
                  value: _fEmpCode,
                  onChanged: (value) => setState(() {
                    _fEmpCode = value;
                    _visibleGroupCount = 50;
                  }),
                ),
                appTableTextFilteredColumn(
                  const DataColumn(label: Text('EMPLOYEE')),
                  label: 'Employee',
                  value: _fName,
                  onChanged: (value) => setState(() {
                    _fName = value;
                    _visibleGroupCount = 50;
                  }),
                ),
                const DataColumn(label: Text('BRANCH')),
                const DataColumn(label: Text('LEAVE TYPE')),
                const DataColumn(label: Text('FINANCIAL YEAR')),
                const DataColumn(label: Text('TYPE KEY')),
                const DataColumn(label: Text('ACCRUAL PATTERN')),
                const DataColumn(label: Text('ACCRUED'), numeric: true),
                const DataColumn(label: Text('USED'), numeric: true),
                const DataColumn(label: Text('AVAILABLE'), numeric: true),
                const DataColumn(label: Text('PENDING'), numeric: true),
                const DataColumn(label: Text('ELIGIBILITY')),
              ],
              cellsBuilder: (context, row, _) => [
                DataCell(_tableText(row.employeeCode ?? '—', 120)),
                DataCell(_tableText(row.employeeName, 180)),
                DataCell(_tableText(row.branchName ?? '—', 180)),
                DataCell(_tableText(row.leaveTypeName, 170)),
                DataCell(Text(_fyLabel)),
                DataCell(Text(row.leaveTypeKey)),
                DataCell(Text(_patternLabel(row.accrualPattern))),
                DataCell(_numericText(_amount(row.accrued))),
                DataCell(_numericText(_amount(row.used))),
                DataCell(
                  _numericText(
                    row.isPaid ? _amount(row.available) : 'No limit',
                  ),
                ),
                DataCell(_numericText(_amount(row.pendingDays))),
                DataCell(_eligibilityChip(row)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<PagedResult<LeaveBalanceRow>> _fetchTablePage(
    int page,
    int limit,
  ) async {
    final rows = _filteredRows;
    final start = (page - 1) * limit;
    final items = start >= rows.length
        ? const <LeaveBalanceRow>[]
        : rows.sublist(start, (start + limit).clamp(0, rows.length));
    return PagedResult(items, rows.length);
  }

  bool get _hasNarrowingConstraints =>
      _searchText.isNotEmpty ||
      _selectedLeaveTypeKey != null ||
      _fEmpCode != null ||
      _fName != null;

  bool get _hasClearableConstraints =>
      _hasNarrowingConstraints ||
      _selectedBranchId != null ||
      _selectedAccrualPattern != null ||
      _selectedEligibility != null;

  /// One clear-all for every optional constraint — search, value-set filters
  /// AND the identity funnels (which persist across a desktop→compact resize,
  /// so compact must be able to clear them too). FY is the mandatory workflow
  /// value and stays. A branch reset re-fetches, mirroring [_onPickBranch].
  void _clearAllConstraints() {
    if (!_hasClearableConstraints) return;
    final refetch = _selectedBranchId != null;
    _searchController.clear();
    setState(() {
      _selectedLeaveTypeKey = null;
      _selectedAccrualPattern = null;
      _selectedEligibility = null;
      _fEmpCode = null;
      _fName = null;
      _visibleGroupCount = 50;
      _expanded.clear();
      if (refetch) {
        _selectedBranchId = null;
        _summary = null;
      }
    });
    if (refetch) _fetch(initial: true);
  }

  Widget _tableEmptyState() => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
    child: EmptyState(
      embedded: true,
      title: _hasNarrowingConstraints
          ? 'No matching employees'
          : 'No employees',
      message: _hasNarrowingConstraints
          ? 'Try a different employee, code, branch, or leave type.'
          : 'No active employees in this scope yet.',
      actionLabel: _hasNarrowingConstraints ? 'Clear filters' : null,
      onAction: _hasNarrowingConstraints ? _clearAllConstraints : null,
    ),
  );

  Widget _tableText(String value, double width) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: width),
    child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
  );

  Widget _numericText(String value) => Align(
    alignment: Alignment.centerRight,
    child: Text(value, textAlign: TextAlign.right),
  );

  String _patternLabel(String value) => switch (value) {
    'per_present_days' => 'Per present days',
    'on_join' => 'On joining',
    'monthly' => 'Monthly',
    _ => 'Annual',
  };

  Widget _eligibilityChip(LeaveBalanceRow row) {
    if (row.isGenderRestricted) {
      return const AppChip(
        label: 'Restricted',
        variant: AppChipVariant.neutral,
        icon: Icons.lock_outline_rounded,
        dense: true,
      );
    }
    return AppChip(
      label: row.isPaid ? 'Paid' : 'Unpaid',
      variant: row.isPaid ? AppChipVariant.success : AppChipVariant.warning,
      icon: row.isPaid
          ? Icons.check_circle_outline_rounded
          : Icons.money_off_csred_outlined,
      dense: true,
    );
  }

  String _eligibilityLabel(LeaveBalanceRow row) {
    if (row.isGenderRestricted) return 'Restricted';
    return row.isPaid ? 'Paid' : 'Unpaid';
  }

  Widget _scaffoldList({required List<Widget> children}) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      // `D-401` — the page gutter and the body's top pad now live on the header
      // / body sections themselves, so the scroll view keeps only its tail.
      padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
      children: [
        AttendanceContent(
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: children,
          ),
        ),
      ],
    );
  }

  Widget _header() {
    final scope = _isAdmin
        ? _branchLabel(_selectedBranchId)
        : (_isManager ? 'Your branch' : 'Workspace');
    final n = _groups.length;
    return Padding(
      key: leaveBalanceSummaryHeaderKey,
      // `D-401` — the W4 workforce body: `92:535` / `93:839` both pad 24 down
      // and 28 across at gap 16; the house phone body pads 16 at gap 12. NOT
      // `AttendanceContent`'s app-wide `isCompact ? 16 : 24`, whose edge is 900.
      padding: context.workforceHeaderPadding,
      child: const AttendancePageHeader(
        icon: Icons.fact_check_rounded,
        title: 'Leave balances',
        accent: AppColors.primary,
      ),
    );
  }

  // The ONE shared filter toolbar: search + branch (admin) + the Financial-year picker
  // and Download as right-aligned actions — same one-row treatment as the Call report.
  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee, code, branch...',
    filters: _filterSpecs(),
    externalCompactFilterTrigger: true,
    actions: [
      AppButton(
        label: _exporting ? 'Preparing…' : 'Download',
        icon: Icons.download_rounded,
        variant: AppButtonVariant.secondary,
        loading: _exporting,
        onPressed: _exporting || _filteredRows.isEmpty ? null : _exportCsv,
      ),
    ],
  );

  Widget _compactControlRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee, code, branch...',
    externalCompactFilterTrigger: true,
    actions: [
      AppButton(
        label: _exporting ? 'Preparing…' : 'Download',
        icon: Icons.download_rounded,
        variant: AppButtonVariant.secondary,
        loading: _exporting,
        forceIconOnly: true,
        onPressed: _exporting || _filteredRows.isEmpty ? null : _exportCsv,
      ),
    ],
  );

  Widget _restrictedNote(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              accent: colors.textSecondary,
              compact: true,
              radius: AppRadius.md,
            )
          : BoxDecoration(
              color: colors.hintText.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.hintText.withValues(alpha: 0.2)),
            ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.info_outline_rounded,
            size: 16,
            color: colors.textSecondary,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              "Maternity/Paternity unlock once each employee's gender is recorded.",
              style: TextStyle(
                color: colors.textSecondary,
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

  Widget _emptyState() {
    // Funnel-aware: an identity funnel set on desktop keeps narrowing the
    // compact cards after a resize, so no-results must offer the clear path.
    if (_hasNarrowingConstraints) {
      return Padding(
        padding: const EdgeInsets.only(top: AppSpacing.lg),
        child: EmptyState(
          title: 'No matching employees',
          message: 'Try a different employee, code, branch, or leave type.',
          actionLabel: 'Clear filters',
          onAction: _clearAllConstraints,
        ),
      );
    }
    return const Padding(
      padding: EdgeInsets.only(top: AppSpacing.lg),
      child: EmptyState(
        title: 'No employees',
        message:
            'No active employees in this scope yet. Once employees are added, their balances will show here.',
      ),
    );
  }

  Widget _employeeCard(BuildContext context, _EmployeeGroup g) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final employeeIconSurface = context.isHrmsClay
        ? Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.12),
            clay.porcelain,
          )
        : AppColors.primary.withValues(alpha: 0.12);
    final employeeIconInk = context.isHrmsClay
        ? clay.semanticInk(AppColors.primary, background: employeeIconSurface)
        : AppColors.primary;
    final expanded = _expanded.contains(g.userId);
    final code = (g.employeeCode ?? '').trim();
    final branch = (g.branchName ?? '').trim();
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration()
          : BoxDecoration(
              gradient: colors.isDark ? null : AppGradients.surfaceSheen,
              color: colors.isDark ? colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () => setState(() {
                if (expanded) {
                  _expanded.remove(g.userId);
                } else {
                  _expanded.add(g.userId);
                }
              }),
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Row(
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: employeeIconSurface,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      child: Icon(
                        Icons.person_outline_rounded,
                        size: 22,
                        color: employeeIconInk,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      flex: 3,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            g.name.isEmpty ? 'Employee' : g.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w900,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Wrap(
                            spacing: AppSpacing.xs,
                            runSpacing: AppSpacing.xs,
                            children: [
                              EmployeeCodeChip(
                                code.isEmpty ? null : code,
                                dense: true,
                              ),
                              _identityPill(
                                Icons.apartment_outlined,
                                branch.isEmpty ? 'Branch not set' : branch,
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    // Flexible + right-aligned so the metric pills WRAP within
                    // their share on phones instead of overflowing the header
                    // row (§1.2 zero-overflow); desktop keeps the ≤260px
                    // right-pinned cluster.
                    Flexible(
                      flex: 2,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: _summaryPills(context, g),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    AnimatedRotation(
                      turns: expanded ? 0.5 : 0,
                      duration: AppDuration.menuOpen,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: colors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedCrossFade(
            firstChild: const SizedBox.shrink(),
            secondChild: Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.md,
                0,
                AppSpacing.md,
                AppSpacing.md,
              ),
              child: _leaveTypeGrid(g.rows),
            ),
            crossFadeState: expanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            duration: AppDuration.menuOpen,
          ),
        ],
      ),
    );
  }

  Widget _identityPill(IconData icon, String label) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surfaceMuted.withValues(alpha: 0.72),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.softBorder),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: colors.textSecondary),
          const SizedBox(width: 5),
          // Flexible so a long branch name ellipsizes inside the pill instead
          // of overflowing it at phone widths (§1.2 zero-overflow).
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryPills(BuildContext context, _EmployeeGroup g) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 260),
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        alignment: WrapAlignment.end,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          _smallMetric(
            context,
            '${g.rows.length}',
            g.rows.length == 1 ? 'type' : 'types',
            AppColors.primary,
          ),
          _smallMetric(
            context,
            _amount(g.available),
            'available',
            AppColors.success,
          ),
          if (g.pending > 0)
            _smallMetric(
              context,
              _amount(g.pending),
              'pending',
              AppColors.warning,
            ),
        ],
      ),
    );
  }

  Widget _smallMetric(
    BuildContext context,
    String value,
    String label,
    Color accent,
  ) {
    final colors = context.colors;
    final metricSurface = context.isHrmsClay
        ? Color.alphaBlend(
            accent.withValues(alpha: colors.isDark ? 0.18 : 0.10),
            context.hrmsClay.porcelain,
          )
        : accent.withValues(alpha: colors.isDark ? 0.18 : 0.10);
    final metricInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(accent, background: metricSurface)
        : accent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: metricSurface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: accent.withValues(alpha: 0.20)),
      ),
      child: Text(
        '$value $label',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: metricInk,
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  Widget _leaveTypeGrid(List<LeaveBalanceRow> rows) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1180
            ? 3
            : (constraints.maxWidth >= 760 ? 2 : 1);
        final gap = AppSpacing.md;
        final width = columns == 1
            ? constraints.maxWidth
            : (constraints.maxWidth - (gap * (columns - 1))) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final row in rows)
              SizedBox(width: width, child: _leaveTypeCard(context, row)),
          ],
        );
      },
    );
  }

  Widget _leaveTypeCard(BuildContext context, LeaveBalanceRow r) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final restricted = r.isGenderRestricted;
    final accent = restricted ? colors.textSecondary : AppColors.primary;
    final iconSurface = context.isHrmsClay
        ? Color.alphaBlend(
            accent.withValues(alpha: colors.isDark ? 0.18 : 0.10),
            clay.recessed,
          )
        : accent.withValues(alpha: colors.isDark ? 0.18 : 0.10);
    final iconInk = context.isHrmsClay
        ? clay.semanticInk(accent, background: iconSurface)
        : accent;
    final accentInk = context.isHrmsClay
        ? clay.semanticInk(accent, background: clay.recessed)
        : accent;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration(radius: AppRadius.md)
          : BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: restricted
                    ? colors.hintText.withValues(alpha: 0.22)
                    : AppColors.primary.withValues(alpha: 0.16),
              ),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: iconSurface,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: Icon(
                  restricted
                      ? Icons.lock_outline_rounded
                      : Icons.event_available_outlined,
                  color: iconInk,
                  size: 18,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  r.leaveTypeName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: restricted
                        ? colors.textSecondary
                        : colors.textPrimary,
                    fontSize: 14.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            // Unpaid (LWP) types have no cap — a raw (possibly negative) number would
            // mislead a payroll-adjacent report; mirror LeaveBalanceChip's "no limit".
            r.isPaid ? _amount(r.available) : 'No limit',
            style: TextStyle(
              color: accentInk,
              fontSize: context.prominentValueSize,
              height: 1,
              fontWeight: FontWeight.w900,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            !r.isPaid
                ? 'unpaid (LWP)'
                : (r.isEarned && r.available <= 0)
                ? 'earns 1 per ${r.accrualEveryNPresentDays ?? '?'} present days'
                : 'available',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              _plainMetric('accrued', _amount(r.accrued), AppColors.primary),
              _plainMetric('used', _amount(r.used), AppColors.error),
              _plainMetric(
                'pending',
                _amount(r.pendingDays),
                AppColors.warning,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _plainMetric(String label, String value, Color accent) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: colors.softBorder),
      ),
      child: Text(
        '$label $value',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  String _branchLabel(String? id) {
    if (id == null) return 'All branches';
    final branches = _branches ?? const [];
    for (final b in branches) {
      if (b.id == id) return b.name;
    }
    return 'Selected branch';
  }

  // Shared error state — replaces the old local retry block.
  Widget _errorView(String message, {Future<void> Function()? retry}) =>
      AppErrorState(
        message: message,
        onRetry: retry == null ? null : () => retry(),
      );
}

class _EmployeeGroup {
  _EmployeeGroup({
    required this.userId,
    required this.name,
    this.employeeCode,
    this.branchName,
  });

  final String userId;
  final String name;
  final String? employeeCode;
  final String? branchName;
  final List<LeaveBalanceRow> rows = [];

  double get available => rows.fold<double>(0, (sum, r) => sum + r.available);
  double get pending => rows.fold<double>(0, (sum, r) => sum + r.pendingDays);
}
