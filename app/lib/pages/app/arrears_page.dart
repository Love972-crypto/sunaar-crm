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

/// Employee Arrears (back-pay) management (HRMS Phase-4 Day 7 — `ArrearsApi` /
/// `backend/db/migrate-employee-arrears.sql`).
///
/// Records back-pay owed to an employee that the Phase-3 payroll engine PAYS out
/// through the monthly run as a typed earning (`arrears_paid`) — its own labelled
/// earnings row, distinct from the generic owner-override `other_earnings`. The
/// list's **Outstanding** (= created − paid) is the running balance still owed;
/// it's bumped ONLY at the run `pay` transition, keyed `(arrears_id, run_id)`, so
/// it reconciles to what runs have actually paid. "View logs" shows that payout
/// ledger.
///
/// READS are manager-tier; WRITES (record / edit / cancel) are admin-tier — the
/// backend enforces tier + RLS; this page only gates the affordances:
///   • super_admin / admin → record / edit / cancel
///   • manager      → READ-ONLY list (no write actions)
///
/// Twin of the Loan/Advance page; reuses the same shared list-page anatomy +
/// side-sheet `FormSection` editor + `showAppConfirm` — no new component, no
/// colour literal.
class ArrearsPage extends StatefulWidget {
  const ArrearsPage({super.key});

  @override
  State<ArrearsPage> createState() => _ArrearsPageState();
}

/// Human labels for the arrears status enum (mirrors the backend
/// pending | paid | cancelled). One source of truth for the chip + filter.
const Map<String, String> _kArrearsStatuses = {
  'pending': 'Pending',
  'paid': 'Paid',
  'cancelled': 'Cancelled',
};

class _ArrearsPageState extends State<ArrearsPage> {
  List<EmployeeArrears> _items = const [];
  bool _loading = true;
  String? _error;
  bool _didInit = false;

  bool _canWrite = false; // super_admin / admin → record / edit / cancel

  final TextEditingController _searchController = TextEditingController();
  // Default to pending so the list shows what still owes payout.
  String? _statusFilter = 'pending';
  String? _branchFilter;
  DateTimeRange? _effectiveRange;
  // Per-column identity funnels (16-Jul-2026 owner order) — desktop headers only.
  // This ledger loads the complete status-scoped set, so the contains predicate
  // honestly narrows the full loaded set client-side (like search). Compact
  // widths cover the same fields via search.
  String? _fEmpCode;
  String? _fName;
  String? _busyId; // a cancel in flight for this arrears id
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

  List<EmployeeArrears> get _visible {
    final q = _searchText.toLowerCase();
    final empCodeNeedle = _fEmpCode?.trim().toLowerCase();
    final nameNeedle = _fName?.trim().toLowerCase();
    final selectedBranch = _branchFilter?.toLowerCase();
    final range = _effectiveRange;
    return _items.where((a) {
      if (selectedBranch != null &&
          (a.branchName?.trim().toLowerCase() ?? '') != selectedBranch) {
        return false;
      }
      // Per-column identity funnels — contains, over the complete loaded set.
      if (empCodeNeedle != null && empCodeNeedle.isNotEmpty) {
        if (!(a.empCode ?? '').toLowerCase().contains(empCodeNeedle)) {
          return false;
        }
      }
      if (nameNeedle != null && nameNeedle.isNotEmpty) {
        if (!(a.employeeName ?? '').toLowerCase().contains(nameNeedle)) {
          return false;
        }
      }
      if (range != null) {
        final effectiveOn = DateTime.tryParse(a.effectiveOn ?? '');
        if (effectiveOn == null ||
            effectiveOn.isBefore(_dateOnly(range.start)) ||
            effectiveOn.isAfter(_dateOnly(range.end))) {
          return false;
        }
      }
      if (q.isEmpty) return true;
      final haystack = [
        a.employeeName ?? '',
        a.empCode ?? '',
        a.branchName ?? '',
        a.reason ?? '',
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
      final rows = await context.read<ArrearsApi>().list(status: _statusFilter);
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
            : 'Could not load arrears. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load arrears. Please try again.';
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

  DateTimeRange _effectivePreset(String value) {
    final now = DateTime.now();
    final today = _dateOnly(now);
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

  String? get _effectiveFilterValue {
    final range = _effectiveRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameRange(range, _effectivePreset(preset))) return preset;
    }
    return 'selected:${_ymd(range.start)}:${_ymd(range.end)}';
  }

  Future<void> _pickEffectiveRange() async {
    final today = _dateOnly(DateTime.now());
    final picked = await showBrandDateRange(
      context,
      initial: _effectiveRange,
      firstDate: DateTime(today.year - 10),
      lastDate: today,
      title: 'Arrears effective date range',
    );
    if (picked == null || !mounted) return;
    if (_effectiveRange != null && _sameRange(_effectiveRange!, picked)) return;
    setState(() {
      _effectiveRange = picked;
      _compactVisibleCount = 50;
    });
  }

  void _onPickEffectiveRange(String? value) {
    if (value == null) {
      if (_effectiveRange == null) return;
      setState(() {
        _effectiveRange = null;
        _compactVisibleCount = 50;
      });
      return;
    }
    if (value == 'choose') {
      _pickEffectiveRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _effectivePreset(value);
    if (_effectiveRange != null && _sameRange(_effectiveRange!, next)) return;
    setState(() {
      _effectiveRange = next;
      _compactVisibleCount = 50;
    });
  }

  Future<void> _openEditor({EmployeeArrears? existing}) async {
    if (!_canWrite) return;
    final saved = await showAppSideSheet<bool>(
      context,
      child: _ArrearsEditor(existing: existing),
    );
    if (saved == true) await _fetch();
  }

  Future<void> _openLogs(EmployeeArrears arrears) async {
    await showAppSideSheet<void>(
      context,
      child: _ArrearsLogsSheet(arrears: arrears),
    );
  }

  Future<void> _cancel(EmployeeArrears a) async {
    if (!_canWrite || _busyId != null) return;
    final who = (a.employeeName ?? 'this employee').trim();
    final result = await showAppConfirm(
      context,
      title: 'Cancel these arrears?',
      message:
          'Stops further payout of ${who.isEmpty ? 'this employee' : who}\'s '
          'arrears (₹${inr(a.outstanding)} still outstanding). Amounts already '
          'paid by past runs are NOT clawed back — only future payout stops. '
          'This cannot be undone.',
      confirmLabel: 'Cancel arrears',
      cancelLabel: 'Keep arrears',
      danger: true,
      icon: Icons.money_off_rounded,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busyId = a.id);
    try {
      await context.read<ArrearsApi>().update(a.id, status: 'cancelled');
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.success(context, 'Arrears cancelled.');
      await _fetch();
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(
        context,
        'Could not cancel the arrears. Please try again.',
      );
    }
  }

  // ── Filters (FilterToolbar dropdowns + the mobile FilterFab) ─────────────────
  List<FilterSpec> _filterSpecs() {
    final range = _effectiveRange;
    final dateValue = _effectiveFilterValue;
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
        label: 'Effective on',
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
        onChanged: _onPickEffectiveRange,
      ),
      FilterSpec(
        label: 'Status',
        allLabel: 'All statuses',
        icon: Icons.toggle_on_outlined,
        value: _statusFilter,
        options: [
          for (final e in _kArrearsStatuses.entries)
            AppSearchableItem<String?>(e.key, e.value),
        ],
        onChanged: _onPickStatus,
      ),
    ];
  }

  bool get _hasActiveFilters =>
      _searchText.isNotEmpty ||
      _branchFilter != null ||
      _effectiveRange != null ||
      _statusFilter != null ||
      _fEmpCode != null ||
      _fName != null;

  void _clearAllFilters() {
    final refetch = _statusFilter != null;
    _searchController.clear();
    setState(() {
      _branchFilter = null;
      _effectiveRange = null;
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
      activeNav: 'arrears',
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasActiveFilters ? _clearAllFilters : null,
              heroTag: 'arrears-filter-fab',
            )
          : null,
      child: _body(),
    );
  }

  Widget _body() {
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
                  for (final a in _compactItems) ...[
                    _card(a),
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
          AppPagedDataTable<EmployeeArrears>(
            naturalHeight: true,
            pageSize: 50,
            minTableWidth: 1540,
            refreshKey: (
              _items,
              _searchText,
              _branchFilter,
              _effectiveFilterValue,
              _statusFilter,
              _fEmpCode,
              _fName,
            ),
            fetch: _pagedArrears,
            columnFilters: {
              2: tableFilters[0],
              6: tableFilters[1],
              8: tableFilters[2],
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
              const DataColumn(label: Text('TOTAL OWED'), numeric: true),
              const DataColumn(label: Text('PAID'), numeric: true),
              const DataColumn(label: Text('OUTSTANDING'), numeric: true),
              const DataColumn(label: Text('EFFECTIVE ON')),
              const DataColumn(label: Text('REASON')),
              const DataColumn(label: Text('STATUS')),
              const DataColumn(label: Text('ACTION')),
            ],
            cellsBuilder: (context, arrears, _) => [
              DataCell(Text(_tableValue(arrears.empCode))),
              DataCell(_tableText(arrears.employeeName, maxWidth: 180)),
              DataCell(_tableText(arrears.branchName, maxWidth: 150)),
              DataCell(Text('₹${inr(arrears.amountCreated)}')),
              DataCell(Text('₹${inr(arrears.amountPaid)}')),
              DataCell(
                Text(
                  '₹${inr(arrears.outstanding)}',
                  style: const TextStyle(
                    color: AppColors.warning,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              DataCell(Text(_formattedDate(arrears.effectiveOn))),
              DataCell(_tableText(arrears.reason, maxWidth: 220)),
              DataCell(
                AppChip(
                  label: _kArrearsStatuses[arrears.status] ?? arrears.status,
                  variant: _statusVariant(arrears.status),
                  icon: _statusIcon(arrears.status),
                  dense: true,
                ),
              ),
              DataCell(_tableActions(arrears)),
            ],
          ),
        ],
      ),
    );
  }

  Future<PagedResult<EmployeeArrears>> _pagedArrears(
    int page,
    int limit,
  ) async {
    final rows = _visible;
    final start = (page - 1) * limit;
    if (start >= rows.length) {
      return PagedResult(const <EmployeeArrears>[], rows.length);
    }
    final end = (start + limit).clamp(0, rows.length);
    return PagedResult(rows.sublist(start, end), rows.length);
  }

  List<EmployeeArrears> get _compactItems =>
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

  Widget _tableActions(EmployeeArrears arrears) {
    if (_busyId == arrears.id) {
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
          onPressed: () => _openLogs(arrears),
        ),
        if (_canWrite && arrears.isPending) ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Edit',
            icon: Icons.edit_outlined,
            variant: AppButtonVariant.secondary,
            forceIconOnly: true,
            onPressed: () => _openEditor(existing: arrears),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Cancel arrears',
            icon: Icons.money_off_rounded,
            variant: AppButtonVariant.tertiary,
            forceIconOnly: true,
            onPressed: () => _cancel(arrears),
          ),
        ],
      ],
    );
  }

  Widget _pageHeader() => AttendancePageHeader(
    icon: Icons.request_quote_outlined,
    title: 'Arrears',
  );

  // The ONE shared filter toolbar: search + Status dropdown + (admin) an
  // "Add arrears" action.
  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee, code or reason...',
    filters: _filterSpecs(),
    onClearAll: _hasActiveFilters ? _clearAllFilters : null,
    externalCompactFilterTrigger: true,
    actions: [
      if (_canWrite)
        AppButton(
          label: 'Add arrears',
          icon: Icons.add_rounded,
          onPressed: () => _openEditor(),
        ),
    ],
  );

  Widget _countLine() {
    final total = _visible.length;
    // "arrears" is mass-noun-ish; count the records as "entries".
    final word = total == 1 ? 'entry' : 'entries';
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
          title: 'No matching arrears',
          message:
              'Try a different search or clear the Branch, Effective on, and Status filters.',
          actionLabel: 'Clear filters & search',
          onAction: _clearAllFilters,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
      child: EmptyState(
        embedded: embedded,
        title: 'No arrears',
        message: _canWrite
            ? 'Add arrears (back-pay) to pay them out automatically through payroll.'
            : 'No arrears are recorded for the selected filters.',
        actionLabel: _canWrite ? 'Add arrears' : null,
        onAction: _canWrite ? () => _openEditor() : null,
      ),
    );
  }

  Widget _card(EmployeeArrears a) {
    final colors = context.colors;
    final busy = _busyId == a.id;
    final accent = _statusColor(a.status);
    final pct = a.amountCreated > 0
        ? (a.amountPaid / a.amountCreated).clamp(0.0, 1.0)
        : (a.isPaid ? 1.0 : 0.0);

    return HrmsClaySurface(
      accent: accent,
      clip: Clip.antiAlias,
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
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: _identity(a)),
                    const SizedBox(width: AppSpacing.sm),
                    _statusChip(a.status),
                  ],
                ),
                if ((a.reason ?? '').trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    a.reason!.trim(),
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                _moneyRow(a),
                const SizedBox(height: AppSpacing.md),
                _progressBar(pct, accent),
                const SizedBox(height: AppSpacing.md),
                _actions(a, busy),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _identity(EmployeeArrears a) {
    final colors = context.colors;
    final name = (a.employeeName ?? '').trim();
    final branch = (a.branchName ?? '').trim();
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
            if ((a.empCode ?? '').trim().isNotEmpty)
              EmployeeCodeChip(a.empCode, dense: true),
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

  Widget _moneyRow(EmployeeArrears a) {
    return Wrap(
      spacing: AppSpacing.md,
      runSpacing: AppSpacing.sm,
      children: [
        _metric('Outstanding', a.outstanding, AppColors.warning, strong: true),
        _metric('Total owed', a.amountCreated, AppColors.primary),
        _metric('Paid', a.amountPaid, AppColors.success),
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
          '${(pct * 100).round()}% paid',
          style: TextStyle(
            color: colors.textTertiary,
            fontSize: 11,
            fontWeight: FontWeight.w700,
          ),
        ),
      ],
    );
  }

  Widget _actions(EmployeeArrears a, bool busy) {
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
            onPressed: () => _openLogs(a),
          ),
          if (_canWrite && a.isPending) ...[
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Edit',
              icon: Icons.edit_outlined,
              variant: AppButtonVariant.secondary,
              onPressed: () => _openEditor(existing: a),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Cancel arrears',
              icon: Icons.money_off_rounded,
              variant: AppButtonVariant.tertiary,
              onPressed: () => _cancel(a),
            ),
          ],
        ],
      ],
    );
  }

  Widget _statusChip(String status) {
    return AppChip(
      label: _kArrearsStatuses[status] ?? status,
      variant: _statusVariant(status),
      icon: _statusIcon(status),
    );
  }

  static AppChipVariant _statusVariant(String status) => switch (status) {
    'pending' => AppChipVariant.warning,
    'paid' => AppChipVariant.success,
    'cancelled' => AppChipVariant.danger,
    _ => AppChipVariant.neutral,
  };

  static IconData _statusIcon(String status) => switch (status) {
    'pending' => Icons.schedule_rounded,
    'paid' => Icons.check_circle_outline_rounded,
    'cancelled' => Icons.block_rounded,
    _ => Icons.help_outline_rounded,
  };

  static Color _statusColor(String status) => switch (status) {
    'pending' => AppColors.warning,
    'paid' => AppColors.success,
    'cancelled' => AppColors.error,
    _ => AppColors.primary,
  };

  Widget _retry(String message) => AppErrorState(
    title: 'Could not load arrears',
    message: message,
    onRetry: _fetch,
  );
}

/// Record / edit side-sheet for arrears (admin-tier). On RECORD the employee +
/// amount are set (the backend seeds `outstanding = amount_created`, `status =
/// pending`); on EDIT the employee is LOCKED, and the still-unpaid amount + note
/// are editable. Pops `true` on a successful save so the list refreshes.
class _ArrearsEditor extends StatefulWidget {
  const _ArrearsEditor({this.existing});

  final EmployeeArrears? existing;

  bool get isEdit => existing != null;

  @override
  State<_ArrearsEditor> createState() => _ArrearsEditorState();
}

class _ArrearsEditorState extends State<_ArrearsEditor> {
  late final TextEditingController _amount;
  late final TextEditingController _reason;

  List<ManagedUser> _employees = const [];
  bool _loadingEmployees = false;
  String? _userId;

  bool _saving = false;
  String? _amountError;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    _amount = TextEditingController(
      text: e != null ? _trimAmount(e.amountCreated) : '',
    );
    _reason = TextEditingController(text: e?.reason ?? '');
    _userId = e?.userId;
    if (!widget.isEdit) _loadEmployees();
  }

  @override
  void dispose() {
    _amount.dispose();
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

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _amountError = null);

    if (!widget.isEdit && (_userId == null || _userId!.isEmpty)) {
      AppSnack.warning(context, 'Pick the employee these arrears are for.');
      return;
    }

    final amount = double.tryParse(_amount.text.trim());
    if (amount == null || amount <= 0) {
      setState(() => _amountError = 'Enter an arrears amount greater than ₹0.');
      return;
    }
    // On edit the new total can't drop below what's already been paid out (the
    // engine owns amount_paid; outstanding would go negative otherwise).
    final e = widget.existing;
    if (widget.isEdit && e != null && amount < e.amountPaid) {
      setState(
        () => _amountError =
            'The total can\'t be less than ₹${inr(e.amountPaid)} already paid out.',
      );
      return;
    }

    setState(() => _saving = true);
    final api = context.read<ArrearsApi>();
    final reason = _reason.text.trim();
    try {
      if (widget.isEdit) {
        await api.update(widget.existing!.id, amount: amount, reason: reason);
      } else {
        await api.create(
          userId: _userId!,
          amount: amount,
          reason: reason.isEmpty ? null : reason,
        );
      }
      if (!mounted) return;
      AppSnack.success(
        context,
        widget.isEdit ? 'Arrears updated.' : 'Arrears added.',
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
      AppSnack.error(context, 'Could not save the arrears. Please try again.');
    }
  }

  void _handleDioError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    if (code == 'invalid_body' || e.response?.statusCode == 400) {
      setState(
        () => _amountError =
            'Check the amount — it must be a positive value not below what has '
            'already been paid.',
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
    AppSnack.error(context, 'Could not save the arrears. Please try again.');
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: widget.isEdit ? 'Edit arrears' : 'Add arrears',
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
                label: widget.isEdit ? 'Save changes' : 'Add arrears',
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
      title: 'Arrears',
      subtitle: widget.isEdit
          ? 'Edit the still-owed amount or note — paid amounts are engine-owned.'
          : 'Back-pay paid out through the monthly payroll run.',
      icon: Icons.request_quote_outlined,
      children: [
        if (widget.isEdit) _lockedEmployee(e!) else _employeePicker(),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _amount,
          label: 'Arrears amount (₹) *',
          hint: 'e.g. 5000',
          icon: Icons.currency_rupee_rounded,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          helper: widget.isEdit
              ? 'Total owed. Can\'t be below what has already been paid out.'
              : 'The total back-pay owed. Outstanding starts here and is paid '
                    'out through the run.',
          onChanged: (_) {
            if (_amountError != null) setState(() => _amountError = null);
          },
        ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _reason,
          label: 'Reason / note',
          hint: 'e.g. Revised increment for Mar–May',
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

  Widget _lockedEmployee(EmployeeArrears e) {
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

/// "View logs" side-sheet — the payout ledger for one arrears
/// (`GET /v1/arrears/:id/logs`). Each row is what a payroll run actually paid out
/// at its `pay` transition (idempotency-keyed `(arrears_id, run_id)`), newest
/// first. The footer reconciles Outstanding = total owed − SUM(paid).
class _ArrearsLogsSheet extends StatefulWidget {
  const _ArrearsLogsSheet({required this.arrears});

  final EmployeeArrears arrears;

  @override
  State<_ArrearsLogsSheet> createState() => _ArrearsLogsSheetState();
}

class _ArrearsLogsSheetState extends State<_ArrearsLogsSheet> {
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
      final logs = await context.read<ArrearsApi>().logs(widget.arrears.id);
      if (!mounted) return;
      setState(() {
        _logs = logs;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the payout logs. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Payout logs',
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

    final a = widget.arrears;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _reconcileCard(a),
        const SizedBox(height: AppSpacing.lg),
        if (_logs.isEmpty)
          const EmptyState(
            title: 'No payout yet',
            message:
                'No run has paid against these arrears yet. The ledger updates '
                'when a run is marked paid.',
          )
        else ...[
          Text(
            'Paid by run',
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

  Widget _reconcileCard(EmployeeArrears a) {
    final colors = context.colors;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.lg),
      accent: AppColors.primary,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            (a.employeeName ?? 'Employee').trim().isEmpty
                ? 'Employee'
                : a.employeeName!.trim(),
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          _reconLine('Total owed', a.amountCreated),
          _reconLine('Paid so far', a.amountPaid, accent: AppColors.success),
          Divider(height: AppSpacing.lg, color: colors.softBorder),
          _reconLine(
            'Outstanding',
            a.outstanding,
            accent: AppColors.warning,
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
      decoration: BoxDecoration(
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
              color: AppColors.success.withValues(alpha: 0.12),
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
            '+₹${inr(log.amount)}',
            style: const TextStyle(
              color: AppColors.successInk,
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
