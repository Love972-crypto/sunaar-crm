import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/managed_user.dart';
import '../../services/loans_api.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_table_header_text_filter.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/form_section.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// Employee Loan / Advance management (HRMS Phase-4 Day 7 — `LoansApi` /
/// `backend/db/migrate-employee-loans.sql`).
///
/// Records the loans/advances the Phase-3 payroll engine recovers in
/// installments through the monthly run. The list's **Outstanding** is the single
/// number that RECONCILES to what the run actually deducted: the recovery ledger
/// (`loan_recovery_applications`) is debited ONLY at the run `pay` transition,
/// keyed `(loan_id, run_id)`, so a draft recompute only *proposes* the per-line
/// EMI and never moves this balance (R3 / R-IMMUT). "View logs" shows that ledger
/// so Outstanding = principal − SUM(recovered).
///
/// READS are manager-tier; WRITES (record / edit EMI / cancel) are admin-tier —
/// the backend enforces tier + RLS; this page only gates the affordances:
///   • super_admin / admin → record / edit / cancel
///   • manager      → READ-ONLY list (no write actions)
///
/// Reuses the shared list-page anatomy verbatim (AppShell + AttendanceContent +
/// AttendancePageHeader + FilterToolbar + FilterFab + BrandLoadingView +
/// EmptyState), the side-sheet `FormSection` editor, and `showAppConfirm` for the
/// consequential cancel — no new component, no colour literal.
class LoanAdvancePage extends StatefulWidget {
  const LoanAdvancePage({super.key});

  @override
  State<LoanAdvancePage> createState() => _LoanAdvancePageState();
}

/// Human labels for the loan status enum (mirrors the backend
/// active | closed | cancelled). One source of truth for the chip + filter.
const Map<String, String> _kLoanStatuses = {
  'active': 'Active',
  'closed': 'Closed',
  'cancelled': 'Cancelled',
};

class _LoanAdvancePageState extends State<LoanAdvancePage> {
  List<EmployeeLoan> _items = const [];
  bool _loading = true;
  String? _error;
  bool _didInit = false;

  bool _canWrite = false; // super_admin / admin → record / edit / cancel

  final TextEditingController _searchController = TextEditingController();
  // Default to active so the list isn't cluttered with settled/cancelled loans.
  String? _statusFilter = 'active';
  String? _branchFilter;
  DateTimeRange? _disbursedRange;
  // Per-column identity funnels (16-Jul-2026 owner order) — desktop headers only.
  // This ledger loads the complete status-scoped set, so the contains predicate
  // honestly narrows the full loaded set client-side (like search). Compact
  // widths cover the same fields via search.
  String? _fEmpCode;
  String? _fName;
  String? _busyId; // a cancel in flight for this loan id
  int _compactVisibleCount = 50;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _canWrite = role == 'super_admin' || role == 'admin';
    _fetch();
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
      setState(() => _compactVisibleCount = 50);
    }
  }

  String get _searchText => _searchController.text.trim();

  List<String> get _branchOptions {
    final values = _items
        .map((item) => item.branchName?.trim() ?? '')
        .where((value) => value.isNotEmpty)
        .toSet()
        .toList(growable: false);
    values.sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return values;
  }

  // The list endpoint filters by status server-side; the search box additionally
  // narrows the rendered rows client-side so typing feels instant. Matches the
  // employee name + code + branch + the loan reason.
  List<EmployeeLoan> get _visible {
    final q = _searchText.toLowerCase();
    final empCodeNeedle = _fEmpCode?.trim().toLowerCase();
    final nameNeedle = _fName?.trim().toLowerCase();
    final selectedBranch = _branchFilter?.toLowerCase();
    final range = _disbursedRange;
    return _items.where((l) {
      if (selectedBranch != null &&
          (l.branchName?.trim().toLowerCase() ?? '') != selectedBranch) {
        return false;
      }
      // Per-column identity funnels — contains, over the complete loaded set.
      if (empCodeNeedle != null && empCodeNeedle.isNotEmpty) {
        if (!(l.empCode ?? '').toLowerCase().contains(empCodeNeedle)) {
          return false;
        }
      }
      if (nameNeedle != null && nameNeedle.isNotEmpty) {
        if (!(l.employeeName ?? '').toLowerCase().contains(nameNeedle)) {
          return false;
        }
      }
      if (range != null) {
        final disbursedOn = DateTime.tryParse(l.disbursedOn ?? '');
        if (disbursedOn == null ||
            disbursedOn.isBefore(_dateOnly(range.start)) ||
            disbursedOn.isAfter(_dateOnly(range.end))) {
          return false;
        }
      }
      if (q.isEmpty) return true;
      final haystack = [
        l.employeeName ?? '',
        l.empCode ?? '',
        l.branchName ?? '',
        l.reason ?? '',
      ].join(' ').toLowerCase();
      return haystack.contains(q);
    }).toList();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final rows = await context.read<LoansApi>().list(status: _statusFilter);
      if (!mounted) return;
      setState(() {
        _items = rows;
        _compactVisibleCount = 50;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load loans. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load loans. Please try again.';
      });
    }
  }

  void _onPickStatus(String? id) {
    if (id == _statusFilter) return;
    setState(() {
      _statusFilter = id;
      _compactVisibleCount = 50;
    });
    _fetch();
  }

  void _onPickBranch(String? value) {
    if (value == _branchFilter) return;
    setState(() {
      _branchFilter = value;
      _compactVisibleCount = 50;
    });
  }

  DateTime _dateOnly(DateTime value) =>
      DateTime(value.year, value.month, value.day);

  static String _ymd(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  DateTimeRange _disbursedPreset(String value) {
    final today = _dateOnly(DateTime.now());
    return switch (value) {
      'today' => DateTimeRange(start: today, end: today),
      'last_7_days' => DateTimeRange(
        start: today.subtract(const Duration(days: 6)),
        end: today,
      ),
      'last_30_days' => DateTimeRange(
        start: today.subtract(const Duration(days: 29)),
        end: today,
      ),
      'this_month' => DateTimeRange(
        start: DateTime(today.year, today.month),
        end: today,
      ),
      _ => throw ArgumentError.value(value, 'value'),
    };
  }

  bool _sameRange(DateTimeRange left, DateTimeRange right) =>
      _ymd(left.start) == _ymd(right.start) &&
      _ymd(left.end) == _ymd(right.end);

  String? get _disbursedFilterValue {
    final range = _disbursedRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameRange(range, _disbursedPreset(preset))) return preset;
    }
    return 'selected:${_ymd(range.start)}:${_ymd(range.end)}';
  }

  Future<void> _pickDisbursedRange() async {
    final today = _dateOnly(DateTime.now());
    final picked = await showBrandDateRange(
      context,
      initial: _disbursedRange,
      firstDate: DateTime(today.year - 10),
      lastDate: today,
      title: 'Loan disbursement date range',
    );
    if (picked == null || !mounted) return;
    if (_disbursedRange != null && _sameRange(_disbursedRange!, picked)) return;
    setState(() {
      _disbursedRange = picked;
      _compactVisibleCount = 50;
    });
  }

  void _onPickDisbursedRange(String? value) {
    if (value == null) {
      if (_disbursedRange == null) return;
      setState(() {
        _disbursedRange = null;
        _compactVisibleCount = 50;
      });
      return;
    }
    if (value == 'choose') {
      _pickDisbursedRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _disbursedPreset(value);
    if (_disbursedRange != null && _sameRange(_disbursedRange!, next)) return;
    setState(() {
      _disbursedRange = next;
      _compactVisibleCount = 50;
    });
  }

  Future<void> _openEditor({EmployeeLoan? existing}) async {
    if (!_canWrite) return;
    final saved = await showAppSideSheet<bool>(
      context,
      child: _LoanEditor(existing: existing),
    );
    if (saved == true) await _fetch();
  }

  Future<void> _openLogs(EmployeeLoan loan) async {
    await showAppSideSheet<void>(context, child: _LoanLogsSheet(loan: loan));
  }

  Future<void> _cancel(EmployeeLoan loan) async {
    if (!_canWrite || _busyId != null) return;
    final who = (loan.employeeName ?? 'this employee').trim();
    final result = await showAppConfirm(
      context,
      title: 'Cancel this loan?',
      message:
          'Stops further recovery of ${who.isEmpty ? 'this employee' : who}\'s '
          'loan (₹${inr(loan.outstanding)} still outstanding). Amounts already '
          'recovered by past runs are NOT reversed — only future installments '
          'stop. This cannot be undone.',
      confirmLabel: 'Cancel loan',
      cancelLabel: 'Keep loan',
      danger: true,
      icon: Icons.money_off_rounded,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busyId = loan.id);
    try {
      await context.read<LoansApi>().update(loan.id, status: 'cancelled');
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.success(context, 'Loan cancelled.');
      await _fetch();
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not cancel the loan. Please try again.');
    }
  }

  // ── Filters (FilterToolbar dropdowns + the mobile FilterFab) ─────────────────
  List<FilterSpec> _filterSpecs() {
    final range = _disbursedRange;
    final dateValue = _disbursedFilterValue;
    return [
      FilterSpec(
        label: 'Branch',
        allLabel: 'All branches',
        icon: Icons.apartment_outlined,
        value: _branchFilter,
        options: [
          for (final branch in _branchOptions)
            AppSearchableItem<String?>(branch, branch),
        ],
        onChanged: _onPickBranch,
      ),
      FilterSpec(
        label: 'Disbursed on',
        allLabel: 'All dates',
        icon: Icons.event_outlined,
        value: dateValue,
        options: [
          const AppSearchableItem<String?>('today', 'Today'),
          const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
          const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
          const AppSearchableItem<String?>('this_month', 'This month'),
          if (range != null && dateValue?.startsWith('selected:') == true)
            AppSearchableItem<String?>(
              dateValue,
              '${formatDate(range.start)} - ${formatDate(range.end)}',
            ),
          const AppSearchableItem<String?>('choose', 'Choose date range...'),
        ],
        onChanged: _onPickDisbursedRange,
      ),
      FilterSpec(
        label: 'Status',
        allLabel: 'All statuses',
        icon: Icons.toggle_on_outlined,
        value: _statusFilter,
        options: [
          for (final e in _kLoanStatuses.entries)
            AppSearchableItem<String?>(e.key, e.value),
        ],
        onChanged: _onPickStatus,
      ),
    ];
  }

  bool get _hasActiveFilters =>
      _searchText.isNotEmpty ||
      _branchFilter != null ||
      _disbursedRange != null ||
      _statusFilter != null ||
      _fEmpCode != null ||
      _fName != null;

  void _clearAllFilters() {
    final refetch = _statusFilter != null;
    _searchController.clear();
    setState(() {
      _branchFilter = null;
      _disbursedRange = null;
      _statusFilter = null;
      _fEmpCode = null;
      _fName = null;
      _compactVisibleCount = 50;
    });
    if (refetch) _fetch();
  }

  void _onEmpCodeFilter(String? value) {
    if (value == _fEmpCode) return;
    setState(() {
      _fEmpCode = value;
      _compactVisibleCount = 50;
    });
  }

  void _onNameFilter(String? value) {
    if (value == _fName) return;
    setState(() {
      _fName = value;
      _compactVisibleCount = 50;
    });
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'loan-advance',
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasActiveFilters ? _clearAllFilters : null,
              heroTag: 'loan-advance-filter-fab',
            )
          : null,
      child: Builder(builder: _body),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _retry(_error!);
    if (context.useDataTable) return _desktopRegistry();
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(
          top: AppSpacing.md,
          bottom: AppSpacing.xxl,
        ),
        children: [
          AttendanceContent(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageHeader(),
                const SizedBox(height: AppSpacing.md),
                _filterRow(),
                const SizedBox(height: AppSpacing.lg),
                if (_visible.isEmpty)
                  _empty()
                else ...[
                  _countLine(),
                  const SizedBox(height: AppSpacing.sm),
                  for (final l in _compactItems) ...[
                    _card(context, l),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  if (_compactItems.length < _visible.length) _loadMoreButton(),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _desktopRegistry() {
    final tableFilters = _filterSpecs();
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(
          top: AppSpacing.md,
          bottom: AppSpacing.xxl,
        ),
        children: [
          AttendanceContent(child: _pageHeader()),
          const SizedBox(height: AppSpacing.md),
          AppPagedDataTable<EmployeeLoan>(
            naturalHeight: true,
            pageSize: 50,
            minTableWidth: 1680,
            refreshKey: (
              _items,
              _searchText,
              _branchFilter,
              _disbursedFilterValue,
              _statusFilter,
              _fEmpCode,
              _fName,
            ),
            fetch: _pagedLoans,
            columnFilters: {
              2: tableFilters[0],
              7: tableFilters[1],
              9: tableFilters[2],
            },
            controlBand: _filterRow(),
            emptyBuilder: (_) => _empty(embedded: true),
            columns: [
              // Identity columns carry per-column contains funnels (16-Jul-2026
              // owner order) — same trigger visual as the value-set funnels.
              appTableTextFilteredColumn(
                const DataColumn(label: Text('EMP CODE')),
                label: 'Emp code',
                value: _fEmpCode,
                onChanged: _onEmpCodeFilter,
              ),
              appTableTextFilteredColumn(
                const DataColumn(label: Text('EMPLOYEE')),
                label: 'Employee',
                value: _fName,
                onChanged: _onNameFilter,
              ),
              const DataColumn(label: Text('BRANCH')),
              const DataColumn(label: Text('PRINCIPAL'), numeric: true),
              const DataColumn(label: Text('RECOVERED'), numeric: true),
              const DataColumn(label: Text('OUTSTANDING'), numeric: true),
              const DataColumn(label: Text('EMI / RUN'), numeric: true),
              const DataColumn(label: Text('DISBURSED ON')),
              const DataColumn(label: Text('REASON')),
              const DataColumn(label: Text('STATUS')),
              const DataColumn(label: Text('ACTION')),
            ],
            cellsBuilder: (context, loan, _) => [
              DataCell(Text(_tableValue(loan.empCode))),
              DataCell(_tableText(loan.employeeName, maxWidth: 180)),
              DataCell(_tableText(loan.branchName, maxWidth: 150)),
              DataCell(Text('₹${inr(loan.principal)}')),
              DataCell(Text('₹${inr(loan.totalDebit)}')),
              DataCell(
                Text(
                  '₹${inr(loan.outstanding)}',
                  style: const TextStyle(
                    color: AppColors.errorInk,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              DataCell(Text('₹${inr(loan.installment)}')),
              DataCell(Text(_formattedDate(loan.disbursedOn))),
              DataCell(_tableText(loan.reason, maxWidth: 220)),
              DataCell(
                AppChip(
                  label: _kLoanStatuses[loan.status] ?? loan.status,
                  variant: _statusVariant(loan.status),
                  icon: _statusIcon(loan.status),
                  dense: true,
                ),
              ),
              DataCell(_tableActions(loan)),
            ],
          ),
        ],
      ),
    );
  }

  Future<PagedResult<EmployeeLoan>> _pagedLoans(int page, int limit) async {
    final rows = _visible;
    final start = (page - 1) * limit;
    if (start >= rows.length) {
      return PagedResult(const <EmployeeLoan>[], rows.length);
    }
    final end = (start + limit).clamp(0, rows.length);
    return PagedResult(rows.sublist(start, end), rows.length);
  }

  List<EmployeeLoan> get _compactItems =>
      _visible.take(_compactVisibleCount).toList(growable: false);

  Widget _loadMoreButton() => Align(
    alignment: Alignment.center,
    child: AppButton(
      label: 'Load 50 more',
      icon: Icons.expand_more_rounded,
      variant: AppButtonVariant.secondary,
      onPressed: () => setState(() {
        _compactVisibleCount += 50;
      }),
    ),
  );

  Widget _tableText(String? value, {required double maxWidth}) =>
      ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Text(
          _tableValue(value),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      );

  String _tableValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  String _formattedDate(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : formatDate(text);
  }

  Widget _tableActions(EmployeeLoan loan) {
    if (_busyId == loan.id) {
      return const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.4),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppButton(
          label: 'View logs',
          icon: Icons.receipt_long_outlined,
          variant: AppButtonVariant.tertiary,
          forceIconOnly: true,
          onPressed: () => _openLogs(loan),
        ),
        if (_canWrite && loan.isActive) ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Edit',
            icon: Icons.edit_outlined,
            variant: AppButtonVariant.secondary,
            forceIconOnly: true,
            onPressed: () => _openEditor(existing: loan),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Cancel loan',
            icon: Icons.money_off_rounded,
            variant: AppButtonVariant.tertiary,
            forceIconOnly: true,
            onPressed: () => _cancel(loan),
          ),
        ],
      ],
    );
  }

  Widget _pageHeader() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    mainAxisSize: MainAxisSize.min,
    children: const [
      AttendancePageHeader(
        icon: Icons.account_balance_outlined,
        title: 'Loans & advances',
      ),
      SizedBox(height: AppSpacing.lg),
      AppInlineNotice(
        title:
            'Recovery is proposed inside the payroll run. It is reduced to '
            'whatever net pay is left; the rest stays outstanding and is '
            'recovered by later runs at the same EMI.',
        message:
            'Do not also deduct it by hand — the next run that is computed takes '
            'it, up to whatever net pay allows. It reduces net pay and is printed '
            'on the payslip as “Loan recovery (EMI)”, inside Total Deductions.',
        tone: AppInlineNoticeTone.warning,
      ),
    ],
  );

  // The ONE shared filter toolbar: search + Status dropdown + (admin) a
  // "Record loan" action — same single-row treatment as the wage-components page.
  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee, code or reason...',
    filters: _filterSpecs(),
    onClearAll: _hasActiveFilters ? _clearAllFilters : null,
    externalCompactFilterTrigger: true,
    actions: [
      if (_canWrite)
        AppButton(
          label: 'Record loan',
          icon: Icons.add_rounded,
          onPressed: () => _openEditor(),
        ),
    ],
  );

  Widget _countLine() {
    final total = _visible.length;
    final word = total == 1 ? 'loan' : 'loans';
    return Text(
      _hasActiveFilters ? '$total matching $word' : '$total $word',
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  Widget _empty({bool embedded = false}) {
    if (_hasActiveFilters) {
      return Padding(
        padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
        child: EmptyState(
          embedded: embedded,
          title: 'No matching loans',
          message:
              'Try a different search or clear the Branch, Disbursed on, and Status filters.',
          actionLabel: 'Clear filters & search',
          onAction: _clearAllFilters,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
      child: EmptyState(
        embedded: embedded,
        title: 'No loans or advances',
        message: _canWrite
            ? 'Record a loan or advance to recover it automatically through payroll.'
            : 'No loans or advances are recorded for the selected filters.',
        actionLabel: _canWrite ? 'Record loan' : null,
        onAction: _canWrite ? () => _openEditor() : null,
      ),
    );
  }

  Widget _card(BuildContext context, EmployeeLoan l) {
    final colors = context.colors;
    final busy = _busyId == l.id;
    final accent = _statusColor(l.status);
    // % recovered — a quick read of how far the loan is along (clamped 0–1).
    final pct = l.principal > 0
        ? (l.totalDebit / l.principal).clamp(0.0, 1.0)
        : (l.isClosed ? 1.0 : 0.0);

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(accent: accent)
          : BoxDecoration(
              gradient: colors.isDark ? null : AppGradients.surfaceSheen,
              color: colors.isDark ? colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 4,
            child: DecoratedBox(decoration: BoxDecoration(color: accent)),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Identity + status.
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _identity(l)),
                    const SizedBox(width: AppSpacing.sm),
                    _statusChip(l.status),
                  ],
                ),
                if ((l.reason ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    l.reason!.trim(),
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                // Money breakdown — Outstanding is the headline number that
                // reconciles to what runs have deducted.
                _moneyRow(l),
                const SizedBox(height: AppSpacing.md),
                _progressBar(pct, accent),
                const SizedBox(height: AppSpacing.md),
                _actions(l, busy),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _identity(EmployeeLoan l) {
    final colors = context.colors;
    final name = (l.employeeName ?? '').trim();
    final branch = (l.branchName ?? '').trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        // Name + code as a Wrap so the code chip drops below the name on a narrow
        // card (≤360) instead of overflowing the squeezed identity column.
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.xs,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              name.isEmpty ? 'Employee' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 15,
                fontWeight: FontWeight.w800,
              ),
            ),
            if ((l.empCode ?? '').trim().isNotEmpty)
              EmployeeCodeChip(l.empCode, dense: true),
          ],
        ),
        if (branch.isNotEmpty) ...[
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(
                Icons.apartment_outlined,
                size: 13,
                color: colors.textTertiary,
              ),
              const SizedBox(width: 4),
              Flexible(
                child: Text(
                  branch,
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
        ],
      ],
    );
  }

  Widget _moneyRow(EmployeeLoan l) {
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.sm,
      children: [
        _metric('Outstanding', l.outstanding, AppColors.error, strong: true),
        _metric('Principal', l.principal, AppColors.primary),
        _metric('Recovered', l.totalDebit, AppColors.success),
        _metric('EMI / run', l.installment, context.colors.textSecondary),
      ],
    );
  }

  Widget _metric(
    String label,
    double value,
    Color accent, {
    bool strong = false,
  }) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          '₹${inr(value)}',
          style: TextStyle(
            color: strong ? accent : colors.textPrimary,
            fontSize: strong ? context.prominentValueSize : 15,
            fontWeight: strong ? FontWeight.w900 : FontWeight.w800,
            height: 1,
          ),
        ),
      ],
    );
  }

  Widget _progressBar(double pct, Color accent) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: LinearProgressIndicator(
            value: pct,
            minHeight: 6,
            backgroundColor: colors.surfaceMuted,
            valueColor: AlwaysStoppedAnimation<Color>(accent),
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '${(pct * 100).round()}% recovered',
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }

  Widget _actions(EmployeeLoan l, bool busy) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        if (busy)
          const SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          )
        else ...[
          AppButton(
            label: 'View logs',
            icon: Icons.receipt_long_outlined,
            variant: AppButtonVariant.tertiary,
            onPressed: () => _openLogs(l),
          ),
          if (_canWrite && l.isActive) ...[
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Edit',
              icon: Icons.edit_outlined,
              variant: AppButtonVariant.secondary,
              onPressed: () => _openEditor(existing: l),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Cancel loan',
              icon: Icons.money_off_rounded,
              variant: AppButtonVariant.tertiary,
              onPressed: () => _cancel(l),
            ),
          ],
        ],
      ],
    );
  }

  Widget _statusChip(String status) {
    return AppChip(
      label: _kLoanStatuses[status] ?? status,
      variant: _statusVariant(status),
      icon: _statusIcon(status),
    );
  }

  static AppChipVariant _statusVariant(String status) => switch (status) {
    'active' => AppChipVariant.success,
    'closed' => AppChipVariant.neutral,
    'cancelled' => AppChipVariant.danger,
    _ => AppChipVariant.neutral,
  };

  static IconData _statusIcon(String status) => switch (status) {
    'active' => Icons.autorenew_rounded,
    'closed' => Icons.check_circle_outline_rounded,
    'cancelled' => Icons.block_rounded,
    _ => Icons.help_outline_rounded,
  };

  static Color _statusColor(String status) => switch (status) {
    'active' => AppColors.success,
    'closed' => AppColors.primary,
    'cancelled' => AppColors.error,
    _ => AppColors.primary,
  };

  Widget _retry(String message) => AppErrorState(
    title: 'Could not load loans',
    message: message,
    onRetry: _fetch,
  );
}

/// Record / edit side-sheet for a loan (admin-tier). On RECORD the employee +
/// principal are set (the backend seeds `outstanding = principal`, `status =
/// active`); on EDIT the employee + principal are LOCKED (the engine owns the
/// running balance) and only the per-run EMI + reason are editable. Pops `true`
/// on a successful save so the list refreshes.
class _LoanEditor extends StatefulWidget {
  const _LoanEditor({this.existing});

  final EmployeeLoan? existing;

  bool get isEdit => existing != null;

  @override
  State<_LoanEditor> createState() => _LoanEditorState();
}

class _LoanEditorState extends State<_LoanEditor> {
  late final TextEditingController _principal;
  late final TextEditingController _installment;
  late final TextEditingController _reason;

  // Employee picker (record only). Loaded lazily on open.
  List<ManagedUser> _employees = const [];
  bool _loadingEmployees = false;
  String? _userId;

  bool _saving = false;
  String? _amountError; // inline amount-coherence message

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _principal = TextEditingController(
      text: e != null ? _trimAmount(e.principal) : '',
    );
    _installment = TextEditingController(
      text: e != null && e.installment > 0 ? _trimAmount(e.installment) : '',
    );
    _reason = TextEditingController(text: e?.reason ?? '');
    _userId = e?.userId;
    if (!widget.isEdit) _loadEmployees();
  }

  @override
  void dispose() {
    _principal.dispose();
    _installment.dispose();
    _reason.dispose();
    super.dispose();
  }

  static String _trimAmount(double n) =>
      n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toString();

  Future<void> _loadEmployees() async {
    setState(() => _loadingEmployees = true);
    try {
      final page = await context.read<UserApi>().list(
        active: true,
        excludeOwner: true,
        limit: 200,
      );
      if (!mounted) return;
      setState(() {
        _employees = page.items;
        _loadingEmployees = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _employees = const [];
        _loadingEmployees = false;
      });
    }
  }

  double? _positiveAmount(TextEditingController c) {
    final v = double.tryParse(c.text.trim());
    if (v == null || v <= 0) return null;
    return v;
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _amountError = null);

    if (!widget.isEdit && (_userId == null || _userId!.isEmpty)) {
      AppSnack.warning(context, 'Pick the employee this loan is for.');
      return;
    }

    // Installment is required + positive (an EMI of 0 recovers nothing — the
    // plan wants an auto-proposed installment). Principal required on record.
    final installment = _positiveAmount(_installment);
    if (installment == null) {
      setState(
        () =>
            _amountError = 'Enter a per-run installment (EMI) greater than ₹0.',
      );
      return;
    }

    double? principal;
    if (!widget.isEdit) {
      principal = _positiveAmount(_principal);
      if (principal == null) {
        setState(
          () => _amountError = 'Enter a loan/advance amount greater than ₹0.',
        );
        return;
      }
      if (installment > principal) {
        setState(
          () => _amountError = 'The installment cannot exceed the loan amount.',
        );
        return;
      }
    }

    setState(() => _saving = true);
    final api = context.read<LoansApi>();
    final reason = _reason.text.trim();
    try {
      if (widget.isEdit) {
        await api.update(
          widget.existing!.id,
          installment: installment,
          reason: reason,
        );
      } else {
        await api.create(
          userId: _userId!,
          principal: principal!,
          installment: installment,
          reason: reason.isEmpty ? null : reason,
        );
      }
      if (!mounted) return;
      AppSnack.success(
        context,
        widget.isEdit ? 'Loan updated.' : 'Loan recorded.',
        title: 'Saved',
      );
      Navigator.of(context).pop(true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _handleDioError(e);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save the loan. Please try again.');
    }
  }

  void _handleDioError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    if (code == 'invalid_body' || e.response?.statusCode == 400) {
      setState(
        () => _amountError =
            'Check the amounts — the installment must be a positive value no '
            'greater than the loan.',
      );
      AppSnack.error(context, 'Please fix the highlighted field.');
      return;
    }
    if (e.type == DioExceptionType.connectionError) {
      AppSnack.error(
        context,
        'Could not reach the server. Check your connection.',
      );
      return;
    }
    AppSnack.error(context, 'Could not save the loan. Please try again.');
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: widget.isEdit ? 'Edit loan' : 'Record loan / advance',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _detailsSection(),
              const SizedBox(height: AppSpacing.xl),
              AppButton(
                label: widget.isEdit ? 'Save changes' : 'Record loan',
                icon: Icons.check_rounded,
                fullWidth: true,
                loading: _saving,
                keepLabelOnMobile: true,
                onPressed: _save,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _detailsSection() {
    final e = widget.existing;
    return FormSection(
      title: 'Loan / advance',
      subtitle: widget.isEdit
          ? 'The engine owns the running balance — edit the EMI or note.'
          : 'Recovered in installments through the monthly payroll run.',
      icon: Icons.account_balance_outlined,
      children: [
        if (widget.isEdit) _lockedEmployee(e!) else _employeePicker(),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _principal,
          label: 'Loan / advance amount (₹) *',
          hint: 'e.g. 20000',
          icon: Icons.currency_rupee_rounded,
          enabled: !widget.isEdit, // engine-owned once recorded
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          helper: widget.isEdit
              ? 'The principal is fixed once recorded.'
              : 'The full amount disbursed. Outstanding starts here.',
          onChanged: (_) {
            if (_amountError != null) setState(() => _amountError = null);
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _installment,
          label: 'Installment per run (EMI) (₹) *',
          hint: 'e.g. 2000',
          icon: Icons.event_repeat_outlined,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          helper:
              'Proposed per run; capped at net pay so net never goes negative, '
              'and admin-overridable on the run before finalize.',
          onChanged: (_) {
            if (_amountError != null) setState(() => _amountError = null);
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _reason,
          label: 'Reason / note',
          hint: 'e.g. Festival advance',
          icon: Icons.notes_rounded,
          maxLines: 2,
          alignLabelWithHint: true,
          textCapitalization: TextCapitalization.sentences,
        ),
        if (_amountError != null) ...[
          const SizedBox(height: AppSpacing.sm),
          _inlineError(_amountError!),
        ],
      ],
    );
  }

  Widget _employeePicker() {
    if (_loadingEmployees) {
      return Row(
        children: [
          const SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            'Loading employees…',
            style: TextStyle(color: context.colors.textSecondary, fontSize: 13),
          ),
        ],
      );
    }
    return AppSearchableSelect<String?>(
      value: _userId,
      label: 'Employee *',
      icon: Icons.person_outline_rounded,
      searchHint: 'Search employee or code...',
      items: [
        // Canonical §2.4 identity label: `emp code · name · branch` (ManagedUser.pickerLabel).
        for (final u in _employees)
          AppSearchableItem<String?>(
            u.id,
            u.pickerLabel,
            searchText: u.roleLabel,
          ),
      ],
      onChanged: (v) => setState(() => _userId = v),
    );
  }

  Widget _lockedEmployee(EmployeeLoan e) {
    final colors = context.colors;
    final name = (e.employeeName ?? 'Employee').trim();
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration()
          : BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
      child: Row(
        children: [
          Icon(
            Icons.person_outline_rounded,
            size: 18,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              name.isEmpty ? 'Employee' : name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          EmployeeCodeChip(e.empCode, dense: true),
        ],
      ),
    );
  }

  Widget _inlineError(String message) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Icon(Icons.error_outline_rounded, size: 15, color: AppColors.error),
      const SizedBox(width: AppSpacing.xs),
      Expanded(
        child: Text(
          message,
          style: const TextStyle(color: AppColors.errorInk, fontSize: 12.5),
        ),
      ),
    ],
  );
}

/// "View logs" side-sheet — the recovery ledger for one loan
/// (`GET /v1/loans/:id/logs`). Each row is what a payroll run actually recovered
/// at its `pay` transition (idempotency-keyed `(loan_id, run_id)`), newest first.
/// The footer reconciles Outstanding = principal − SUM(recovered) so the number
/// on the list is auditable.
class _LoanLogsSheet extends StatefulWidget {
  const _LoanLogsSheet({required this.loan});

  final EmployeeLoan loan;

  @override
  State<_LoanLogsSheet> createState() => _LoanLogsSheetState();
}

class _LoanLogsSheetState extends State<_LoanLogsSheet> {
  List<RecoveryLogEntry> _logs = const [];
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final logs = await context.read<LoansApi>().logs(widget.loan.id);
      if (!mounted) return;
      setState(() {
        _logs = logs;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the recovery logs. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Recovery logs',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(child: _body()),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(AppSpacing.xl),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                size: 48,
                color: AppColors.error,
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(color: context.colors.textPrimary),
              ),
              const SizedBox(height: AppSpacing.lg),
              TextButton.icon(
                onPressed: _fetch,
                icon: const Icon(Icons.refresh_rounded),
                label: const Text('Retry'),
              ),
            ],
          ),
        ),
      );
    }

    final l = widget.loan;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _reconcileCard(l),
        const SizedBox(height: AppSpacing.lg),
        if (_logs.isEmpty)
          const EmptyState(
            title: 'No recovery yet',
            message:
                'No run has recovered against this loan yet. The ledger updates '
                'when a run is marked paid.',
          )
        else ...[
          Text(
            'Recovered by run',
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          for (final log in _logs) ...[
            _logRow(log),
            const SizedBox(height: AppSpacing.sm),
          ],
        ],
      ],
    );
  }

  Widget _reconcileCard(EmployeeLoan l) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(accent: AppColors.primary)
          : BoxDecoration(
              gradient: colors.isDark ? null : AppGradients.surfaceSheen,
              color: colors.isDark ? colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
              boxShadow: colors.isDark ? null : AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            (l.employeeName ?? 'Employee').trim().isEmpty
                ? 'Employee'
                : l.employeeName!.trim(),
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _reconLine('Principal', l.principal),
          _reconLine(
            'Recovered so far',
            l.totalDebit,
            accent: AppColors.success,
          ),
          Divider(height: AppSpacing.lg, color: colors.softBorder),
          _reconLine(
            'Outstanding',
            l.outstanding,
            accent: AppColors.error,
            strong: true,
          ),
        ],
      ),
    );
  }

  Widget _reconLine(
    String label,
    double value, {
    Color? accent,
    bool strong = false,
  }) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          Expanded(
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: strong ? 14 : 13,
                fontWeight: strong ? FontWeight.w800 : FontWeight.w600,
              ),
            ),
          ),
          Text(
            '₹${inr(value)}',
            style: TextStyle(
              color: accent ?? colors.textPrimary,
              fontSize: strong ? context.sectionTitleSize : 14,
              fontWeight: strong ? FontWeight.w900 : FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _logRow(RecoveryLogEntry log) {
    final colors = context.colors;
    final period = _periodLabel(log);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration()
          : BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: context.isHrmsClay
                  ? context.hrmsClay.semanticSurface(AppColors.success)
                  : AppColors.success.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.sm),
            ),
            child: const Icon(
              Icons.payments_outlined,
              size: 18,
              color: AppColors.success,
            ),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  period,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if ((log.appliedAt ?? '').isNotEmpty) ...[
                  const SizedBox(height: 2),
                  Text(
                    'Paid ${formatDate(log.appliedAt)}',
                    style: TextStyle(
                      color: colors.textTertiary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            '-₹${inr(log.amount)}',
            style: const TextStyle(
              color: AppColors.errorInk,
              fontSize: 14.5,
              fontWeight: FontWeight.w900,
            ),
          ),
        ],
      ),
    );
  }

  /// Run-period label — canonical `dd-MMM-yyyy` via `formatDateRange` (§4.7,
  /// never a raw ISO string in visible UI); 'Payroll run' when the log has no period.
  static String _periodLabel(RecoveryLogEntry log) {
    final range = formatDateRange(log.periodStart, log.periodEnd);
    return range.isEmpty ? 'Payroll run' : range;
  }
}
