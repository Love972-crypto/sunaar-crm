import 'dart:async';

import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/correction_status_style.dart';
import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/correction.dart';
import '../../services/attendance_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_table_header_text_filter.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page header band and the list/table body below it — keyed so the banded
/// W4 workforce gutter (`D-401`) is assertable from a widget test.
const Key pendingCorrectionsQueueHeaderKey = ValueKey<String>(
  'pending-corrections-queue-header',
);
const Key pendingCorrectionsQueueBodyKey = ValueKey<String>(
  'pending-corrections-queue-body',
);

/// Branch + company correction queue.
///
/// Day 3 (Phase 4 / B3): the queue is now SERVER-paginated (50/page via [PagedListView]) — no
/// more "fetch 500 + client-filter". Each tab drives ONE server `status`:
///   • Pending          → `pending`         (branch tier — approve forwards to company)
///   • Awaiting company  → `branch_approved` (company tier — approve APPLIES the fix)
///   • Decided           → terminal rows, read-only, exact server total
/// Changing tab / search / branch / date-range resets to page 1 (the [PagedListView.refreshKey]);
/// after a mutation the SAME filter is preserved (we just refresh the controller).
///
/// Day 4 (B1·B2): select-all = "all on THIS page". The bulk button is tier-scoped —
/// **Branch-approve N** on Pending (forwards), **Apply N** on Awaiting (irreversible); bulk
/// reject requires a single batch note via [showAppConfirm]; selection never spans tiers; a
/// result summary ("6 forwarded, 1 already decided") is shown after a bulk run. Bulk is disabled
/// on Decided.
///
/// Day 5 (B5·B7): each card shows the reason CATEGORY chip + the free-text note beneath, plus an
/// amber pattern-flag (">N corrections this week", the server rolling-7d count).
class PendingCorrectionsQueuePage extends StatefulWidget {
  const PendingCorrectionsQueuePage({super.key});

  @override
  State<PendingCorrectionsQueuePage> createState() =>
      _PendingCorrectionsQueuePageState();
}

class _PendingCorrectionsQueuePageState
    extends State<PendingCorrectionsQueuePage> {
  bool _didInit = false;
  int _tab = 0; // 0 pending · 1 awaiting company · 2 decided
  bool _exporting = false;
  bool _bulkBusy = false;
  late DateTime _fromDate;
  late DateTime _toDate;
  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _search = '';
  CorrectionQueueFilterOptions _filterOptions =
      CorrectionQueueFilterOptions.empty;
  String? _selectedBranchId;
  String? _selectedDepartmentId;
  String? _selectedDesignationId;
  String? _selectedReasonCategory;
  String? _doneStatus;
  // Per-column identity funnels (16-Jul-2026 owner order) — desktop headers only,
  // applied server-side. Compact widths cover the same fields via search.
  String? _fEmpCode;
  String? _fName;

  bool _isAdmin = false; // super_admin / admin → may act at the company tier

  // The selection for the ACTIVE tab — "all on this page" semantics. Reset whenever the page
  // resets (tab/filter change) so a selection can never span tiers.
  final Set<String> _selected = {};
  // The ids currently rendered on the loaded page(s) of the active tab — the universe a
  // "select all" can pick + the set we prune the selection against after a (re)load.
  List<Correction> _pageItems = const [];

  // Per-tab server totals for the chip counts.
  int _pendingCount = 0;
  int _awaitingCount = 0;
  int _decidedCount = 0;
  int _countRequestSequence = 0;
  int _filterOptionsRequestSequence = 0;
  int _compactItemsRequestSequence = 0;
  int _tableItemsRequestSequence = 0;

  final PagedListController _listController = PagedListController();

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _fromDate = DateTime(now.year, now.month);
    _toDate = DateTime(now.year, now.month, now.day);
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _loadFilterOptions();
    _refreshCounts();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    _listController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      final value = _searchController.text.trim();
      if (value == _search) return;
      _applyConstraint(() => _search = value);
    });
  }

  // ── tab ↔ server status ─────────────────────────────────────────────────────────
  // Pending → 'pending'; Awaiting → 'branch_approved'. Decided uses the
  // server's terminal status group so its rows and COUNT stay identical.
  String? get _activeStatus =>
      _tab == 0 ? 'pending' : (_tab == 1 ? 'branch_approved' : null);

  bool get _isDecidedTab => _tab == 2;

  String? get _requestedStatus => _isDecidedTab ? _doneStatus : _activeStatus;

  bool get _terminalOnly => _isDecidedTab && _doneStatus == null;

  // The refreshKey: any change here jumps the PagedListView back to page 1.
  String get _refreshKey =>
      '$_tab|$_search|${_selectedBranchId ?? ''}|'
      '${_selectedDepartmentId ?? ''}|${_selectedDesignationId ?? ''}|'
      '${_selectedReasonCategory ?? ''}|${_isDecidedTab ? _doneStatus ?? '' : ''}|'
      '${_fEmpCode ?? ''}|${_fName ?? ''}|'
      '${_ymd(_fromDate)}|${_ymd(_toDate)}';

  String get _filterOptionsScopeKey =>
      '$_tab|${_ymd(_fromDate)}|${_ymd(_toDate)}';

  Future<void> _loadFilterOptions() async {
    final requestId = ++_filterOptionsRequestSequence;
    final requestedScope = _filterOptionsScopeKey;
    try {
      final options = await context
          .read<AttendanceApi>()
          .correctionQueueFilterOptions(
            status: _activeStatus,
            terminalOnly: _isDecidedTab,
            from: _ymd(_fromDate),
            to: _ymd(_toDate),
          );
      if (!mounted ||
          requestId != _filterOptionsRequestSequence ||
          requestedScope != _filterOptionsScopeKey) {
        return;
      }
      setState(() => _filterOptions = options);
    } catch (_) {
      // Catalog loading is a filter convenience; the scoped queue still loads.
    }
  }

  void _applyConstraint(VoidCallback update, {bool reloadOptions = false}) {
    _compactItemsRequestSequence += 1;
    _tableItemsRequestSequence += 1;
    setState(() {
      update();
      _selected.clear();
      _pageItems = const [];
    });
    _refreshCounts();
    if (reloadOptions) unawaited(_loadFilterOptions());
  }

  DateTimeRange get _defaultDateRange {
    final now = DateTime.now();
    return DateTimeRange(
      start: DateTime(now.year, now.month),
      end: DateTime(now.year, now.month, now.day),
    );
  }

  bool get _usesDefaultDateRange {
    final range = _defaultDateRange;
    return _ymd(_fromDate) == _ymd(range.start) &&
        _ymd(_toDate) == _ymd(range.end);
  }

  bool get _hasActiveConstraints =>
      _search.isNotEmpty ||
      _selectedBranchId != null ||
      _selectedDepartmentId != null ||
      _selectedDesignationId != null ||
      _selectedReasonCategory != null ||
      (_isDecidedTab && _doneStatus != null) ||
      _fEmpCode != null ||
      _fName != null ||
      !_usesDefaultDateRange;

  void _clearFilters() {
    if (!_hasActiveConstraints && _searchController.text.isEmpty) return;
    _searchDebounce?.cancel();
    _searchController.clear();
    _searchDebounce?.cancel();
    final range = _defaultDateRange;
    _applyConstraint(() {
      _search = '';
      _selectedBranchId = null;
      _selectedDepartmentId = null;
      _selectedDesignationId = null;
      _selectedReasonCategory = null;
      _doneStatus = null;
      _fEmpCode = null;
      _fName = null;
      _fromDate = range.start;
      _toDate = range.end;
    }, reloadOptions: true);
  }

  void _selectTab(int tab) {
    if (_tab == tab) return;
    _applyConstraint(() {
      _tab = tab;
      // Status belongs only to the terminal Done registry. Never leave a
      // hidden terminal constraint affecting the Done count on another tab.
      if (!_isDecidedTab) _doneStatus = null;
    }, reloadOptions: true);
  }

  void _onPickDepartment(String? id) {
    if (id == _selectedDepartmentId) return;
    _applyConstraint(() => _selectedDepartmentId = id);
  }

  void _onPickDesignation(String? id) {
    if (id == _selectedDesignationId) return;
    _applyConstraint(() => _selectedDesignationId = id);
  }

  void _onPickReasonCategory(String? id) {
    if (id == _selectedReasonCategory) return;
    _applyConstraint(() => _selectedReasonCategory = id);
  }

  void _onPickDoneStatus(String? id) {
    if (id == _doneStatus) return;
    _applyConstraint(() => _doneStatus = id);
  }

  void _onEmpCodeFilter(String? value) {
    if (value == _fEmpCode) return;
    _applyConstraint(() => _fEmpCode = value);
  }

  void _onNameFilter(String? value) {
    if (value == _fName) return;
    _applyConstraint(() => _fName = value);
  }

  /// Fetch the three tab counts with cheap COUNT-only probes (limit:1; we read
  /// `total`, not the rows).
  Future<void> _refreshCounts() async {
    final requestId = ++_countRequestSequence;
    final api = context.read<AttendanceApi>();
    final branch = _isAdmin ? _selectedBranchId : null;
    final from = _ymd(_fromDate);
    final to = _ymd(_toDate);
    final search = _search;
    try {
      final results = await Future.wait([
        api.correctionsQueue(
          status: 'pending',
          branchId: branch,
          departmentId: _selectedDepartmentId,
          designationId: _selectedDesignationId,
          from: from,
          to: to,
          reasonCategory: _selectedReasonCategory,
          search: search,
          empCode: _fEmpCode,
          name: _fName,
          page: 1,
          limit: 1,
        ),
        api.correctionsQueue(
          status: 'branch_approved',
          branchId: branch,
          departmentId: _selectedDepartmentId,
          designationId: _selectedDesignationId,
          from: from,
          to: to,
          reasonCategory: _selectedReasonCategory,
          search: search,
          empCode: _fEmpCode,
          name: _fName,
          page: 1,
          limit: 1,
        ),
        api.correctionsQueue(
          status: _doneStatus,
          terminalOnly: _doneStatus == null,
          branchId: branch,
          departmentId: _selectedDepartmentId,
          designationId: _selectedDesignationId,
          from: from,
          to: to,
          reasonCategory: _selectedReasonCategory,
          search: search,
          empCode: _fEmpCode,
          name: _fName,
          page: 1,
          limit: 1,
        ),
      ]);
      if (!mounted || requestId != _countRequestSequence) return;
      final pending = results[0].total;
      final awaiting = results[1].total;
      setState(() {
        _pendingCount = pending;
        _awaitingCount = awaiting;
        _decidedCount = results[2].total;
      });
    } catch (_) {
      // Counts are a convenience; the list itself still loads. Leave the last-known values.
    }
  }

  /// One exact server page of the active tab.
  /// We also MIRROR the loaded ids into [_pageItems] so "select all on this page" knows the exact
  /// universe (page 1 = a reset ⇒ replace; later pages append). The mirror works because the
  /// [PagedListView] calls `fetch(1, …)` on a reset and `fetch(page+1, …)` to load more.
  Future<PagedResult<Correction>> _fetchPage(int page, int limit) async {
    final requestedKey = _refreshKey;
    final requestId = ++_compactItemsRequestSequence;
    final res = await context.read<AttendanceApi>().correctionsQueue(
      status: _requestedStatus,
      terminalOnly: _terminalOnly,
      branchId: _isAdmin ? _selectedBranchId : null,
      departmentId: _selectedDepartmentId,
      designationId: _selectedDesignationId,
      from: _ymd(_fromDate),
      to: _ymd(_toDate),
      reasonCategory: _selectedReasonCategory,
      search: _search,
      empCode: _fEmpCode,
      name: _fName,
      page: page,
      limit: limit,
    );
    final items = res.items;
    final total = res.total;

    // Mirror the loaded items for select-all-on-page, then prune the selection to ids that are
    // still present (a row decided elsewhere / scrolled away can't linger in the selection).
    final merged = page <= 1
        ? <Correction>[]
        : List<Correction>.from(_pageItems);
    final seen = merged.map((c) => c.id).toSet();
    for (final c in items) {
      if (seen.add(c.id)) merged.add(c);
    }
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            requestId != _compactItemsRequestSequence ||
            requestedKey != _refreshKey) {
          return;
        }
        setState(() {
          _pageItems = merged;
          _selected.retainAll(merged.map((c) => c.id).toSet());
        });
      });
    }
    return PagedResult<Correction>(items, total);
  }

  Future<PagedResult<Correction>> _fetchExactTablePage(
    int page,
    int limit,
  ) async {
    final requestedKey = _refreshKey;
    final requestId = ++_tableItemsRequestSequence;
    final result = await context.read<AttendanceApi>().correctionsQueue(
      status: _requestedStatus,
      terminalOnly: _terminalOnly,
      branchId: _isAdmin ? _selectedBranchId : null,
      departmentId: _selectedDepartmentId,
      designationId: _selectedDesignationId,
      from: _ymd(_fromDate),
      to: _ymd(_toDate),
      reasonCategory: _selectedReasonCategory,
      search: _search,
      empCode: _fEmpCode,
      name: _fName,
      page: page,
      limit: limit,
    );
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            requestId != _tableItemsRequestSequence ||
            requestedKey != _refreshKey) {
          return;
        }
        setState(() {
          _pageItems = result.items;
          _selected.retainAll(result.items.map((item) => item.id).toSet());
        });
      });
    }
    return PagedResult<Correction>(result.items, result.total);
  }

  // ── bulk decision ─────────────────────────────────────────────────────────────
  // Selection is scoped to the active tab (Pending OR Awaiting); Decided disables bulk. So a
  // bulk approve maps to EXACTLY ONE tier — never one cross-tier "approve everything" (R10).
  bool get _bulkEnabled => !_isDecidedTab && !_bulkBusy;

  String get _approveLabel => _tab == 0
      ? 'Branch-approve ${_selected.length}'
      : 'Apply ${_selected.length}';

  // The rows on this page that the viewer can actually act on (Pending = any decider; Awaiting =
  // admin only — a manager's tier-2 rows are read-only, so they're never selectable).
  Iterable<Correction> get _selectablePageItems => _isDecidedTab
      ? const []
      : _pageItems.where(
          (c) => c.isPending || (c.isBranchApproved && _isAdmin),
        );

  bool get _allSelectedOnPage =>
      _selectablePageItems.isNotEmpty &&
      _selectablePageItems.every((c) => _selected.contains(c.id));

  void _toggleSelectAllOnPage() {
    setState(() {
      if (_allSelectedOnPage) {
        for (final c in _selectablePageItems) {
          _selected.remove(c.id);
        }
      } else {
        for (final c in _selectablePageItems) {
          _selected.add(c.id);
        }
      }
    });
  }

  Future<void> _bulkApprove() async {
    if (_selected.isEmpty || _bulkBusy) return;
    final ids = _selected.toList();
    final confirm = await showAppConfirm(
      context,
      title: _tab == 0 ? 'Forward to company?' : 'Apply corrections?',
      message: _tab == 0
          ? 'Branch-approve ${ids.length} request(s) and forward them to a company admin for the final apply.'
          : 'Apply ${ids.length} correction(s). This is irreversible — the punches are fixed immediately.',
      confirmLabel: _tab == 0 ? 'Branch-approve' : 'Apply',
      icon: _tab == 0 ? Icons.forward_to_inbox_rounded : Icons.check_rounded,
    );
    if (!confirm.confirmed) return;
    await _runBulk(ids, approve: true);
  }

  Future<void> _bulkReject() async {
    if (_selected.isEmpty || _bulkBusy) return;
    final ids = _selected.toList();
    // Bulk reject requires a single batch note BEFORE the call (R12); the note is recorded on
    // every rejected row and the employee will see it.
    final confirm = await showAppConfirm(
      context,
      title: 'Reject ${ids.length} request(s)?',
      message:
          'The employees will see this note. Rejecting still counts toward each employee’s monthly correction cap.',
      confirmLabel: 'Reject',
      danger: true,
      requireNote: true,
      noteLabel: 'Reason (the employee sees this)',
    );
    if (!confirm.confirmed) return;
    await _runBulk(ids, approve: false, note: confirm.note);
  }

  Future<void> _runBulk(
    List<String> ids, {
    required bool approve,
    String? note,
  }) async {
    setState(() => _bulkBusy = true);
    final api = context.read<AttendanceApi>();
    try {
      final result = _tab == 0
          ? await api.bulkBranchDecision(ids, approve: approve, note: note)
          : await api.bulkCompanyDecision(ids, approve: approve, note: note);
      if (!mounted) return;
      setState(() {
        _bulkBusy = false;
        _selected.clear();
      });
      _showBulkSummary(result, approve: approve);
      _listController.refresh(); // preserve the filter — just reload the page
      _refreshCounts();
    } catch (_) {
      if (!mounted) return;
      setState(() => _bulkBusy = false);
      AppSnack.error(
        context,
        'Could not complete the bulk action. Please try again.',
      );
    }
  }

  // A per-id result SUMMARY, not a single snackbar — "6 forwarded, 1 already decided".
  void _showBulkSummary(CorrectionBulkResult result, {required bool approve}) {
    final ok = result.ok;
    final verb = !approve ? 'rejected' : (_tab == 0 ? 'forwarded' : 'applied');
    final parts = <String>['$ok $verb'];
    final already = result.alreadyDecided;
    if (already > 0) parts.add('$already already decided');
    final otherFails = result.failed - already;
    if (otherFails > 0) parts.add('$otherFails failed');
    final msg = parts.join(', ');
    if (result.allOk) {
      AppSnack.success(context, msg, title: 'Done');
    } else {
      AppSnack.info(context, msg);
    }
  }

  // ── single-row decision (unchanged tier logic) ──────────────────────────────────
  Future<void> _decide(
    Correction c, {
    required bool approve,
    String? note,
  }) async {
    final api = context.read<AttendanceApi>();
    final companyTier =
        c.isBranchApproved; // pending → branch tier; branch_approved → company
    try {
      final status = companyTier
          ? await api.companyDecision(c.id, approve: approve, note: note)
          : await api.branchDecision(c.id, approve: approve, note: note);
      if (!mounted) return;
      final msg = status == 'applied'
          ? 'Correction applied — the punch was fixed.'
          : (approve ? 'Approved.' : 'Rejected.');
      AppSnack.success(context, msg, title: 'Done');
      _listController.refresh();
      _refreshCounts();
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (e.response?.statusCode == 409 && code == 'invalid_state') {
        AppSnack.info(context, 'This request was already decided. Refreshing.');
        _listController.refresh();
        _refreshCounts();
      } else if (e.response?.statusCode == 403) {
        AppSnack.error(context, 'This correction is for another branch.');
      } else {
        AppSnack.error(
          context,
          'Could not save the decision. Please try again.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not save the decision. Please try again.');
    }
  }

  Future<void> _reject(Correction c) async {
    final confirm = await showAppConfirm(
      context,
      title: 'Reject correction?',
      message:
          'The employee will see this note. Rejecting still counts toward their monthly correction cap.',
      confirmLabel: 'Reject',
      danger: true,
      requireNote: true,
      noteLabel: 'Reason (the employee sees this)',
    );
    if (confirm.confirmed && (confirm.note ?? '').trim().isNotEmpty) {
      await _decide(c, approve: false, note: confirm.note!.trim());
    }
  }

  // ── formatting ──────────────────────────────────────────────────────────────────
  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  String get _rangeLabel =>
      '${formatDate(_ymd(_fromDate))} - ${formatDate(_ymd(_toDate))}';

  Future<void> _pickDateRange() async {
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      title: 'Correction report range',
      firstDate: DateTime(2020),
      lastDate: DateTime.now(),
      initialRange: DateTimeRange(start: _fromDate, end: _toDate),
    );
    if (picked == null) return;
    _applyConstraint(() {
      _fromDate = DateTime(
        picked.start.year,
        picked.start.month,
        picked.start.day,
      );
      _toDate = DateTime(picked.end.year, picked.end.month, picked.end.day);
    }, reloadOptions: true);
  }

  void _onPickBranch(String? id) {
    if (id == _selectedBranchId) return;
    _applyConstraint(() => _selectedBranchId = id);
  }

  Future<void> _exportCsv() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await context.read<AttendanceApi>().exportCorrectionsCsv(
        status: _requestedStatus,
        terminalOnly: _terminalOnly,
        branchId: _isAdmin ? _selectedBranchId : null,
        departmentId: _selectedDepartmentId,
        designationId: _selectedDesignationId,
        from: _ymd(_fromDate),
        to: _ymd(_toDate),
        reasonCategory: _selectedReasonCategory,
        search: _search,
        empCode: _fEmpCode,
        name: _fName,
      );
      await saveBytes(
        name: 'correction-requests-${_ymd(_fromDate)}-to-${_ymd(_toDate)}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) {
        AppSnack.success(
          context,
          'Downloaded correction report for $_rangeLabel.',
        );
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download report. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  static String _span(DateTime? inAt, DateTime? outAt) {
    final i = inAt != null ? formatTime(inAt) : '—';
    final o = outAt != null ? formatTime(outAt) : '—';
    return 'In $i  ·  Out $o';
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'corrections-queue',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasActiveConstraints ? _clearFilters : null,
            )
          : null,
      child: Builder(builder: _body),
    );
  }

  /// The admin branch filter as a [FilterSpec] for the mobile [FilterFab].
  List<FilterSpec> _filterSpecs() => [
    if (_isAdmin)
      FilterSpec(
        label: 'Branch',
        allLabel: 'All branches',
        icon: Icons.apartment_outlined,
        value: _selectedBranchId,
        options: [
          for (final option in _filterOptions.branches.entries)
            AppSearchableItem<String?>(option.key, option.value),
        ],
        onChanged: _onPickBranch,
      ),
    FilterSpec(
      label: 'Department',
      allLabel: 'All departments',
      icon: Icons.account_tree_outlined,
      value: _selectedDepartmentId,
      options: [
        for (final option in _filterOptions.departments.entries)
          AppSearchableItem<String?>(option.key, option.value),
      ],
      onChanged: _onPickDepartment,
    ),
    FilterSpec(
      label: 'Designation',
      allLabel: 'All designations',
      icon: Icons.work_outline_rounded,
      value: _selectedDesignationId,
      options: [
        for (final option in _filterOptions.designations.entries)
          AppSearchableItem<String?>(option.key, option.value),
      ],
      onChanged: _onPickDesignation,
    ),
    FilterSpec(
      label: 'Date',
      allLabel: _rangeLabel,
      icon: Icons.date_range_rounded,
      value: 'current',
      clearable: false,
      options: [
        AppSearchableItem<String?>('current', _rangeLabel),
        const AppSearchableItem<String?>('choose', 'Choose another range...'),
      ],
      onChanged: (value) {
        if (value == 'choose') _pickDateRange();
      },
    ),
    FilterSpec(
      label: 'Reason category',
      allLabel: 'All reason categories',
      icon: Icons.category_outlined,
      value: _selectedReasonCategory,
      options: [
        for (final key in kCorrectionReasonCategories)
          AppSearchableItem<String?>(
            key,
            kCorrectionReasonCategoryLabels[key] ?? key,
          ),
      ],
      onChanged: _onPickReasonCategory,
    ),
    if (_isDecidedTab)
      FilterSpec(
        label: 'Status',
        allLabel: 'All decided statuses',
        icon: Icons.fact_check_outlined,
        value: _doneStatus,
        options: const [
          AppSearchableItem<String?>('applied', 'Approved and applied'),
          AppSearchableItem<String?>('branch_rejected', 'Branch rejected'),
          AppSearchableItem<String?>('company_rejected', 'Company rejected'),
        ],
        onChanged: _onPickDoneStatus,
      ),
  ];

  Map<int, FilterSpec> _tableColumnFilters() {
    final filtersByLabel = {
      for (final filter in _filterSpecs()) filter.label: filter,
    };
    final branchFilter = filtersByLabel['Branch'];
    final departmentFilter = filtersByLabel['Department'];
    final designationFilter = filtersByLabel['Designation'];
    final dateFilter = filtersByLabel['Date'];
    final reasonFilter = filtersByLabel['Reason category'];
    final statusFilter = filtersByLabel['Status'];
    return {
      2: ?branchFilter,
      3: ?departmentFilter,
      4: ?designationFilter,
      5: ?dateFilter,
      if (_isDecidedTab) 6: ?statusFilter,
      7: ?reasonFilter,
    };
  }

  Widget _body(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // `AttendanceContent` keeps the centred content cap; the page gutter is
        // now the measured W4 workforce body contract (`D-401` — Correction
        // approvals Content `600:23024` desktop / `93:598` tablet / `96:1406`
        // mobile: pad 24 down, 28 across, gap 16; mobile 16 at gap 12), NOT the
        // app-wide `isCompact ? 16 : 24` this used to inherit, whose boundary is
        // 900 and disagrees with the contract's 600/1024 bands.
        AttendanceContent(
          horizontalPadding: 0,
          child: Padding(
            key: pendingCorrectionsQueueHeaderKey,
            padding: context.workforceHeaderPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageHeader(),
                if (!context.useDataTable) ...[
                  const SizedBox(height: AppSpacing.md),
                  _filterRow(),
                ],
                const SizedBox(height: AppSpacing.md),
                _tabs(),
                if (!context.useDataTable && !_isDecidedTab) ...[
                  const SizedBox(height: AppSpacing.md),
                  _bulkBar(context),
                ],
              ],
            ),
          ),
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const AppInlineNotice(
                title:
                    'A correction changes attendance when the company applies it. '
                    'If your company has auto-approval switched on, small time '
                    'fixes are applied the moment they are filed.',
                tone: AppInlineNoticeTone.warning,
                dense: true,
              ),
              const SizedBox(height: AppSpacing.md),
              Expanded(
                child: context.useDataTable ? _table(context) : _cardList(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _cardList() {
    // Same page gutter as the header (`D-401`); the header already spent the
    // body's top pad, so this starts at 0 and closes it at the bottom.
    return AttendanceContent(
      horizontalPadding: 0,
      child: Padding(
        key: pendingCorrectionsQueueBodyKey,
        padding: context.workforceBodyPadding,
        child: PagedListView<Correction>(
          refreshKey: _refreshKey,
          controller: _listController,
          pageSize: 50,
          padding: EdgeInsets.zero,
          fetch: _fetchPage,
          itemBuilder: (context, correction, _) => _card(context, correction),
          emptyBuilder: (_) => _empty(),
        ),
      ),
    );
  }

  Widget _table(BuildContext context) {
    if (_isDecidedTab) return _doneTable(context);
    return AppPagedDataTable<Correction>(
      key: ValueKey('correction-table-$_tab'),
      controller: _listController,
      refreshKey: _refreshKey,
      pageSize: 50,
      // The table shell owns the page gutter on the data-table band; the
      // default is the app-wide 24, the contract is 28 (`D-401`).
      padding: context.workforceBodyPadding,
      minTableWidth: 2200,
      fetch: _fetchExactTablePage,
      columnFilters: _tableColumnFilters(),
      controlBand: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _filterRow(),
          const SizedBox(height: AppSpacing.sm),
          _bulkBar(context),
        ],
      ),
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
        const DataColumn(label: Text('DEPARTMENT')),
        const DataColumn(label: Text('DESIGNATION')),
        const DataColumn(label: Text('DATE')),
        const DataColumn(label: Text('STATUS')),
        const DataColumn(label: Text('CATEGORY')),
        const DataColumn(label: Text('RECORDED IN')),
        const DataColumn(label: Text('RECORDED OUT')),
        const DataColumn(label: Text('REQUESTED IN')),
        const DataColumn(label: Text('REQUESTED OUT')),
        const DataColumn(label: Text('REASON')),
        const DataColumn(label: Text('WEEK COUNT'), numeric: true),
        const DataColumn(label: Text('SELECT')),
        const DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (context, correction, _) =>
          _correctionTableCells(context, correction, selectable: true),
    );
  }

  Widget _doneTable(BuildContext context) {
    return AppPagedDataTable<Correction>(
      key: const ValueKey('correction-table-decided'),
      controller: _listController,
      refreshKey: _refreshKey,
      pageSize: 50,
      padding: context.workforceBodyPadding,
      minTableWidth: 2200,
      fetch: _fetchExactTablePage,
      columnFilters: _tableColumnFilters(),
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
        const DataColumn(label: Text('DEPARTMENT')),
        const DataColumn(label: Text('DESIGNATION')),
        const DataColumn(label: Text('DATE')),
        const DataColumn(label: Text('STATUS')),
        const DataColumn(label: Text('CATEGORY')),
        const DataColumn(label: Text('RECORDED IN')),
        const DataColumn(label: Text('RECORDED OUT')),
        const DataColumn(label: Text('REQUESTED IN')),
        const DataColumn(label: Text('REQUESTED OUT')),
        const DataColumn(label: Text('REASON')),
        const DataColumn(label: Text('WEEK COUNT'), numeric: true),
        const DataColumn(label: Text('DECISION NOTE')),
        const DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (context, correction, _) =>
          _correctionTableCells(context, correction, selectable: false),
    );
  }

  Widget _pageHeader() => AttendancePageHeader(
    icon: Icons.rule_folder_outlined,
    title: 'Correction requests',
  );

  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee code, name or reason...',
    filters: _filterSpecs(),
    onClearAll: _hasActiveConstraints ? _clearFilters : null,
    externalCompactFilterTrigger: true,
    actions: [
      AppButton(
        label: _exporting ? 'Preparing…' : 'Download',
        icon: Icons.download_rounded,
        variant: AppButtonVariant.secondary,
        loading: _exporting,
        forceIconOnly: context.isCompact,
        onPressed: _exporting ? null : _exportCsv,
      ),
    ],
  );

  // ── the select-all + bulk action bar (Pending / Awaiting only) ──────────────────
  Widget _bulkBar(BuildContext context) {
    final colors = context.colors;
    final n = _selected.length;
    final hasSelection = n > 0;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration()
          : BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: 0.72),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
      child: Row(
        children: [
          Checkbox(
            value: _allSelectedOnPage,
            tristate: false,
            onChanged: (_bulkEnabled && _selectablePageItems.isNotEmpty)
                ? (_) => _toggleSelectAllOnPage()
                : null,
          ),
          Expanded(
            child: Text(
              hasSelection
                  ? '$n selected on this page'
                  : 'Select all on this page',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (hasSelection) ...[
            // Icon-only below the mobile breakpoint (like the leave queue's bulk
            // bar) — three labelled buttons can never fit a 320px row (§1.2
            // zero-overflow, §1.1.13); the confirm dialog restates the count.
            AppButton(
              label: 'Reject $n',
              icon: Icons.close_rounded,
              variant: AppButtonVariant.danger,
              onPressed: _bulkEnabled ? _bulkReject : null,
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: _approveLabel,
              icon: _tab == 0
                  ? Icons.forward_to_inbox_rounded
                  : Icons.check_rounded,
              loading: _bulkBusy,
              onPressed: _bulkEnabled ? _bulkApprove : null,
            ),
          ],
        ],
      ),
    );
  }

  Widget _tabs() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tabs = [
          _tabChip(
            context,
            label: 'Pending',
            count: _pendingCount,
            idx: 0,
            color: AppColors.primary,
            icon: Icons.pending_actions_rounded,
          ),
          _tabChip(
            context,
            label: 'Awaiting company',
            count: _awaitingCount,
            idx: 1,
            color: AppColors.warning,
            icon: Icons.hourglass_empty_rounded,
          ),
          _tabChip(
            context,
            label: 'Done',
            count: _decidedCount,
            idx: 2,
            color: AppColors.success,
            icon: Icons.task_alt_rounded,
          ),
        ];
        if (constraints.maxWidth < 640) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < tabs.length; i++) ...[
                if (i > 0) const SizedBox(height: AppSpacing.sm),
                tabs[i],
              ],
            ],
          );
        }
        return Row(
          children: [
            for (var i = 0; i < tabs.length; i++) ...[
              if (i > 0) const SizedBox(width: AppSpacing.md),
              Expanded(child: tabs[i]),
            ],
          ],
        );
      },
    );
  }

  Widget _tabChip(
    BuildContext context, {
    required String label,
    required int count,
    required int idx,
    required Color color,
    required IconData icon,
  }) {
    final colors = context.colors;
    final active = _tab == idx;
    final bg = active
        ? Color.alphaBlend(
            color.withValues(alpha: colors.isDark ? 0.22 : 0.12),
            colors.surface,
          )
        : colors.surface;
    final iconSurface = context.isHrmsClay
        ? Color.alphaBlend(
            color.withValues(alpha: active ? 0.18 : 0.10),
            context.hrmsClay.porcelain,
          )
        : color.withValues(alpha: active ? 0.18 : 0.10);
    final iconInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(color, background: iconSurface)
        : color;
    final activeInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            color,
            background: context.hrmsClay.porcelain,
          )
        : color;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _selectTab(idx),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: AnimatedContainer(
          duration: AppDuration.hover,
          height: 76,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          decoration: context.isHrmsClay
              ? context.hrmsClay.raisedDecoration(
                  accent: active ? color : null,
                  compact: true,
                  radius: AppRadius.md,
                )
              : BoxDecoration(
                  color: bg,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(
                    color: active
                        ? color.withValues(alpha: 0.58)
                        : colors.border,
                    width: active ? 1.4 : 1,
                  ),
                  boxShadow: colors.isDark
                      ? null
                      : (active ? AppShadow.md : AppShadow.sm),
                ),
          child: Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: iconSurface,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(icon, size: 20, color: iconInk),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '$count',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? activeInk : colors.textPrimary,
                        fontSize: context.prominentValueSize,
                        height: 1,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? activeInk : colors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _empty({bool embedded = false}) {
    if (_hasActiveConstraints) {
      return Center(
        child: EmptyState(
          embedded: embedded,
          title: 'No matching requests',
          message:
              'No correction requests match the current search and filters.',
          actionLabel: 'Clear search and filters',
          onAction: _clearFilters,
        ),
      );
    }
    final (title, msg) = switch (_tab) {
      0 => (
        'No pending requests',
        'New correction requests will appear here for review.',
      ),
      1 => (
        'Nothing awaiting company',
        'Branch-approved requests waiting on the company step show up here.',
      ),
      _ => (
        'Nothing decided yet',
        'Approved, applied and rejected requests are listed here.',
      ),
    };
    return Center(
      child: EmptyState(embedded: embedded, title: title, message: msg),
    );
  }

  List<DataCell> _correctionTableCells(
    BuildContext context,
    Correction correction, {
    required bool selectable,
  }) {
    final statusStyle = CorrectionStatusStyle.of(correction.finalStatus);
    final actionable =
        correction.isPending || (correction.isBranchApproved && _isAdmin);
    final common = <DataCell>[
      DataCell(Text(_tableValue(correction.employeeCode))),
      DataCell(_tableText(correction.employeeName, maxWidth: 180)),
      DataCell(_tableText(correction.branchName, maxWidth: 150)),
      DataCell(_tableText(correction.departmentName, maxWidth: 150)),
      DataCell(_tableText(correction.designationName, maxWidth: 150)),
      DataCell(Text(formatDate(correction.attendanceDate))),
      DataCell(
        AppChip(
          label: statusStyle.label,
          variant: statusStyle.variant,
          icon: statusStyle.icon,
          dense: true,
        ),
      ),
      DataCell(_tableText(correction.reasonCategoryLabel, maxWidth: 170)),
      DataCell(Text(_tableTime(correction.currentPunchInAt))),
      DataCell(Text(_tableTime(correction.currentPunchOutAt))),
      DataCell(Text(_tableTime(correction.requestedPunchInAt))),
      DataCell(Text(_tableTime(correction.requestedPunchOutAt))),
      DataCell(_tableText(correction.reason, maxWidth: 240)),
      DataCell(Text('${correction.patternWeekCount}')),
    ];
    if (selectable) {
      return [
        ...common,
        DataCell(
          Checkbox(
            value: _selected.contains(correction.id),
            onChanged: actionable && _bulkEnabled
                ? (value) => setState(() {
                    if (value == true) {
                      _selected.add(correction.id);
                    } else {
                      _selected.remove(correction.id);
                    }
                  })
                : null,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        DataCell(
          _correctionTableActions(context, correction, actionable: actionable),
        ),
      ];
    }
    return [
      ...common,
      DataCell(_tableText(correction.rejectionNote, maxWidth: 220)),
      DataCell(_correctionTableActions(context, correction, actionable: false)),
    ];
  }

  String _tableTime(DateTime? value) => value == null ? '—' : formatTime(value);

  String _tableValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  Widget _tableText(String? value, {required double maxWidth}) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Text(
        _tableValue(value),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _correctionTableActions(
    BuildContext context,
    Correction correction, {
    required bool actionable,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        AppButton(
          label: 'View correction',
          icon: Icons.visibility_outlined,
          variant: AppButtonVariant.tertiary,
          forceIconOnly: true,
          onPressed: () =>
              context.push('/app/attendance/corrections/${correction.id}'),
        ),
        if (actionable) ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Reject correction',
            icon: Icons.close_rounded,
            variant: AppButtonVariant.danger,
            forceIconOnly: true,
            onPressed: () => _reject(correction),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: correction.isBranchApproved
                ? 'Apply correction'
                : 'Approve correction',
            icon: correction.isBranchApproved
                ? Icons.task_alt_rounded
                : Icons.check_rounded,
            forceIconOnly: true,
            onPressed: () => _decide(correction, approve: true),
          ),
        ],
      ],
    );
  }

  Widget _card(BuildContext context, Correction c) {
    final colors = context.colors;
    final style = CorrectionStatusStyle.of(c.finalStatus);
    // Actionable when: pending (branch tier) OR awaiting-company AND admin (company tier).
    final actionable = c.isPending || (c.isBranchApproved && _isAdmin);
    final selectable = _bulkEnabled && actionable && !_isDecidedTab;
    final selected = _selected.contains(c.id);

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              accent: selected ? AppColors.primary : style.color,
            )
          : BoxDecoration(
              gradient: context.colors.isDark
                  ? null
                  : AppGradients.surfaceSheen,
              color: context.colors.isDark ? context.colors.surface : null,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(
                color: selected
                    ? AppColors.primary.withValues(alpha: 0.55)
                    : colors.softBorder,
                width: selected ? 1.4 : 1,
              ),
              boxShadow: AppShadow.sm,
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 4,
            child: DecoratedBox(decoration: BoxDecoration(color: style.color)),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LayoutBuilder(
                  builder: (context, box) => Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (selectable)
                        Padding(
                          padding: const EdgeInsets.only(right: AppSpacing.xs),
                          child: SizedBox(
                            width: 24,
                            height: 24,
                            child: Checkbox(
                              value: selected,
                              onChanged: (v) => setState(() {
                                if (v == true) {
                                  _selected.add(c.id);
                                } else {
                                  _selected.remove(c.id);
                                }
                              }),
                            ),
                          ),
                        ),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                Flexible(
                                  child: Text(
                                    c.employeeName ?? 'Employee',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: colors.textPrimary,
                                      fontSize: 15,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Text(
                              formatDate(c.attendanceDate),
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      // Cap the status pill so the long branch-approved label
                      // ellipsizes on phones instead of overflowing the row
                      // (§1.2 zero-overflow); desktop renders it in full.
                      ConstrainedBox(
                        constraints: BoxConstraints(
                          maxWidth: box.maxWidth * 0.55,
                        ),
                        child: AppChip(
                          label: style.label,
                          variant: style.variant,
                        ),
                      ),
                    ],
                  ),
                ),
                _metadataPills(c),
                const SizedBox(height: AppSpacing.md),
                _detailGrid([
                  (
                    label: 'Recorded now',
                    value: _span(c.currentPunchInAt, c.currentPunchOutAt),
                  ),
                  (
                    label: 'Requested change',
                    value: _span(c.requestedPunchInAt, c.requestedPunchOutAt),
                  ),
                  // §1.2/§3.6: category is already shown as its own chip in _metadataPills;
                  // the "Reason" cell carries only the free-text note (de-combined).
                  // Legacy rows with no free-text show nothing here (category chip suffices).
                  if (c.reason.trim().isNotEmpty)
                    (label: 'Reason', value: c.reason.trim()),
                ]),
                if (c.isBranchApproved && !_isAdmin)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      'Approved by branch — awaiting a company admin.',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12,
                        fontStyle: FontStyle.italic,
                      ),
                    ),
                  ),
                if (actionable && !_isDecidedTab) ...[
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: AppButton(
                          label: 'Reject',
                          icon: Icons.close_rounded,
                          variant: AppButtonVariant.danger,
                          keepLabelOnMobile: true,
                          onPressed: () => _reject(c),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: AppButton(
                          label: c.isBranchApproved ? 'Apply' : 'Approve',
                          icon: Icons.check_rounded,
                          keepLabelOnMobile: true,
                          onPressed: () => _decide(c, approve: true),
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metadataPills(Correction c) {
    final colors = context.colors;
    // Day-5 (B7): the amber pattern-flag — the server rolling-7d count, NOT the page window-fn.
    final patternFlag = c.patternWeekCount;
    final items = <({IconData icon, String label, bool warn})>[
      // The reason-category chip (Day 5) — first, so it reads as the request's primary tag.
      (
        icon: Icons.category_outlined,
        label: c.reasonCategoryLabel,
        warn: false,
      ),
      if ((c.employeeCode ?? '').trim().isNotEmpty)
        (
          icon: Icons.badge_outlined,
          label: 'Code ${c.employeeCode!.trim()}',
          warn: false,
        ),
      if ((c.branchName ?? '').trim().isNotEmpty)
        (
          icon: Icons.apartment_outlined,
          label: c.branchName!.trim(),
          warn: false,
        ),
      if ((c.departmentName ?? '').trim().isNotEmpty)
        (
          icon: Icons.account_tree_outlined,
          label: c.departmentName!.trim(),
          warn: false,
        ),
      if ((c.designationName ?? '').trim().isNotEmpty)
        (
          icon: Icons.work_outline_rounded,
          label: c.designationName!.trim(),
          warn: false,
        ),
      if (patternFlag > 1)
        (
          icon: Icons.warning_amber_rounded,
          label: '$patternFlag corrections this week',
          warn: true,
        ),
    ];
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          for (final item in items)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
              decoration: BoxDecoration(
                color: item.warn
                    ? AppColors.warning.withValues(alpha: 0.14)
                    : colors.surfaceMuted.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(
                  color: item.warn
                      ? AppColors.warning.withValues(alpha: 0.4)
                      : colors.softBorder,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    item.icon,
                    size: 13,
                    color: item.warn ? AppColors.warning : colors.textSecondary,
                  ),
                  const SizedBox(width: 5),
                  // Flexible so a long branch/department name ellipsizes inside
                  // the pill instead of overflowing it at phone widths (§1.2).
                  Flexible(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: item.warn
                            ? AppColors.warning
                            : colors.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _detailGrid(List<({String label, String value})> items) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 1180
            ? 3
            : (constraints.maxWidth >= 720 ? 2 : 1);
        final gap = AppSpacing.md;
        final width = columns == 1
            ? constraints.maxWidth
            : (constraints.maxWidth - (gap * (columns - 1))) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: AppSpacing.sm,
          children: [
            for (final item in items)
              SizedBox(
                width: width,
                child: _detailItem(context, item.label, item.value),
              ),
          ],
        );
      },
    );
  }

  Widget _detailItem(BuildContext context, String label, String value) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration()
          : BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: 0.78),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
              height: 1.25,
            ),
          ),
        ],
      ),
    );
  }
}
