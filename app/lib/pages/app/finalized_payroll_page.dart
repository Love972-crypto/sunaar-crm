import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/inr_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/payroll_run.dart';
import '../../models/payroll_run_line.dart';
import '../../services/payroll_run_api.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// 'YYYY-MM-DD' (or an ISO timestamp) → 'dd-MMM-yyyy' via the canonical `formatDate`
/// (§4.7 — no hand-rolled month tables); '—' for an empty/null/unparseable value, so an
/// unpaid run's "Paid on" cell reads as a deliberate dash, never a blank.
String _fmtDate(String? raw) {
  final s = formatDate(raw);
  return s.isEmpty ? '—' : s;
}

String _payrollDayText(num value) {
  final d = value.toDouble();
  if (d == d.roundToDouble()) return d.toInt().toString();
  return d
      .toStringAsFixed(2)
      .replaceFirst(RegExp(r'0+$'), '')
      .replaceFirst(RegExp(r'\.$'), '');
}

/// The status filter for the history page — the run lifecycle states the page lists.
enum _StatusFilter { locked, finalized, paid }

/// The page title block. Carries the shared body contract's gutter on both
/// sides, the body's top pad above the title and the body's section gap below
/// it (`context.workforceHeaderPadding`).
const Key finalizedPayrollHeaderKey = ValueKey<String>(
  'finalized-payroll-header',
);

/// Everything under that title — the reopen notice and then either the exact
/// server-paged table or the compact card list. Same gutter, opening at zero
/// because the header block already spent the top pad
/// (`context.workforceBodyPadding`).
const Key finalizedPayrollBodyKey = ValueKey<String>('finalized-payroll-body');

typedef _HistoryScope = ({
  _StatusFilter status,
  DateTime? periodStartFrom,
  DateTime? periodStartTo,
  String? module,
  String? groupScope,
});

/// Finalized Payroll Details — the run-history page (HRMS Phase 3 · Day 7 · §2.7/§5.9).
///
/// Lists every LOCKED run (finalized + paid) newest-period-first with the §2.7 columns —
/// From, To, Finalized Amount, Finalized On, Paid Amount, Paid On, Payroll Module (type),
/// Payroll Group + a status chip (shared [AppChip]) and a per-row Action (open read-only /
/// definalize). It is the lifecycle ledger: process → finalize → pay → recorded.
///
/// FROZEN READS ONLY (D7.3 / L-IMMUT-1): both the list amounts (`run.totals` + the persisted
/// `finalized_at`/`paid_at`) and the opened detail (persisted line columns + the Day-4 snapshot)
/// render straight from what the backend stored at finalize — never a live recompute. Editing the
/// underlying group afterwards cannot change a number shown here.
///
/// Admin-tier. A `definalize` reopens a finalized run to draft; a PAID run is irreversible (the
/// action is disabled and the backend 409 `already_paid` is surfaced as a specific [AppSnack]).
class FinalizedPayrollPage extends StatefulWidget {
  const FinalizedPayrollPage({super.key});

  @override
  State<FinalizedPayrollPage> createState() => _FinalizedPayrollPageState();
}

class _FinalizedPayrollPageState extends State<FinalizedPayrollPage> {
  List<PayrollRun> _runs = const [];
  bool _loading = true;
  bool _error = false;
  bool _loadingMoreCards = false;
  bool _cardLoadMoreError = false;
  int _cardPage = 1;
  int _total = 0;
  int _loadGeneration = 0;
  int _refreshEpoch = 0;
  _StatusFilter _filter = _StatusFilter.locked;
  DateTimeRange? _periodStartRange;
  String? _moduleFilter;
  String? _groupScopeFilter;
  bool? _lastTableMode;
  _LockedPayrollPager? _compactLockedPager;
  _LockedPayrollPager? _desktopLockedPager;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tableMode = context.useDataTable;
    if (_lastTableMode == tableMode) return;
    _lastTableMode = tableMode;
    if (!tableMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !context.useDataTable) _load();
      });
    }
  }

  _HistoryScope get _scope => (
    status: _filter,
    periodStartFrom: _periodStartRange?.start,
    periodStartTo: _periodStartRange?.end,
    module: _moduleFilter,
    groupScope: _groupScopeFilter,
  );

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final scope = _scope;
    if (scope.status == _StatusFilter.locked) _compactLockedPager = null;
    setState(() {
      _loading = true;
      _error = false;
      _loadingMoreCards = false;
      _cardLoadMoreError = false;
    });
    try {
      final result = await _fetchScopedPage(1, 50, scope: scope, compact: true);
      if (mounted && generation == _loadGeneration && scope == _scope) {
        setState(() {
          _runs = result.items;
          _total = result.total;
          _cardPage = 1;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && generation == _loadGeneration && scope == _scope) {
        setState(() {
          _runs = const [];
          _loading = false;
          _error = true;
        });
      }
    }
  }

  Future<PagedResult<PayrollRun>> _fetchTablePage(int page, int limit) =>
      _fetchScopedPage(page, limit, scope: _scope, compact: false);

  Future<PagedResult<PayrollRun>> _fetchScopedPage(
    int page,
    int limit, {
    required _HistoryScope scope,
    required bool compact,
  }) async {
    final api = context.read<PayrollRunApi>();
    if (scope.status == _StatusFilter.locked) {
      final _LockedPayrollPager pager;
      if (compact) {
        final current = _compactLockedPager;
        pager = current != null && current.scope == scope
            ? current
            : (_compactLockedPager = _LockedPayrollPager(api, scope));
      } else {
        final current = _desktopLockedPager;
        pager = current != null && current.scope == scope
            ? current
            : (_desktopLockedPager = _LockedPayrollPager(api, scope));
      }
      return pager.fetch(page: page, limit: limit);
    }
    final response = await api.listPaged(
      status: scope.status == _StatusFilter.finalized ? 'finalized' : 'paid',
      periodStartFrom: scope.periodStartFrom,
      periodStartTo: scope.periodStartTo,
      module: scope.module,
      groupScope: scope.groupScope,
      page: page,
      limit: limit,
    );
    return PagedResult<PayrollRun>(response.data, response.total);
  }

  Future<void> _loadMoreCards() async {
    if (_loadingMoreCards || _runs.length >= _total) return;
    final generation = _loadGeneration;
    final scope = _scope;
    final nextPage = _cardPage + 1;
    setState(() {
      _loadingMoreCards = true;
      _cardLoadMoreError = false;
    });
    try {
      final result = await _fetchScopedPage(
        nextPage,
        50,
        scope: scope,
        compact: true,
      );
      if (!mounted || generation != _loadGeneration || scope != _scope) {
        return;
      }
      setState(() {
        final ids = _runs.map((run) => run.id).toSet();
        _runs = [..._runs, ...result.items.where((run) => ids.add(run.id))];
        _total = result.total;
        _cardPage = nextPage;
        _loadingMoreCards = false;
      });
    } catch (_) {
      if (!mounted || generation != _loadGeneration || scope != _scope) {
        return;
      }
      setState(() {
        _loadingMoreCards = false;
        _cardLoadMoreError = true;
      });
    }
  }

  /// Newest period first; ties broken by finalized-then-created recency so the most
  /// recently actioned run floats up within the same window.
  static int _byPeriodDesc(PayrollRun a, PayrollRun b) {
    final byEnd = b.periodEnd.compareTo(a.periodEnd);
    if (byEnd != 0) return byEnd;
    final byStart = b.periodStart.compareTo(a.periodStart);
    if (byStart != 0) return byStart;
    final byAction = (b.finalizedAt ?? b.createdAt ?? '').compareTo(
      a.finalizedAt ?? a.createdAt ?? '',
    );
    if (byAction != 0) return byAction;
    return b.id.compareTo(a.id);
  }

  Future<void> _open(PayrollRun run) async {
    final changed = await showAppSideSheet<bool>(
      context,
      child: _RunDetailSheet(runId: run.id, period: _periodLabel(run)),
    );
    // The read-only detail can host a definalize (a finalized run) — refresh if it acted.
    if (changed == true && mounted) _refreshHistory();
  }

  Future<void> _definalize(PayrollRun run) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        title: const Text('Reopen this run?'),
        content: Text(
          'Definalizing ${_periodLabel(run)} unlocks the period back to a draft so it can be '
          'recomputed. The frozen finalized numbers are discarded once you recompute.',
        ),
        actions: [
          AppButton(
            label: 'Keep finalized',
            variant: AppButtonVariant.tertiary,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          AppButton(
            label: 'Definalize',
            variant: AppButtonVariant.danger,
            keepLabelOnMobile: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final api = context.read<PayrollRunApi>();
    final loader = context.read<LoadingController>();
    try {
      await loader.run(() => api.definalize(run.id));
      if (!mounted) return;
      AppSnack.success(context, 'The run is back to draft.', title: 'Reopened');
      _refreshHistory();
    } on DioException catch (e) {
      if (!mounted) return;
      _surfaceRunError(e, fallback: 'Could not definalize this run.');
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not definalize this run.');
    }
  }

  /// Map the locked 409 codes to a specific message instead of a generic error (Day-7 acceptance:
  /// "409s surface as specific AppSnack, never generic").
  void _surfaceRunError(DioException e, {required String fallback}) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'already_paid':
        AppSnack.warning(
          context,
          'This run is already paid — a paid run cannot be reopened.',
        );
      case 'not_finalized':
        AppSnack.warning(context, 'This run is not finalized yet.');
      case 'run_locked':
        AppSnack.warning(context, 'This run is locked and cannot be changed.');
      default:
        AppSnack.error(context, fallback);
    }
  }

  String _periodLabel(PayrollRun run) =>
      '${_fmtDate(run.periodStart)} → ${_fmtDate(run.periodEnd)}';

  void _resetPagingState() {
    _loadGeneration++;
    _compactLockedPager = null;
    _desktopLockedPager = null;
    _runs = const [];
    _total = 0;
    _cardPage = 1;
    _loadingMoreCards = false;
    _cardLoadMoreError = false;
    _error = false;
  }

  void _reloadCompactIfNeeded() {
    if (!context.useDataTable) _load();
  }

  void _refreshHistory() {
    setState(() {
      _resetPagingState();
      _refreshEpoch++;
    });
    _reloadCompactIfNeeded();
  }

  void _applyStatusFilter(String? value) {
    final next = switch (value) {
      'finalized' => _StatusFilter.finalized,
      'paid' => _StatusFilter.paid,
      _ => _StatusFilter.locked,
    };
    if (next == _filter) return;
    setState(() {
      _filter = next;
      _resetPagingState();
    });
    _reloadCompactIfNeeded();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  DateTimeRange _periodStartPreset(String value) {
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

  bool _sameRange(DateTimeRange left, DateTimeRange right) =>
      _dateKey(left.start) == _dateKey(right.start) &&
      _dateKey(left.end) == _dateKey(right.end);

  String? get _periodStartFilterValue {
    final range = _periodStartRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameRange(range, _periodStartPreset(preset))) return preset;
    }
    return 'selected:${_dateKey(range.start)}:${_dateKey(range.end)}';
  }

  void _applyPeriodStartFilter(String? value) {
    if (value == null) {
      if (_periodStartRange == null) return;
      setState(() {
        _periodStartRange = null;
        _resetPagingState();
      });
      _reloadCompactIfNeeded();
      return;
    }
    if (value == 'choose') {
      _pickPeriodStartRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _periodStartPreset(value);
    if (_periodStartRange != null && _sameRange(_periodStartRange!, next)) {
      return;
    }
    setState(() {
      _periodStartRange = next;
      _resetPagingState();
    });
    _reloadCompactIfNeeded();
  }

  Future<void> _pickPeriodStartRange() async {
    final picked = await showBrandDateRange(
      context,
      initial: _periodStartRange,
      firstDate: DateTime(2000),
      lastDate: _today,
      title: 'Payroll period start range',
    );
    if (picked == null || !mounted) return;
    if (_periodStartRange != null && _sameRange(_periodStartRange!, picked)) {
      return;
    }
    setState(() {
      _periodStartRange = picked;
      _resetPagingState();
    });
    _reloadCompactIfNeeded();
  }

  void _applyModuleFilter(String? value) {
    if (value == _moduleFilter) return;
    setState(() {
      _moduleFilter = value;
      _resetPagingState();
    });
    _reloadCompactIfNeeded();
  }

  void _applyGroupScopeFilter(String? value) {
    if (value == _groupScopeFilter) return;
    setState(() {
      _groupScopeFilter = value;
      _resetPagingState();
    });
    _reloadCompactIfNeeded();
  }

  bool get _hasActiveFilters =>
      _periodStartRange != null ||
      _moduleFilter != null ||
      _groupScopeFilter != null ||
      _filter != _StatusFilter.locked;

  void _clearFilters() {
    if (!_hasActiveFilters) return;
    setState(() {
      _periodStartRange = null;
      _moduleFilter = null;
      _groupScopeFilter = null;
      _filter = _StatusFilter.locked;
      _resetPagingState();
    });
    _reloadCompactIfNeeded();
  }

  List<FilterSpec> get _filterSpecs {
    final dateValue = _periodStartFilterValue;
    final dateRange = _periodStartRange;
    return [
      FilterSpec(
        label: 'From',
        allLabel: 'Any period start',
        value: dateValue,
        icon: Icons.date_range_outlined,
        options: [
          const AppSearchableItem<String?>('today', 'Today'),
          const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
          const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
          const AppSearchableItem<String?>('this_month', 'This month'),
          if (dateRange != null && dateValue?.startsWith('selected:') == true)
            AppSearchableItem<String?>(
              dateValue,
              formatDateRange(dateRange.start, dateRange.end),
            ),
          const AppSearchableItem<String?>('choose', 'Choose date range...'),
        ],
        onChanged: _applyPeriodStartFilter,
      ),
      FilterSpec(
        label: 'Payroll module',
        allLabel: 'All payroll modules',
        value: _moduleFilter,
        icon: Icons.payments_outlined,
        options: [
          for (final module in kPayrollRunModuleLabels)
            AppSearchableItem<String?>(module, module),
        ],
        onChanged: _applyModuleFilter,
      ),
      FilterSpec(
        label: 'Payroll group',
        allLabel: 'All payroll scopes',
        value: _groupScopeFilter,
        icon: Icons.workspaces_outline,
        options: [
          for (final entry in kPayrollRunGroupScopeLabels.entries)
            AppSearchableItem<String?>(entry.key, entry.value),
        ],
        onChanged: _applyGroupScopeFilter,
      ),
      FilterSpec(
        label: 'Status',
        allLabel: 'Finalized & paid',
        value: switch (_filter) {
          _StatusFilter.locked => null,
          _StatusFilter.finalized => 'finalized',
          _StatusFilter.paid => 'paid',
        },
        icon: Icons.lock_outline_rounded,
        options: const [
          AppSearchableItem<String?>('finalized', 'Finalized'),
          AppSearchableItem<String?>('paid', 'Paid'),
        ],
        onChanged: _applyStatusFilter,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'finalized-payroll',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs,
              onClearAll: _hasActiveFilters ? _clearFilters : null,
              heroTag: 'finalized-payroll-filters',
            )
          : null,
      child: _body(),
    );
  }

  /// W6 — Money › Payroll history on the shared body contract (`D-401`).
  ///
  /// The title block and everything under it now share ONE page-level gutter,
  /// banded by `anvBandFor` (320-599 / 600-1023 / 1024+). Before this the header
  /// sat inside [AttendanceContent]'s own 16/24 inset — banded on `Responsive`'s
  /// 900 edge, so a 700px window got a phone's 16 and a 1000px window a
  /// desktop's 24 — while the table, a sibling OUTSIDE that frame, got no side
  /// inset at all. Column titles and the page title therefore started at
  /// different x on every band.
  ///
  /// The scroll view keeps only its tail; the top pad lives on the header block
  /// and the bottom pad on the body block.
  Widget _body() {
    final tableMode = context.useDataTable;
    return ListView(
      padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
      children: [
        AttendanceContent(
          // The shared frame's own inset is the scheme the contract replaced,
          // so it is switched off and spent in the two keyed blocks below —
          // otherwise the page is inset twice and the declared padding is not
          // the gutter the user sees.
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: finalizedPayrollHeaderKey,
                padding: context.workforceHeaderPadding,
                child: const AttendancePageHeader(
                  icon: Icons.inventory_2_outlined,
                  title: 'Payroll history',
                ),
              ),
              Padding(
                key: finalizedPayrollBodyKey,
                padding: context.workforceBodyPadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // Approved W6 banner. Reopening is offered on this screen,
                    // so what it recomputes from — and the one run state that
                    // refuses it — belong here rather than in the failure snack.
                    const AppInlineNotice(
                      title:
                          'Reopening puts a run back to draft. Everything recalculates '
                          'from the attendance and policy as they stand now, not as they '
                          'stood when it was finalized.',
                      message:
                          'A run that has been marked paid cannot be reopened. That step '
                          'is the point of no return.',
                      tone: AppInlineNoticeTone.warning,
                    ),
                    SizedBox(height: context.workforceGap),
                    if (tableMode)
                      _table()
                    else if (_loading)
                      const Padding(
                        padding: EdgeInsets.only(top: AppSpacing.xxl),
                        child: BrandLoadingView(),
                      )
                    else if (_error)
                      EmptyState(
                        icon: Icons.cloud_off_outlined,
                        title: 'Could not load runs',
                        message: 'Check your connection and try again.',
                        actionLabel: 'Retry',
                        onAction: _load,
                      )
                    else if (_runs.isEmpty)
                      _emptyState()
                    else
                      _cards(),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _emptyState({bool embedded = false}) => EmptyState(
    embedded: embedded,
    title: _hasActiveFilters
        ? 'No matching runs'
        : 'No finalized payroll runs yet',
    message: _hasActiveFilters
        ? 'No finalized or paid run matches the selected filters.'
        : 'Finalize a payroll run and it will appear in this history.',
    actionLabel: _hasActiveFilters ? 'Clear filters' : null,
    onAction: _hasActiveFilters ? _clearFilters : null,
  );

  // ── Large screen: exact server-paged table with attached controls/footer. ──
  Widget _table() {
    final tableFilters = _filterSpecs;
    return AppPagedDataTable<PayrollRun>(
      fetch: _fetchTablePage,
      refreshKey: (
        _refreshEpoch,
        _filter,
        _periodStartFilterValue,
        _moduleFilter,
        _groupScopeFilter,
      ),
      pageSize: 50,
      minTableWidth: 1280,
      naturalHeight: true,
      columnFilters: {
        0: tableFilters[0],
        6: tableFilters[1],
        7: tableFilters[2],
        8: tableFilters[3],
      },
      loadErrorMessage: 'Could not load payroll history. Please retry.',
      emptyBuilder: (_) => _emptyState(embedded: true),
      columns: const [
        DataColumn(label: Text('From')),
        DataColumn(label: Text('To')),
        DataColumn(label: Text('Finalized amount'), numeric: true),
        DataColumn(label: Text('Finalized on')),
        DataColumn(label: Text('Paid amount'), numeric: true),
        DataColumn(label: Text('Paid on')),
        DataColumn(label: Text('Payroll module')),
        DataColumn(label: Text('Payroll group')),
        DataColumn(label: Text('Status')),
        DataColumn(label: Text('Action')),
      ],
      cellsBuilder: (context, run, _) => _tableCells(run),
    );
  }

  List<DataCell> _tableCells(PayrollRun run) {
    final colors = context.colors;
    Text value(String text, {bool strong = false, bool muted = false}) => Text(
      text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: muted ? colors.textSecondary : colors.textPrimary,
        fontSize: 13,
        fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
      ),
    );
    return [
      DataCell(value(_fmtDate(run.periodStart))),
      DataCell(value(_fmtDate(run.periodEnd))),
      DataCell(value('₹${inr(run.totals.netPayable)}', strong: true)),
      DataCell(value(_fmtDate(run.finalizedAt), muted: true)),
      DataCell(
        value(
          run.isPaid ? '₹${inr(run.totals.netPayable)}' : '—',
          strong: run.isPaid,
        ),
      ),
      DataCell(value(_fmtDate(run.paidAt), muted: true)),
      DataCell(value(_typeLabel(run))),
      DataCell(value(_groupLabel(run), muted: true)),
      DataCell(_statusChip(run)),
      DataCell(_rowActions(run, compact: true)),
    ];
  }

  // ── Compact: one card per run, each field on its own label/value row (§3.6 — never a table
  // on small screens, and never slash-combined values). ──
  Widget _cards() {
    final hasMore = _runs.length < _total;
    return Column(
      children: [
        for (final r in _runs) _runCard(r),
        if (hasMore || _cardLoadMoreError)
          Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: AppButton(
              label: _cardLoadMoreError ? 'Retry next 50' : 'Load next 50',
              icon: _cardLoadMoreError
                  ? Icons.refresh_rounded
                  : Icons.expand_more_rounded,
              variant: AppButtonVariant.secondary,
              loading: _loadingMoreCards,
              keepLabelOnMobile: true,
              onPressed: _loadingMoreCards ? null : _loadMoreCards,
            ),
          ),
      ],
    );
  }

  Widget _runCard(PayrollRun run) {
    final colors = context.colors;
    return HrmsClaySurface(
      margin: const EdgeInsets.only(bottom: AppSpacing.md),
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _periodLabel(run),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              _statusChip(run),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          _kv(
            'Finalized amount',
            '₹${inr(run.totals.netPayable)}',
            strong: true,
          ),
          _kv('Finalized on', _fmtDate(run.finalizedAt)),
          _kv(
            'Paid amount',
            run.isPaid ? '₹${inr(run.totals.netPayable)}' : '—',
            strong: run.isPaid,
          ),
          _kv('Paid on', _fmtDate(run.paidAt)),
          _kv('Payroll module', _typeLabel(run)),
          _kv('Payroll group', _groupLabel(run)),
          const SizedBox(height: AppSpacing.md),
          Align(alignment: Alignment.centerLeft, child: _rowActions(run)),
        ],
      ),
    );
  }

  Widget _kv(String label, String value, {bool strong = false}) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 130,
            child: Text(
              label,
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: strong ? FontWeight.w700 : FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Row actions. In a dense table cell ([compact]) they render as tooltipped icon buttons so the
  /// narrow Action column never overflows; on a card they keep labelled [AppButton]s. Definalize
  /// only applies to a finalized (not yet paid) run — a paid run is irreversible, so the action is
  /// HIDDEN there (§1.1 "no dead action") rather than offered-then-409'd.
  Widget _rowActions(PayrollRun run, {bool compact = false}) {
    if (compact) {
      final colors = context.colors;
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          IconButton(
            tooltip: 'Open (read-only)',
            visualDensity: VisualDensity.compact,
            onPressed: () => _open(run),
            icon: Icon(
              Icons.open_in_new_rounded,
              size: 18,
              color: colors.textSecondary,
            ),
          ),
          if (run.isFinalized)
            IconButton(
              tooltip: 'Definalize',
              visualDensity: VisualDensity.compact,
              onPressed: () => _definalize(run),
              icon: Icon(
                Icons.lock_open_rounded,
                size: 18,
                color: colors.textSecondary,
              ),
            ),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppButton(
          label: 'Open',
          icon: Icons.open_in_new_rounded,
          variant: AppButtonVariant.secondary,
          onPressed: () => _open(run),
        ),
        if (run.isFinalized) ...[
          const SizedBox(width: AppSpacing.sm),
          AppButton(
            label: 'Definalize',
            icon: Icons.lock_open_rounded,
            variant: AppButtonVariant.tertiary,
            onPressed: () => _definalize(run),
          ),
        ],
      ],
    );
  }

  /// The lifecycle status pill — shared [AppChip] paired with a lock icon so a finalized/paid
  /// run never reads by colour alone (D7.1 / §5.4). A paid run is the terminal success state.
  Widget _statusChip(PayrollRun run) {
    final (
      AppChipVariant variant,
      IconData icon,
      String label,
    ) = switch (run.status) {
      'paid' => (AppChipVariant.success, Icons.payments_outlined, 'Paid'),
      'finalized' => (
        AppChipVariant.warning,
        Icons.lock_outline_rounded,
        'Finalized',
      ),
      'draft' => (AppChipVariant.neutral, Icons.edit_outlined, 'Draft'),
      _ => (AppChipVariant.neutral, Icons.info_outline_rounded, run.status),
    };
    return AppChip(label: label, variant: variant, icon: icon);
  }

  String _typeLabel(PayrollRun run) => payrollRunModuleLabel(run);

  String _groupLabel(PayrollRun run) => payrollRunGroupScopeLabel(run);
}

/// The backend accepts one lifecycle status per exact-total request. "Locked"
/// is the ordered union of two disjoint exact streams (finalized + paid), so it
/// cannot reuse either stream's footer. This pager incrementally materializes
/// enough of both streams to produce the requested global 50-row window while
/// reporting the honest sum of their server totals.
class _LockedPayrollPager {
  _LockedPayrollPager(PayrollRunApi api, this.scope)
    : _finalized = _PayrollRunBucket(api, 'finalized', scope),
      _paid = _PayrollRunBucket(api, 'paid', scope);

  final _HistoryScope scope;
  final _PayrollRunBucket _finalized;
  final _PayrollRunBucket _paid;

  Future<PagedResult<PayrollRun>> fetch({
    required int page,
    required int limit,
  }) async {
    final required = page * limit;
    await Future.wait([
      _finalized.ensureLoaded(required, limit),
      _paid.ensureLoaded(required, limit),
    ]);
    final total = (_finalized.total ?? 0) + (_paid.total ?? 0);
    final merged = [..._finalized.items, ..._paid.items]
      ..sort(_FinalizedPayrollPageState._byPeriodDesc);
    final start = (page - 1) * limit;
    if (start >= merged.length) {
      return PagedResult<PayrollRun>(const [], total);
    }
    final end = start + limit < merged.length ? start + limit : merged.length;
    return PagedResult<PayrollRun>(merged.sublist(start, end), total);
  }
}

class _PayrollRunBucket {
  _PayrollRunBucket(this.api, this.status, this.scope);

  final PayrollRunApi api;
  final String status;
  final _HistoryScope scope;
  final List<PayrollRun> items = [];
  int? total;
  int _nextPage = 1;
  int? _pageSize;
  Future<void>? _pending;

  Future<void> ensureLoaded(int required, int pageSize) async {
    while (_pending != null) {
      await _pending;
    }
    final work = _ensureLoaded(required, pageSize);
    _pending = work;
    try {
      await work;
    } finally {
      if (identical(_pending, work)) _pending = null;
    }
  }

  Future<void> _ensureLoaded(int required, int pageSize) async {
    if (_pageSize != null && _pageSize != pageSize) {
      items.clear();
      total = null;
      _nextPage = 1;
    }
    _pageSize = pageSize;
    while (total == null ||
        (items.length < required && items.length < total!)) {
      final response = await api.listPaged(
        status: status,
        periodStartFrom: scope.periodStartFrom,
        periodStartTo: scope.periodStartTo,
        module: scope.module,
        groupScope: scope.groupScope,
        page: _nextPage,
        limit: pageSize,
      );
      total = response.total;
      final ids = items.map((run) => run.id).toSet();
      items.addAll(response.data.where((run) => ids.add(run.id)));
      _nextPage += 1;
      if (response.data.isEmpty) break;
    }
  }
}

/// A read-only run detail side-sheet opened from a history row. FROZEN read (D7.3): it fetches the run
/// + lines via `GET /:id` (persisted columns + Day-4 snapshot only) and renders them — there is no
/// recompute and no edit affordance. A finalized run keeps a Definalize action (returns `true` so
/// the list refreshes); a paid run is terminal.
class _RunDetailSheet extends StatefulWidget {
  const _RunDetailSheet({required this.runId, required this.period});

  final String runId;
  final String period;

  @override
  State<_RunDetailSheet> createState() => _RunDetailSheetState();
}

class _RunDetailSheetState extends State<_RunDetailSheet> {
  PayrollRunDetail? _detail;
  bool _loading = true;
  bool _error = false;
  bool _busyDownload = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = false;
    });
    try {
      final d = await context.read<PayrollRunApi>().get(widget.runId);
      if (mounted) {
        setState(() {
          _detail = d;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = true;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Run detail (read-only)',
      onClose: () => Navigator.pop(context),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _metadataBand(),
          Expanded(child: _content()),
        ],
      ),
    );
  }

  Widget _metadataBand() {
    final colors = context.colors;
    final run = _detail?.run;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: colors.border)),
      ),
      child: Row(
        children: [
          Icon(
            Icons.date_range_outlined,
            size: 18,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              widget.period,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          if (run != null) ...[
            const SizedBox(width: AppSpacing.sm),
            _statusChip(run),
          ],
        ],
      ),
    );
  }

  Widget _content() {
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.xxl),
        child: BrandLoadingView(),
      );
    }
    if (_error || _detail == null) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Could not load this run',
          message: 'Check your connection and try again.',
          actionLabel: 'Retry',
          onAction: _load,
          embedded: true,
        ),
      );
    }
    final detail = _detail!;
    final run = detail.run;
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        _lockBanner(run),
        const SizedBox(height: AppSpacing.lg),
        _summaryRow(run),
        const SizedBox(height: AppSpacing.lg),
        Text(
          'Employee lines (${detail.lines.length})',
          style: TextStyle(
            color: context.colors.textSecondary,
            fontWeight: FontWeight.w700,
            fontSize: 12.5,
            letterSpacing: 0.3,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (detail.lines.isEmpty)
          const EmptyState(
            title: 'No lines',
            message: 'This run has no employee lines.',
            embedded: true,
          )
        else
          for (final line in detail.lines) _lineCard(line),
        const SizedBox(height: AppSpacing.lg),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            AppButton(
              label: _busyDownload ? 'Preparing…' : 'Download',
              icon: Icons.download_rounded,
              variant: AppButtonVariant.secondary,
              loading: _busyDownload,
              forceIconOnly: context.isCompact,
              onPressed: _busyDownload ? null : _downloadPayoutCsv,
            ),
            if (run.isFinalized)
              AppButton(
                label: 'Definalize',
                icon: Icons.lock_open_rounded,
                variant: AppButtonVariant.tertiary,
                onPressed: _definalize,
              ),
          ],
        ),
      ],
    );
  }

  /// "Finalized by … on …" (+ "Paid by … on …") attribution banner from the stored
  /// finalized_by/at + paid_by/at (D7.2). Renders frozen values — no recompute.
  Widget _lockBanner(PayrollRun run) {
    final colors = context.colors;
    final lines = <String>[
      if ((run.finalizedAt ?? '').isNotEmpty)
        'Finalized${run.finalizedBy != null ? ' by ${_short(run.finalizedBy!)}' : ''} on ${_fmtDate(run.finalizedAt)}',
      if (run.isPaid && (run.paidAt ?? '').isNotEmpty)
        'Paid${run.paidBy != null ? ' by ${_short(run.paidBy!)}' : ''} on ${_fmtDate(run.paidAt)}',
    ];
    if (lines.isEmpty) {
      lines.add('This period is locked — numbers are frozen.');
    }
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration()
          : BoxDecoration(
              color: colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.lock_outline_rounded,
            size: 16,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final l in lines)
                  Text(
                    l,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      height: 1.4,
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _summaryRow(PayrollRun run) {
    final colors = context.colors;
    Widget stat(String label, String value) => Expanded(
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.surfaceElevated,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: colors.softBorder),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              label,
              style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
            ),
            const SizedBox(height: 2),
            Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w800,
                fontSize: 15,
              ),
            ),
          ],
        ),
      ),
    );
    return Row(
      children: [
        stat('Employees', '${run.totals.employeeCount}'),
        const SizedBox(width: AppSpacing.sm),
        stat('Net payable', '₹${inr(run.totals.netPayable)}'),
      ],
    );
  }

  /// One frozen employee line — earnings + deductions ending in Net Payable, every value off the
  /// persisted line columns (never a recompute). Exact grouped `inr()` (this is a detail surface).
  Widget _lineCard(PayrollRunLine line) {
    final colors = context.colors;
    return Container(
      margin: const EdgeInsets.only(bottom: AppSpacing.sm),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  _lineName(line),
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
              ),
              Text(
                '₹${inr(line.netPayable)}',
                style: TextStyle(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w800,
                  fontSize: 14,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'Paid ${_payrollDayText(line.paidDays)} · Unpaid ${_payrollDayText(line.unpaidDays)} · Gross earnings ₹${inr(line.grossEarnings)} · '
            'Deductions ₹${inr(line.totalDeductions)}',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }

  String _lineName(PayrollRunLine line) {
    final n = (line.snapshot['employee'] is Map)
        ? (line.snapshot['employee'] as Map)['name']?.toString()
        : null;
    if (n != null && n.trim().isNotEmpty) return n;
    return line.userId ?? 'Employee';
  }

  // ── payout CSV download ────────────────────────────────────────────────
  Future<void> _downloadPayoutCsv() async {
    if (_busyDownload) return;
    // Capture the api reference before the await so no BuildContext is used across it.
    final api = context.read<PayrollRunApi>();
    setState(() => _busyDownload = true);
    try {
      final bytes = await api.payoutCsv(widget.runId);
      await saveBytes(
        name: 'payout-${widget.runId}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (!mounted) return;
      AppSnack.success(context, 'Downloaded the payout sheet.');
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not download the payout sheet. Please try again.',
      );
    } finally {
      if (mounted) setState(() => _busyDownload = false);
    }
  }

  Future<void> _definalize() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        title: const Text('Reopen this run?'),
        content: const Text(
          'Definalizing unlocks the period back to a draft. The frozen finalized numbers are '
          'discarded once you recompute.',
        ),
        actions: [
          AppButton(
            label: 'Keep finalized',
            variant: AppButtonVariant.tertiary,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          AppButton(
            label: 'Definalize',
            variant: AppButtonVariant.danger,
            keepLabelOnMobile: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    final api = context.read<PayrollRunApi>();
    final loader = context.read<LoadingController>();
    final navigator = Navigator.of(context);
    try {
      await loader.run(() => api.definalize(widget.runId));
      if (!mounted) return;
      AppSnack.success(context, 'The run is back to draft.', title: 'Reopened');
      navigator.pop(true); // tell the list to refresh
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      if (code == 'already_paid') {
        AppSnack.warning(
          context,
          'This run is already paid — a paid run cannot be reopened.',
        );
      } else if (code == 'not_finalized') {
        AppSnack.warning(context, 'This run is not finalized yet.');
      } else {
        AppSnack.error(context, 'Could not definalize this run.');
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not definalize this run.');
    }
  }

  Widget _statusChip(PayrollRun run) {
    final (
      AppChipVariant variant,
      IconData icon,
      String label,
    ) = switch (run.status) {
      'paid' => (AppChipVariant.success, Icons.payments_outlined, 'Paid'),
      'finalized' => (
        AppChipVariant.warning,
        Icons.lock_outline_rounded,
        'Finalized',
      ),
      'draft' => (AppChipVariant.neutral, Icons.edit_outlined, 'Draft'),
      _ => (AppChipVariant.neutral, Icons.info_outline_rounded, run.status),
    };
    return AppChip(label: label, variant: variant, icon: icon);
  }

  String _short(String id) => id.length > 8 ? id.substring(0, 8) : id;
}
