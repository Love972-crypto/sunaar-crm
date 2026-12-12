import 'dart:async';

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
import '../../models/fnf_settlement.dart';
import '../../models/managed_user.dart';
import '../../services/fnf_api.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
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

/// Full-&-Final (FnF) settlement surface (HRMS Phase-4 Build-2 Day 8 — `FnfApi` /
/// `backend/src/routes/fnf.js` / `migrate-fnf-settlements.sql`, R15).
///
/// Exit settlement as its OWN immutable draft → finalized → paid artifact (mirrors
/// a payroll run — the document an exiting employee is most likely to contest, so
/// it FREEZES at finalize and every post-finalize read renders the frozen JSONB +
/// `net_settled` STRAIGHT off the row, never a client recompute).
///
/// It nets the SIX v1 components, each an explicit labelled line:
///   dues       (+): earned salary, leave encashment, arrears
///   recoveries (−): loan recovery, notice recovery, EPF, ESI, PT
///
/// Reached from the Payroll sub-group tile (`/app/fnf`) AND per-employee from the
/// Employee 360 / offboarding (`/app/fnf?employee=<userId>`) — the optional
/// [employeeId] pre-scopes the create flow to that exiting employee.
///
/// Admin-only (the route guard + the backend both gate writes; compensation is
/// owner/admin sensitive). Reuses the shared list-page anatomy verbatim (AppShell +
/// AttendanceContent + AttendancePageHeader + FilterToolbar +
/// BrandLoadingView + EmptyState + AppChip) — no new component, no colour literal
///.
class FnfSettlementPage extends StatefulWidget {
  const FnfSettlementPage({super.key, this.employeeId});

  /// Optional exiting-employee scope when reached from the Employee 360 /
  /// offboarding deep link (`/app/fnf?employee=<userId>`); null from the Payroll
  /// tile (the full list).
  final String? employeeId;

  @override
  State<FnfSettlementPage> createState() => _FnfSettlementPageState();
}

/// Human labels for the FnF status enum (mirrors the backend
/// draft | finalized | paid). One source of truth for the chip + filter.
const Map<String, String> _kFnfStatuses = {
  'draft': 'Draft',
  'finalized': 'Finalized',
  'paid': 'Paid',
};

class _FnfSettlementPageState extends State<FnfSettlementPage> {
  List<FnfSettlement> _items = const [];
  bool _loading = true;
  String? _error;
  bool _didInit = false;

  bool _canWrite =
      false; // super_admin / admin → create / recompute / finalize / definalize / pay
  String? _busyId; // a lifecycle action in flight for this settlement id
  final Set<String> _expanded =
      <String>{}; // settlement ids whose breakup is shown

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _appliedSearch = '';
  String? _statusFilter; // null = all statuses
  DateTimeRange? _lastWorkingRange;
  // Per-column identity funnels (16-Jul-2026 owner order) — desktop headers only,
  // applied server-side. Compact widths cover the same fields via search.
  String? _fEmpCode;
  String? _fName;
  int _page = 1;
  int _total = 0;
  bool _loadingMore = false;
  int _refreshEpoch = 0;
  int _requestSequence = 0;
  static const int _pageSize = 50;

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
    // Deep-link from Employee 360 / offboarding (`/app/fnf?employee=<userId>`):
    // pre-open the create flow scoped to that exiting employee once the list loads.
    if (_canWrite && (widget.employeeId ?? '').trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openCreate(prefillUserId: widget.employeeId);
      });
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final next = _searchController.text.trim();
      if (next == _appliedSearch) return;
      if (context.useDataTable) {
        setState(() {
          _appliedSearch = next;
          _page = 1;
        });
      } else {
        _appliedSearch = next;
        _fetch();
      }
    });
  }

  String get _searchText => _appliedSearch;

  Future<void> _fetch({bool append = false}) async {
    final requestId = ++_requestSequence;
    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
      }
      _error = null;
    });
    try {
      final targetPage = append ? _page + 1 : 1;
      final result = await _querySettlements(
        page: targetPage,
        limit: _pageSize,
        status: _statusFilter,
        search: _searchText,
        empCode: _fEmpCode,
        name: _fName,
        lastWorkingRange: _lastWorkingRange,
      );
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _items = append ? [..._items, ...result.data] : result.data;
        _page = result.page;
        _total = result.total;
        _loading = false;
        _loadingMore = false;
        _refreshEpoch++;
      });
    } on DioException catch (e) {
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection and retry.'
            : 'Could not load settlements. Please try again.';
      });
    } catch (_) {
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = 'Could not load settlements. Please try again.';
      });
    }
  }

  Future<FnfPage> _querySettlements({
    required int page,
    required int limit,
    required String? status,
    required String search,
    required DateTimeRange? lastWorkingRange,
    String? empCode,
    String? name,
  }) async {
    return context.read<FnfApi>().listPaged(
      status: status,
      search: search,
      empCode: empCode,
      name: name,
      lastWorkingFrom: lastWorkingRange?.start,
      lastWorkingTo: lastWorkingRange?.end,
      page: page,
      limit: limit,
    );
  }

  void _onPickStatus(String? id) {
    if (id == _statusFilter) return;
    setState(() {
      _statusFilter = id;
      _page = 1;
    });
    if (!context.useDataTable) _fetch();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  DateTimeRange _lastWorkingPresetRange(String value) {
    final today = _today;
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
      _ => throw ArgumentError.value(value, 'value', 'Unknown date preset'),
    };
  }

  String _dateKey(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  bool _sameDateRange(DateTimeRange left, DateTimeRange right) =>
      _dateKey(left.start) == _dateKey(right.start) &&
      _dateKey(left.end) == _dateKey(right.end);

  String? get _lastWorkingFilterValue {
    final range = _lastWorkingRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameDateRange(range, _lastWorkingPresetRange(preset))) {
        return preset;
      }
    }
    return 'selected:${_dateKey(range.start)}:${_dateKey(range.end)}';
  }

  void _reloadForFilters() {
    if (!context.useDataTable) _fetch();
  }

  void _onPickLastWorkingDay(String? value) {
    if (value == null) {
      if (_lastWorkingRange == null) return;
      setState(() {
        _lastWorkingRange = null;
        _page = 1;
      });
      _reloadForFilters();
      return;
    }
    if (value == 'choose') {
      _pickLastWorkingRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _lastWorkingPresetRange(value);
    if (_lastWorkingRange != null && _sameDateRange(_lastWorkingRange!, next)) {
      return;
    }
    setState(() {
      _lastWorkingRange = next;
      _page = 1;
    });
    _reloadForFilters();
  }

  Future<void> _pickLastWorkingRange() async {
    final today = _today;
    final picked = await showBrandDateRange(
      context,
      initial: _lastWorkingRange,
      firstDate: DateTime(2000),
      lastDate: DateTime(today.year + 10, 12, 31),
      title: 'Last working day range',
    );
    if (picked == null || !mounted) return;
    if (_lastWorkingRange != null &&
        _sameDateRange(_lastWorkingRange!, picked)) {
      return;
    }
    setState(() {
      _lastWorkingRange = picked;
      _page = 1;
    });
    _reloadForFilters();
  }

  void _onEmpCodeFilter(String? value) {
    if (value == _fEmpCode) return;
    setState(() {
      _fEmpCode = value;
      _page = 1;
    });
    _reloadForFilters();
  }

  void _onNameFilter(String? value) {
    if (value == _fName) return;
    setState(() {
      _fName = value;
      _page = 1;
    });
    _reloadForFilters();
  }

  bool get _hasActiveConstraints =>
      _searchText.isNotEmpty ||
      _lastWorkingRange != null ||
      _statusFilter != null ||
      _fEmpCode != null ||
      _fName != null;

  void _clearFiltersAndSearch() {
    if (!_hasActiveConstraints) return;
    _searchController.clear();
    _searchDebounce?.cancel();
    setState(() {
      _appliedSearch = '';
      _lastWorkingRange = null;
      _statusFilter = null;
      _fEmpCode = null;
      _fName = null;
      _page = 1;
    });
    _reloadForFilters();
  }

  void _toggleExpand(String id) {
    setState(() {
      if (!_expanded.remove(id)) _expanded.add(id);
    });
  }

  // ── Create flow — a side-sheet that creates the DRAFT then immediately recomputes
  // so the admin lands on a computed settlement (the create + first compute are one
  // user action). Pre-filled from the Employee-360 deep link when present.
  Future<void> _openCreate({String? prefillUserId}) async {
    if (!_canWrite) return;
    final created = await showAppSideSheet<bool>(
      context,
      child: _FnfCreateEditor(prefillUserId: prefillUserId),
    );
    if (created == true) await _fetch();
  }

  Future<void> _recompute(FnfSettlement f) async {
    if (!_canWrite || _busyId != null) return;
    setState(() => _busyId = f.id);
    try {
      await context.read<FnfApi>().recompute(f.id);
      if (!mounted) return;
      AppSnack.success(context, 'Settlement recomputed.');
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      AppSnack.error(context, _recomputeError(e));
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not recompute. Please try again.');
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  String _recomputeError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    if (code == 'no_finalized_run_line') {
      return 'No finalized payroll run found for this employee — finalize their '
          'final monthly run first, then recompute.';
    }
    if (code == 'fnf_locked') {
      return 'This settlement is locked and cannot be recomputed.';
    }
    return 'Could not recompute. Please try again.';
  }

  Future<void> _finalize(FnfSettlement f) async {
    if (!_canWrite || _busyId != null) return;
    final who = (f.employeeName ?? 'this employee').trim();
    final result = await showAppConfirm(
      context,
      title: 'Finalize this settlement?',
      message:
          'Freezes ${who.isEmpty ? 'the' : '$who\'s'} Full & Final at '
          '₹${inr(f.netSettled)}. Once finalized the figures are locked — you can '
          'reopen it (Reopen) only while it is unpaid.',
      confirmLabel: 'Finalize',
      cancelLabel: 'Keep as draft',
      danger: true,
      icon: Icons.lock_outline_rounded,
    );
    if (!result.confirmed || !mounted) return;
    await _run(
      f,
      () => context.read<FnfApi>().finalize(f.id),
      'Settlement finalized.',
    );
  }

  Future<void> _definalize(FnfSettlement f) async {
    if (!_canWrite || _busyId != null) return;
    final who = (f.employeeName ?? 'this employee').trim();
    final result = await showAppConfirm(
      context,
      title: 'Reopen this settlement?',
      message:
          'Reopening ${who.isEmpty ? 'the' : '$who\'s'} finalized Full & Final '
          'unlocks it as a draft. The frozen dues and recoveries will be '
          'recomputed on the next Recompute — the current figures are discarded. '
          'You must re-finalize before paying.',
      confirmLabel: 'Reopen',
      cancelLabel: 'Keep finalized',
      danger: true,
      icon: Icons.lock_open_rounded,
    );
    if (!result.confirmed || !mounted) return;
    await _run(
      f,
      () => context.read<FnfApi>().definalize(f.id),
      'Settlement reopened as draft.',
    );
  }

  Future<void> _pay(FnfSettlement f) async {
    if (!_canWrite || _busyId != null) return;
    final who = (f.employeeName ?? 'this employee').trim();
    final result = await showAppConfirm(
      context,
      title: 'Pay this settlement?',
      message:
          'Paying settles ₹${inr(f.netSettled)} to '
          '${who.isEmpty ? 'this employee' : who} and ACCELERATES the full '
          'outstanding loan (the entire balance is recovered now). This is '
          'IRREVERSIBLE — a paid settlement can never be reopened.',
      confirmLabel: 'Pay settlement',
      cancelLabel: 'Not yet',
      danger: true,
      icon: Icons.payments_outlined,
    );
    if (!result.confirmed || !mounted) return;
    await _run(f, () => context.read<FnfApi>().pay(f.id), 'Settlement paid.');
  }

  // Shared lifecycle runner: sets busy, calls the action, toasts, refreshes.
  Future<void> _run(
    FnfSettlement f,
    Future<FnfSettlement> Function() action,
    String okMessage,
  ) async {
    setState(() => _busyId = f.id);
    try {
      await action();
      if (!mounted) return;
      AppSnack.success(context, okMessage);
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      AppSnack.error(
        context,
        code == 'recompute_required'
            ? 'Recompute the settlement before finalizing.'
            : 'Could not complete the action. Please try again.',
      );
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not complete the action. Please try again.',
      );
    } finally {
      if (mounted) setState(() => _busyId = null);
    }
  }

  List<FilterSpec> _filterSpecs() {
    final dateValue = _lastWorkingFilterValue;
    final range = _lastWorkingRange;
    return [
      FilterSpec(
        label: 'Last working day',
        allLabel: 'Any date',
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
              formatDateRange(range.start, range.end),
            ),
          const AppSearchableItem<String?>('choose', 'Choose date range...'),
        ],
        onChanged: _onPickLastWorkingDay,
      ),
      FilterSpec(
        label: 'Status',
        allLabel: 'All statuses',
        icon: Icons.toggle_on_outlined,
        value: _statusFilter,
        options: [
          for (final e in _kFnfStatuses.entries)
            AppSearchableItem<String?>(e.key, e.value),
        ],
        onChanged: _onPickStatus,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'fnf',
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasActiveConstraints ? _clearFiltersAndSearch : null,
              heroTag: 'fnf-filter-fab',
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
                if (_items.isEmpty)
                  _empty()
                else ...[
                  _countLine(),
                  const SizedBox(height: AppSpacing.sm),
                  for (final f in _items) ...[
                    _card(f),
                    const SizedBox(height: AppSpacing.md),
                  ],
                  if (_items.length < _total) _loadMoreButton(),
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
          AppPagedDataTable<FnfSettlement>(
            naturalHeight: true,
            pageSize: _pageSize,
            minTableWidth: 1260,
            refreshKey: (
              _refreshEpoch,
              _searchText,
              _lastWorkingFilterValue,
              _statusFilter,
              _fEmpCode,
              _fName,
            ),
            fetch: _pagedSettlements,
            columnFilters: {2: tableFilters[0], 6: tableFilters[1]},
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
              const DataColumn(label: Text('LAST WORKING DAY')),
              const DataColumn(label: Text('DUES'), numeric: true),
              const DataColumn(label: Text('RECOVERIES'), numeric: true),
              const DataColumn(label: Text('NET SETTLED'), numeric: true),
              const DataColumn(label: Text('STATUS')),
              const DataColumn(label: Text('ACTION')),
            ],
            cellsBuilder: (context, settlement, _) => [
              DataCell(Text(_tableValue(settlement.empCode))),
              DataCell(_tableText(settlement.employeeName)),
              DataCell(
                Text(
                  settlement.lastWorkingDay.isEmpty
                      ? '—'
                      : formatDate(settlement.lastWorkingDay),
                ),
              ),
              DataCell(Text('₹${inr(settlement.duesTotal)}')),
              DataCell(Text('₹${inr(settlement.recoveriesTotal)}')),
              DataCell(
                Text(
                  '₹${inr(settlement.netSettled)}',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              DataCell(
                AppChip(
                  label: _kFnfStatuses[settlement.status] ?? settlement.status,
                  variant: _statusVariant(settlement.status),
                  icon: _statusIcon(settlement.status),
                  dense: true,
                ),
              ),
              DataCell(_tableActions(settlement)),
            ],
          ),
        ],
      ),
    );
  }

  Future<PagedResult<FnfSettlement>> _pagedSettlements(
    int page,
    int limit,
  ) async {
    final result = await _querySettlements(
      page: page,
      limit: limit,
      status: _statusFilter,
      search: _searchText,
      empCode: _fEmpCode,
      name: _fName,
      lastWorkingRange: _lastWorkingRange,
    );
    return PagedResult(result.data, result.total);
  }

  Widget _tableText(String? value) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 200),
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

  Widget _tableActions(FnfSettlement settlement) {
    if (_busyId == settlement.id) {
      return const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.4),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (settlement.isComputed)
          AppButton(
            label: 'View breakup',
            icon: Icons.receipt_long_outlined,
            variant: AppButtonVariant.tertiary,
            forceIconOnly: true,
            onPressed: () => _openBreakup(settlement),
          ),
        if (_canWrite && settlement.isDraft) ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Recompute',
            icon: Icons.calculate_outlined,
            variant: AppButtonVariant.secondary,
            forceIconOnly: true,
            onPressed: () => _recompute(settlement),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Finalize',
            icon: Icons.lock_outline_rounded,
            forceIconOnly: true,
            onPressed: settlement.isComputed
                ? () => _finalize(settlement)
                : null,
          ),
        ],
        if (_canWrite && settlement.isFinalized) ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Reopen',
            icon: Icons.lock_open_rounded,
            variant: AppButtonVariant.secondary,
            forceIconOnly: true,
            onPressed: () => _definalize(settlement),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Pay',
            icon: Icons.payments_outlined,
            forceIconOnly: true,
            onPressed: () => _pay(settlement),
          ),
        ],
      ],
    );
  }

  Future<void> _openBreakup(FnfSettlement settlement) async {
    await showAppSideSheet<void>(
      context,
      child: AppSideSheetScaffold(
        title: 'Settlement breakup',
        onClose: () => Navigator.of(context).maybePop(),
        body: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            _tableText(settlement.employeeName),
            const SizedBox(height: AppSpacing.sm),
            if ((settlement.empCode ?? '').trim().isNotEmpty)
              Align(
                alignment: Alignment.centerLeft,
                child: EmployeeCodeChip(settlement.empCode),
              ),
            const SizedBox(height: AppSpacing.lg),
            _breakup(settlement),
            Divider(height: AppSpacing.xl, color: context.colors.softBorder),
            _moneyRow(
              'Net settled',
              settlement.netSettled,
              context.colors.textPrimary,
              emphasize: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _pageHeader() => const AttendancePageHeader(
    icon: Icons.exit_to_app_outlined,
    title: 'Full & Final',
  );

  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee, code...',
    filters: _filterSpecs(),
    onClearAll: _hasActiveConstraints ? _clearFiltersAndSearch : null,
    externalCompactFilterTrigger: true,
    actions: [
      if (_canWrite)
        AppButton(
          label: 'New settlement',
          icon: Icons.add_rounded,
          onPressed: () => _openCreate(),
        ),
    ],
  );

  Widget _countLine() {
    final total = _total;
    final word = total == 1 ? 'settlement' : 'settlements';
    return Text(
      _hasActiveConstraints ? '$total matching $word' : '$total $word',
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  Widget _loadMoreButton() => Align(
    alignment: Alignment.center,
    child: AppButton(
      label: 'Load 50 more',
      icon: Icons.expand_more_rounded,
      variant: AppButtonVariant.secondary,
      loading: _loadingMore,
      onPressed: _loadingMore ? null : () => _fetch(append: true),
    ),
  );

  Widget _empty({bool embedded = false}) {
    if (_hasActiveConstraints) {
      return Padding(
        padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
        child: EmptyState(
          embedded: embedded,
          title: 'No matching settlements',
          message:
              'No settlement matches the current search and filters. Clear '
              'them to see all settlements.',
          actionLabel: 'Clear filters & search',
          onAction: _clearFiltersAndSearch,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
      child: EmptyState(
        embedded: embedded,
        title: 'No settlements yet',
        message: _canWrite
            ? 'Start a Full & Final for an exiting employee to record their final '
                  'settlement.'
            : 'No settlements match the selected filters.',
        actionLabel: _canWrite ? 'New settlement' : null,
        onAction: _canWrite ? () => _openCreate() : null,
      ),
    );
  }

  Widget _card(FnfSettlement f) {
    final colors = context.colors;
    final accent = _statusColor(f.status);
    final name = (f.employeeName ?? '').trim();
    final code = (f.empCode ?? '').trim();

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
                    Expanded(
                      // Name + code chip as a Wrap (the arrears/loans twin idiom) so the
                      // code chip drops below the name on a narrow card instead of
                      // overflowing; the code renders via the shared EmployeeCodeChip (§1.2).
                      child: Wrap(
                        spacing: AppSpacing.sm,
                        runSpacing: AppSpacing.xs,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            name.isEmpty ? 'Former employee' : name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (code.isNotEmpty)
                            EmployeeCodeChip(code, dense: true),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    AppChip(
                      label: _kFnfStatuses[f.status] ?? f.status,
                      variant: _statusVariant(f.status),
                      icon: _statusIcon(f.status),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                // Expanded view → the SIX labelled lines straight off the frozen
                // dues/recoveries JSONB (the backend owns the labels). Collapsed →
                // the dues/recoveries/net summary only.
                if (_expanded.contains(f.id) && f.isComputed) ...[
                  _breakup(f),
                  const Divider(height: AppSpacing.lg),
                ] else ...[
                  _moneyRow('Dues', f.duesTotal, colors.textSecondary),
                  const SizedBox(height: 4),
                  _moneyRow(
                    'Recoveries',
                    f.recoveriesTotal,
                    colors.textSecondary,
                  ),
                  const Divider(height: AppSpacing.lg),
                ],
                _moneyRow(
                  'Net settled',
                  f.netSettled,
                  colors.textPrimary,
                  emphasize: true,
                ),
                if (f.lastWorkingDay.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Last working day: ${formatDate(f.lastWorkingDay)}',
                    style: TextStyle(
                      color: colors.textTertiary,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                _cardActions(f),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // The six labelled lines (dues +, recoveries −) rendered VERBATIM from the
  // frozen JSONB. Post-finalize this is the immutable read source (never recomputed).
  Widget _breakup(FnfSettlement f) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (f.dues.isNotEmpty) ...[
          _breakupHeading('Dues'),
          for (final l in f.dues)
            _lineRow(l.label, l.amount, AppColors.success, sign: '+'),
          const SizedBox(height: AppSpacing.xs),
          _moneyRow('Dues total', f.duesTotal, colors.textSecondary),
        ],
        if (f.recoveries.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          _breakupHeading('Recoveries'),
          for (final l in f.recoveries)
            _lineRow(l.label, l.amount, AppColors.error, sign: '−'),
          const SizedBox(height: AppSpacing.xs),
          _moneyRow(
            'Recoveries total',
            f.recoveriesTotal,
            colors.textSecondary,
          ),
        ],
      ],
    );
  }

  Widget _breakupHeading(String text) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.xs),
    child: Text(
      text,
      style: TextStyle(
        color: context.colors.textTertiary,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.3,
      ),
    ),
  );

  Widget _lineRow(
    String label,
    num amount,
    Color accent, {
    required String sign,
  }) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Expanded(
            child: Text(
              label.isEmpty ? 'Line' : label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Text(
            '$sign₹${inr(amount)}',
            style: TextStyle(
              color: accent,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  // Lifecycle affordances per status. Read-only (manager) shows only View breakup.
  Widget _cardActions(FnfSettlement f) {
    final busy = _busyId == f.id;
    final canExpand = f.isComputed;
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
          if (canExpand)
            AppButton(
              label: _expanded.contains(f.id) ? 'Hide breakup' : 'View breakup',
              icon: _expanded.contains(f.id)
                  ? Icons.expand_less_rounded
                  : Icons.expand_more_rounded,
              variant: AppButtonVariant.tertiary,
              onPressed: () => _toggleExpand(f.id),
            ),
          if (_canWrite && f.isDraft) ...[
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Recompute',
              icon: Icons.calculate_outlined,
              variant: AppButtonVariant.secondary,
              onPressed: () => _recompute(f),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Finalize',
              icon: Icons.lock_outline_rounded,
              onPressed: f.isComputed ? () => _finalize(f) : null,
            ),
          ],
          if (_canWrite && f.isFinalized) ...[
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Reopen',
              icon: Icons.lock_open_rounded,
              variant: AppButtonVariant.secondary,
              onPressed: () => _definalize(f),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Pay',
              icon: Icons.payments_outlined,
              onPressed: () => _pay(f),
            ),
          ],
        ],
      ],
    );
  }

  Widget _moneyRow(
    String label,
    num amount,
    Color labelColor, {
    bool emphasize = false,
  }) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            color: labelColor,
            fontSize: emphasize ? 14 : 13,
            fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
        Text(
          '₹${inr(amount)}',
          style: TextStyle(
            color: emphasize ? context.colors.textPrimary : labelColor,
            fontSize: emphasize ? 15 : 13,
            fontWeight: emphasize ? FontWeight.w900 : FontWeight.w700,
          ),
        ),
      ],
    );
  }

  static Color _statusColor(String status) => switch (status) {
    'paid' => AppColors.success,
    'finalized' => AppColors.primary,
    'draft' => AppColors.warning,
    _ => AppColors.primary,
  };

  static AppChipVariant _statusVariant(String status) => switch (status) {
    'paid' => AppChipVariant.success,
    'finalized' => AppChipVariant.neutral,
    'draft' => AppChipVariant.warning,
    _ => AppChipVariant.neutral,
  };

  static IconData _statusIcon(String status) => switch (status) {
    'paid' => Icons.check_circle_outline_rounded,
    'finalized' => Icons.lock_outline_rounded,
    'draft' => Icons.edit_note_rounded,
    _ => Icons.help_outline_rounded,
  };

  Widget _retry(String message) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: EmptyState(
          icon: Icons.error_outline_rounded,
          title: 'Could not load settlements',
          message: message,
          actionLabel: 'Retry',
          onAction: _fetch,
        ),
      ),
    );
  }
}

/// Create side-sheet for a new Full-&-Final (admin-tier). Picks the exiting
/// employee (pre-filled from the Employee-360 deep link), the last working day,
/// and an optional notice-period recovery, then `POST /v1/fnf` → `recompute` so
/// the admin lands on a computed draft they can review and finalize. Pops `true`
/// on success so the list refreshes.
class _FnfCreateEditor extends StatefulWidget {
  const _FnfCreateEditor({this.prefillUserId});

  final String? prefillUserId;

  @override
  State<_FnfCreateEditor> createState() => _FnfCreateEditorState();
}

class _FnfCreateEditorState extends State<_FnfCreateEditor> {
  final TextEditingController _notice = TextEditingController();

  List<ManagedUser> _employees = const [];
  bool _loadingEmployees = false;
  String? _userId;
  DateTime? _lastWorkingDay;
  bool _saving = false;
  String? _formError;

  @override
  void initState() {
    super.initState();
    _userId = (widget.prefillUserId ?? '').trim().isEmpty
        ? null
        : widget.prefillUserId;
    _loadEmployees();
  }

  @override
  void dispose() {
    _notice.dispose();
    super.dispose();
  }

  Future<void> _loadEmployees() async {
    setState(() => _loadingEmployees = true);
    try {
      // Include inactive users — an FnF is for someone leaving, so they may already
      // be deactivated. The backend still scopes by branch + tenant.
      final page = await context.read<UserApi>().list(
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

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final picked = await showBrandDatePicker(
      context,
      initial: _lastWorkingDay ?? now,
      firstDate: DateTime(now.year - 2),
      lastDate: DateTime(now.year + 1, 12, 31),
      title: 'Last working day',
    );
    if (picked != null && mounted) {
      setState(() {
        _lastWorkingDay = picked;
        _formError = null;
      });
    }
  }

  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _formError = null);
    if (_userId == null || _userId!.isEmpty) {
      setState(() => _formError = 'Pick the exiting employee.');
      return;
    }
    if (_lastWorkingDay == null) {
      setState(() => _formError = 'Pick the last working day.');
      return;
    }
    final notice = double.tryParse(_notice.text.trim());
    if (_notice.text.trim().isNotEmpty && (notice == null || notice < 0)) {
      setState(() => _formError = 'Notice recovery must be a valid amount.');
      return;
    }

    setState(() => _saving = true);
    final api = context.read<FnfApi>();
    try {
      final created = await api.create(
        userId: _userId!,
        lastWorkingDay: _ymd(_lastWorkingDay!),
        noticeRecovery: notice,
      );
      // Immediately compute so the admin reviews real figures (best-effort — if the
      // recompute fails, e.g. no finalized run line, the draft still exists to retry).
      try {
        await api.recompute(created.id, noticeRecovery: notice);
      } catch (_) {
        /* surfaced on the list; draft persists */
      }
      if (!mounted) return;
      AppSnack.success(context, 'Settlement created.', title: 'Saved');
      Navigator.of(context).pop(true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      _handleDioError(e);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(
        context,
        'Could not create the settlement. Please try again.',
      );
    }
  }

  void _handleDioError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    if (code == 'open_settlement_exists') {
      setState(
        () => _formError =
            'An open Full & Final already exists for this employee. Finish or '
            'cancel it first.',
      );
      return;
    }
    if (code == 'employee_not_found') {
      setState(() => _formError = 'That employee is not in your scope.');
      return;
    }
    if (e.type == DioExceptionType.connectionError) {
      AppSnack.error(
        context,
        'Could not reach the server. Check your connection.',
      );
      return;
    }
    AppSnack.error(
      context,
      'Could not create the settlement. Please try again.',
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'New Full & Final',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FormSection(
                title: 'Exit settlement',
                subtitle:
                    'Earned salary, leave encashment and arrears net of loan, '
                    'notice recovery and statutory dues.',
                icon: Icons.exit_to_app_outlined,
                children: [
                  _employeePicker(),
                  const SizedBox(height: AppSpacing.lg),
                  _datePickerField(),
                  const SizedBox(height: AppSpacing.lg),
                  AppTextField(
                    controller: _notice,
                    label: 'Notice-period recovery (₹)',
                    hint: 'e.g. 5000 (optional)',
                    icon: Icons.event_busy_outlined,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    inputFormatters: [
                      FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
                    ],
                    helper:
                        'Shortfall recovered for an unserved notice period. Leave '
                        'blank if none.',
                  ),
                  if (_formError != null) ...[
                    const SizedBox(height: AppSpacing.sm),
                    _inlineError(_formError!),
                  ],
                ],
              ),
              const SizedBox(height: AppSpacing.xl),
              AppButton(
                label: 'Create & compute',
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
      label: 'Exiting employee *',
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
      onChanged: (v) => setState(() {
        _userId = v;
        _formError = null;
      }),
    );
  }

  Widget _datePickerField() {
    final colors = context.colors;
    // Display in the canonical dd-MMM-yyyy (§4.7); `_ymd` stays API-payload-only.
    final label = _lastWorkingDay == null
        ? 'Pick the last working day'
        : formatDate(_lastWorkingDay);
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: _pickDate,
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.md,
        ),
        decoration: context.isHrmsClay
            ? context.hrmsClay.recessedDecoration()
            : BoxDecoration(
                color: colors.surface,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: colors.border),
              ),
        child: Row(
          children: [
            Icon(Icons.event_outlined, size: 18, color: colors.textSecondary),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    'Last working day *',
                    style: TextStyle(
                      color: colors.textTertiary,
                      fontSize: 11,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    label,
                    style: TextStyle(
                      color: _lastWorkingDay == null
                          ? colors.textSecondary
                          : colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right_rounded, color: colors.textTertiary),
          ],
        ),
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
