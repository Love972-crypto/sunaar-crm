import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/leave_request.dart';
import '../../services/leave_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_table_header_text_filter.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// Manager/admin leave queue.
///
/// Phase-4 Day-3 (B3/R9): the queue is SERVER-paginated (50/page via [PagedListView] +
/// `LeaveApi.queue`), and the "exclude my own requests" rule is now server-side (`exclude_self`),
/// so a page of 50 renders 50 actionable rows (the old client `r.userId != _myId` filter that made a
/// server page render N-1 is gone). Pending selects one status; Done uses the
/// exact terminal-status group. Any tab/search/branch/date change
/// resets paging while preserving the active filters.
///
/// Phase-4 Day-4 (B1/B2): the Pending tab adds select-all-on-page checkboxes and a bulk
/// "Approve N" / "Reject N" (single-tier + terminal — no tier ambiguity, unlike corrections), routed
/// through `LeaveApi.bulkDecide` (the proven 207 contract). Bulk reject collects ONE batch note up
/// front via [showAppConfirm] (recorded as the decider note on every row); bulk approve is one tap
/// with a confirm. A per-id result summary is shown after the run ("6 approved, 1 already decided").
///
/// Reporting controls keep current-month scope by default, searchable employee/code/reason,
/// authoritative registry filters, and CSV export over the exact selected server scope.
///
/// Page gutter: the W4 workforce body contract (`D-401`) — `context.workforceHeaderPadding`
/// for the non-scrolling header block and `context.workforceBodyPadding` for the list/table
/// under it. Figma Leave approvals Desktop `92:413`, Tablet `93:709` (Content `93:726`),
/// Mobile `96:1545`. Banded by `anvBandFor` (600 / 1024), NOT by `Responsive` (900).
class LeaveApprovalPage extends StatefulWidget {
  const LeaveApprovalPage({super.key});

  @override
  State<LeaveApprovalPage> createState() => _LeaveApprovalPageState();
}

/// The non-scrolling header block that carries the page-level W4 gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key leaveApprovalHeaderKey = ValueKey<String>('leave-approval-header');

class _LeaveApprovalPageState extends State<LeaveApprovalPage> {
  LeaveRequestFilterOptions _filterOptions = LeaveRequestFilterOptions.empty;
  bool _exporting = false;
  bool _didInit = false;
  bool _isAdmin = false;
  String? _myId;
  String? _selectedBranchId;
  String? _selectedDepartmentId;
  String? _selectedDesignationId;
  String? _selectedLeaveTypeId;
  String? _halfDayFilter;
  String? _doneStatus;
  // Per-column identity funnels (16-Jul-2026 owner order) — desktop headers only,
  // applied server-side. Compact widths cover the same fields via search.
  String? _fEmpCode;
  String? _fName;
  int _tab = 0; // 0 pending · 1 done (terminal)
  int _filterOptionsRequestSequence = 0;

  // Day-4 selection — ids selected on the Pending tab. Only ids currently loaded on the page count
  // ([_pendingLoaded] is the rendered set); selection is cleared on any tab/filter/refresh change.
  final Set<String> _selected = <String>{};
  List<LeaveRequest> _pendingLoaded = const [];
  bool _bulkBusy = false;
  int _pendingTotal = 0;
  int _pendingTableRequestSequence = 0;

  // Drives a manual refresh of the active PagedListView after a single-row or bulk decision.
  final PagedListController _pendingController = PagedListController();
  final PagedListController _doneController = PagedListController();

  String? _busyId; // a single-row decision in flight

  late DateTime _fromDate;
  late DateTime _toDate;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    _fromDate = DateTime(now.year, now.month);
    _toDate = DateTime(now.year, now.month + 1, 0);
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final current = context.read<AppState>().currentUser;
    _myId = current?.id;
    final role = current?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _loadFilterOptions();
  }

  @override
  void dispose() {
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    _pendingController.dispose();
    _doneController.dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    // The PagedListView resets on refreshKey change (which folds in the search text); a setState is
    // enough to rebuild with the new key. Clear any stale selection — the page is changing under us.
    if (!mounted) return;
    setState(() {
      _selected.clear();
    });
  }

  String get _searchText => _searchController.text.trim();

  bool? get _selectedHalfDay => switch (_halfDayFilter) {
    'true' => true,
    'false' => false,
    _ => null,
  };

  // The refresh key folds every server-side filter so the PagedListView jumps to page 1 whenever any
  // of them changes (tab is per-list so it's not in here). Mirrors the reset-on-filter rule.
  String get _refreshKey =>
      '$_searchText|${_selectedBranchId ?? ''}|${_selectedDepartmentId ?? ''}|'
      '${_selectedDesignationId ?? ''}|${_selectedLeaveTypeId ?? ''}|'
      '${_halfDayFilter ?? ''}|${_tab == 1 ? _doneStatus ?? '' : ''}|'
      '${_fEmpCode ?? ''}|${_fName ?? ''}|'
      '${_ymd(_fromDate)}|${_ymd(_toDate)}';

  String get _filterOptionsScopeKey =>
      '${_tab == 0 ? 'pending' : 'terminal'}|${_ymd(_fromDate)}|${_ymd(_toDate)}';

  Future<void> _loadFilterOptions() async {
    final requestId = ++_filterOptionsRequestSequence;
    final requestedScope = _filterOptionsScopeKey;
    try {
      final options = await context.read<LeaveApi>().approvalFilterOptions(
        status: _tab == 0 ? 'pending' : null,
        terminalOnly: _tab == 1,
        excludeSelf: true,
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

  // ── data ────────────────────────────────────────────────────────────────────────
  Future<PagedResult<LeaveRequest>> _fetchPending(int page, int limit) {
    return context.read<LeaveApi>().queue(
      page: page,
      limit: limit,
      status: 'pending',
      branchId: _isAdmin ? _selectedBranchId : null,
      departmentId: _selectedDepartmentId,
      designationId: _selectedDesignationId,
      from: _ymd(_fromDate),
      to: _ymd(_toDate),
      leaveTypeId: _selectedLeaveTypeId,
      isHalfDay: _selectedHalfDay,
      search: _searchText,
      empCode: _fEmpCode,
      name: _fName,
    );
  }

  // The Done tab is read-only history. The server applies the terminal union to
  // both the rows and COUNT, so every page and footer stays exact.
  Future<PagedResult<LeaveRequest>> _fetchDone(int page, int limit) {
    return context.read<LeaveApi>().queue(
      page: page,
      limit: limit,
      status: _doneStatus,
      terminalOnly: true,
      branchId: _isAdmin ? _selectedBranchId : null,
      departmentId: _selectedDepartmentId,
      designationId: _selectedDesignationId,
      from: _ymd(_fromDate),
      to: _ymd(_toDate),
      leaveTypeId: _selectedLeaveTypeId,
      isHalfDay: _selectedHalfDay,
      search: _searchText,
      empCode: _fEmpCode,
      name: _fName,
    );
  }

  Future<PagedResult<LeaveRequest>> _fetchPendingTable(
    int page,
    int limit,
  ) async {
    final requestedKey = _refreshKey;
    final requestId = ++_pendingTableRequestSequence;
    final result = await _fetchPending(page, limit);
    if (mounted) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted ||
            requestId != _pendingTableRequestSequence ||
            requestedKey != _refreshKey) {
          return;
        }
        _onPendingItems(result.items);
        if (result.total != _pendingTotal) {
          setState(() => _pendingTotal = result.total);
        }
      });
    }
    return result;
  }

  void _onPendingItems(List<LeaveRequest> items) {
    setState(() {
      _pendingLoaded = items;
      // Drop any selected id that scrolled out of the loaded set (e.g. after a refresh).
      final loaded = items.map((e) => e.id).toSet();
      _selected.retainWhere(loaded.contains);
    });
  }

  // ── single-row decide (kept for per-card Approve/Reject) ──────────────────────────
  Future<void> _decide(
    LeaveRequest r, {
    required bool approve,
    String? note,
  }) async {
    if (_busyId != null) return;
    setState(() => _busyId = r.id);
    try {
      final status = await context.read<LeaveApi>().decide(
        r.id,
        approve: approve,
        note: note,
      );
      if (!mounted) return;
      setState(() {
        _busyId = null;
        _selected.remove(r.id);
      });
      AppSnack.success(
        context,
        approve
            ? (status == 'approved' ? 'Leave approved.' : 'Approved.')
            : 'Leave rejected.',
        title: 'Done',
      );
      _refreshActive();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (e.response?.statusCode == 409 && code == 'invalid_state') {
        AppSnack.info(context, 'This request was just updated. Refreshing.');
        _refreshActive();
      } else if (e.response?.statusCode == 403) {
        AppSnack.error(context, 'You cannot decide this request.');
      } else {
        AppSnack.error(
          context,
          'Could not save the decision. Please try again.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not save the decision. Please try again.');
    }
  }

  Future<void> _reject(LeaveRequest r) async {
    final result = await showAppConfirm(
      context,
      title: 'Reject leave',
      message: '${r.employeeName ?? 'Employee'} · ${_dateLine(r)}',
      confirmLabel: 'Reject',
      danger: true,
      requireNote: true,
      noteLabel: 'Reason',
      noteHint: 'The employee will see this…',
    );
    if (result.confirmed) {
      await _decide(r, approve: false, note: result.note);
    }
  }

  // ── Day-4 bulk decide ─────────────────────────────────────────────────────────────
  bool get _allOnPageSelected =>
      _pendingLoaded.isNotEmpty &&
      _pendingLoaded.every((r) => _selected.contains(r.id));

  void _toggleSelectAll(bool? value) {
    setState(() {
      if (value == true) {
        _selected.addAll(_pendingLoaded.map((e) => e.id));
      } else {
        _selected.clear();
      }
    });
  }

  void _toggleOne(String id, bool? value) {
    setState(() {
      if (value == true) {
        _selected.add(id);
      } else {
        _selected.remove(id);
      }
    });
  }

  Future<void> _bulkApprove() async {
    final ids = _selectedIdsOnPage();
    if (ids.isEmpty) return;
    final result = await showAppConfirm(
      context,
      title: 'Approve ${ids.length} ${_reqWord(ids.length)}?',
      // The balance consequence is stated HERE, at the moment it is spent, rather
      // than as a banner on the queue: leave.js:995/1090 increment `used` on
      // approve and `closing` is GENERATED from it, so each approval debits a
      // quota this screen never displays. A persistent banner was tried and
      // starved the queue at 390px (D-326); the confirm costs no list height and
      // cannot be scrolled past.
      message:
          'The selected ${_reqWord(ids.length)} will be approved and the employees notified. '
          'Each approval deducts the days from that employee’s balance, which this '
          'queue does not show — open a profile to see it. '
          'A request that was already decided is skipped.',
      confirmLabel: 'Approve ${ids.length}',
    );
    if (!result.confirmed) return;
    await _runBulk(ids, approve: true, note: null);
  }

  Future<void> _bulkReject() async {
    final ids = _selectedIdsOnPage();
    if (ids.isEmpty) return;
    final result = await showAppConfirm(
      context,
      title: 'Reject ${ids.length} ${_reqWord(ids.length)}?',
      message:
          'The ${ids.length} selected ${_reqWord(ids.length)} will be rejected. '
          'Every employee will see the reason you enter below.',
      confirmLabel: 'Reject ${ids.length}',
      danger: true,
      requireNote: true,
      noteLabel: 'Reason',
      noteHint: 'The employees will see this…',
    );
    if (!result.confirmed) return;
    await _runBulk(ids, approve: false, note: result.note);
  }

  List<String> _selectedIdsOnPage() {
    final loaded = _pendingLoaded.map((e) => e.id).toSet();
    return _selected.where(loaded.contains).toList();
  }

  Future<void> _runBulk(
    List<String> ids, {
    required bool approve,
    String? note,
  }) async {
    if (_bulkBusy) return;
    setState(() => _bulkBusy = true);
    try {
      final res = await context.read<LeaveApi>().bulkDecide(
        ids: ids,
        approve: approve,
        note: note,
      );
      if (!mounted) return;
      setState(() {
        _bulkBusy = false;
        _selected.clear();
      });
      _showBulkSummary(res, approve: approve);
      _refreshActive();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _bulkBusy = false);
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (code == 'note_required_on_reject') {
        AppSnack.error(context, 'A reason is required to reject.');
      } else {
        AppSnack.error(
          context,
          'Could not apply the bulk action. Please try again.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _bulkBusy = false);
      AppSnack.error(
        context,
        'Could not apply the bulk action. Please try again.',
      );
    }
  }

  // A per-id result summary, NOT a single snackbar (Day-4 acceptance). Counts the clean rows + the
  // most common failure (a raced/already-decided row, an insufficient-balance approve, …).
  void _showBulkSummary(LeaveBulkResult res, {required bool approve}) {
    final verb = approve ? 'approved' : 'rejected';
    if (res.failed == 0) {
      AppSnack.success(
        context,
        '${res.ok} ${_reqWord(res.ok)} $verb.',
        title: 'Done',
      );
      return;
    }
    final reasons = <String, int>{};
    for (final row in res.rows.where((r) => !r.ok)) {
      reasons.update(
        _bulkErrorLabel(row.error),
        (n) => n + 1,
        ifAbsent: () => 1,
      );
    }
    final detail = reasons.entries.map((e) => '${e.value} ${e.key}').join(', ');
    AppSnack.warning(
      context,
      '${res.ok} $verb · ${res.failed} skipped ($detail).',
      title: 'Partly done',
    );
  }

  static String _bulkErrorLabel(String? code) => switch (code) {
    'invalid_state' => 'already decided',
    'cannot_approve_own_request' => 'your own request',
    'insufficient_balance' => 'insufficient balance',
    'request_not_found' => 'not found',
    _ => 'failed',
  };

  static String _reqWord(int n) => n == 1 ? 'request' : 'requests';

  void _refreshActive() {
    _loadFilterOptions();
    if (_tab == 0) {
      _pendingController.refresh();
    } else {
      _doneController.refresh();
    }
  }

  // ── formatting ──────────────────────────────────────────────────────────────────
  static String _ymd(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _days(double n) {
    final s = n == n.roundToDouble()
        ? n.toStringAsFixed(0)
        : n.toStringAsFixed(1);
    return '$s ${n == 1 ? 'day' : 'days'}';
  }

  String get _rangeLabel =>
      '${formatDate(_ymd(_fromDate))} - ${formatDate(_ymd(_toDate))}';

  String _dateLine(LeaveRequest r) {
    if (r.isHalfDay) {
      final s = (r.halfDaySession ?? '').toUpperCase();
      final suffix = (s == 'AM' || s == 'PM')
          ? ' - half day $s'
          : ' - half day';
      return '${formatDate(r.fromDate)}$suffix';
    }
    if (r.fromDate == r.toDate) return formatDate(r.fromDate);
    return '${formatDate(r.fromDate)} to ${formatDate(r.toDate)}';
  }

  Future<void> _pickDateRange() async {
    final picked = await showAttendanceDateRangeDialog(
      context: context,
      title: 'Leave request report range',
      firstDate: DateTime(2020),
      lastDate: DateTime(DateTime.now().year + 2, 12, 31),
      initialRange: DateTimeRange(start: _fromDate, end: _toDate),
    );
    if (picked == null) return;
    _applyDateRange(
      DateTimeRange(
        start: DateTime(
          picked.start.year,
          picked.start.month,
          picked.start.day,
        ),
        end: DateTime(picked.end.year, picked.end.month, picked.end.day),
      ),
    );
  }

  DateTimeRange get _defaultDateRange {
    final now = DateTime.now();
    return DateTimeRange(
      start: DateTime(now.year, now.month),
      end: DateTime(now.year, now.month + 1, 0),
    );
  }

  DateTimeRange _datePreset(String value) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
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
      _ => _defaultDateRange,
    };
  }

  bool _sameRange(DateTimeRange range) =>
      _ymd(range.start) == _ymd(_fromDate) && _ymd(range.end) == _ymd(_toDate);

  bool get _isDefaultDateRange => _sameRange(_defaultDateRange);

  String? get _dateFilterValue {
    if (_isDefaultDateRange) return null;
    for (final preset in const ['today', 'last_7_days', 'last_30_days']) {
      if (_sameRange(_datePreset(preset))) return preset;
    }
    return 'selected:${_ymd(_fromDate)}:${_ymd(_toDate)}';
  }

  void _applyDateRange(DateTimeRange range) {
    if (_sameRange(range)) return;
    setState(() {
      _fromDate = range.start;
      _toDate = range.end;
      _filterOptions = LeaveRequestFilterOptions.empty;
      _selected.clear();
    });
    _loadFilterOptions();
  }

  void _setDateFilter(String? value) {
    if (value == 'choose') {
      _pickDateRange();
      return;
    }
    if (value?.startsWith('selected:') == true) return;
    _applyDateRange(value == null ? _defaultDateRange : _datePreset(value));
  }

  void _setBranch(String? value) {
    if (value == _selectedBranchId) return;
    setState(() {
      _selectedBranchId = value;
      _selected.clear();
    });
  }

  void _setDepartment(String? value) {
    if (value == _selectedDepartmentId) return;
    setState(() {
      _selectedDepartmentId = value;
      _selected.clear();
    });
  }

  void _setDesignation(String? value) {
    if (value == _selectedDesignationId) return;
    setState(() {
      _selectedDesignationId = value;
      _selected.clear();
    });
  }

  void _setLeaveType(String? value) {
    if (value == _selectedLeaveTypeId) return;
    setState(() {
      _selectedLeaveTypeId = value;
      _selected.clear();
    });
  }

  void _setHalfDay(String? value) {
    if (value == _halfDayFilter) return;
    setState(() {
      _halfDayFilter = value;
      _selected.clear();
    });
  }

  void _setDoneStatus(String? value) {
    if (value == _doneStatus) return;
    setState(() {
      _doneStatus = value;
      _selected.clear();
    });
  }

  void _setEmpCodeFilter(String? value) {
    if (value == _fEmpCode) return;
    setState(() {
      _fEmpCode = value;
      _selected.clear();
    });
  }

  void _setNameFilter(String? value) {
    if (value == _fName) return;
    setState(() {
      _fName = value;
      _selected.clear();
    });
  }

  bool get _hasActiveConstraints =>
      _searchText.isNotEmpty ||
      _selectedBranchId != null ||
      _selectedDepartmentId != null ||
      _selectedDesignationId != null ||
      _selectedLeaveTypeId != null ||
      _halfDayFilter != null ||
      (_tab == 1 && _doneStatus != null) ||
      _fEmpCode != null ||
      _fName != null ||
      !_isDefaultDateRange;

  void _clearFiltersAndSearch() {
    if (!_hasActiveConstraints) return;
    _searchController.removeListener(_onSearchChanged);
    _searchController.clear();
    _searchController.addListener(_onSearchChanged);
    final defaults = _defaultDateRange;
    setState(() {
      _selectedBranchId = null;
      _selectedDepartmentId = null;
      _selectedDesignationId = null;
      _selectedLeaveTypeId = null;
      _halfDayFilter = null;
      _doneStatus = null;
      _fEmpCode = null;
      _fName = null;
      _fromDate = defaults.start;
      _toDate = defaults.end;
      _filterOptions = LeaveRequestFilterOptions.empty;
      _selected.clear();
    });
    _loadFilterOptions();
  }

  Future<void> _exportCsv() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await context.read<LeaveApi>().exportLeaveRequestsCsv(
        status: _tab == 0 ? 'pending' : _doneStatus,
        terminalOnly: _tab == 1,
        branchId: _isAdmin ? _selectedBranchId : null,
        departmentId: _selectedDepartmentId,
        designationId: _selectedDesignationId,
        from: _ymd(_fromDate),
        to: _ymd(_toDate),
        leaveTypeId: _selectedLeaveTypeId,
        isHalfDay: _selectedHalfDay,
        search: _searchText,
        empCode: _fEmpCode,
        name: _fName,
      );
      await saveBytes(
        name: 'leave-requests-${_ymd(_fromDate)}-to-${_ymd(_toDate)}',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (mounted) {
        AppSnack.success(context, 'Downloaded leave report for $_rangeLabel.');
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download report. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  // ── build ───────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'leave-queue',
      floatingActionButton: context.useDataTable
          ? null
          : FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasActiveConstraints ? _clearFiltersAndSearch : null,
              heroTag: 'leave-approval-filters',
            ),
      child: Builder(builder: _body),
    );
  }

  List<MapEntry<String, String>> _sortedOptions(Map<String, String> options) =>
      options.entries.toList()
        ..sort((left, right) => left.value.compareTo(right.value));

  /// One authoritative registry-filter set owns both desktop atomic headers
  /// and the single compact Filter FAB. The Pending workflow intentionally has
  /// no redundant Status funnel because its server scope is always pending.
  List<FilterSpec> _filterSpecs() => [
    if (_isAdmin)
      FilterSpec(
        label: 'Branch',
        allLabel: 'All branches',
        icon: Icons.apartment_rounded,
        value: _selectedBranchId,
        options: [
          for (final entry in _sortedOptions(_filterOptions.branches))
            AppSearchableItem<String?>(entry.key, entry.value),
        ],
        onChanged: _setBranch,
      ),
    FilterSpec(
      label: 'Department',
      allLabel: 'All departments',
      icon: Icons.account_tree_outlined,
      value: _selectedDepartmentId,
      options: [
        for (final entry in _sortedOptions(_filterOptions.departments))
          AppSearchableItem<String?>(entry.key, entry.value),
      ],
      onChanged: _setDepartment,
    ),
    FilterSpec(
      label: 'Designation',
      allLabel: 'All designations',
      icon: Icons.badge_outlined,
      value: _selectedDesignationId,
      options: [
        for (final entry in _sortedOptions(_filterOptions.designations))
          AppSearchableItem<String?>(entry.key, entry.value),
      ],
      onChanged: _setDesignation,
    ),
    FilterSpec(
      label: 'Leave type',
      allLabel: 'All leave types',
      icon: Icons.event_note_outlined,
      value: _selectedLeaveTypeId,
      options: [
        for (final entry in _sortedOptions(_filterOptions.leaveTypes))
          AppSearchableItem<String?>(entry.key, entry.value),
      ],
      onChanged: _setLeaveType,
    ),
    FilterSpec(
      label: 'From date',
      allLabel: 'This month',
      icon: Icons.date_range_rounded,
      value: _dateFilterValue,
      options: [
        const AppSearchableItem<String?>('today', 'Today'),
        const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
        const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
        if (_dateFilterValue?.startsWith('selected:') == true)
          AppSearchableItem<String?>(_dateFilterValue, _rangeLabel),
        const AppSearchableItem<String?>('choose', 'Choose date range...'),
      ],
      onChanged: _setDateFilter,
    ),
    FilterSpec(
      label: 'Half day',
      allLabel: 'All requests',
      icon: Icons.timelapse_outlined,
      value: _halfDayFilter,
      options: const [
        AppSearchableItem<String?>('true', 'Half day'),
        AppSearchableItem<String?>('false', 'Full day'),
      ],
      onChanged: _setHalfDay,
    ),
    if (_tab == 1)
      FilterSpec(
        label: 'Status',
        allLabel: 'All terminal statuses',
        icon: Icons.fact_check_outlined,
        value: _doneStatus,
        options: const [
          AppSearchableItem<String?>('approved', 'Approved'),
          AppSearchableItem<String?>('rejected', 'Rejected'),
          AppSearchableItem<String?>('cancelled', 'Cancelled'),
          AppSearchableItem<String?>('withdrawn', 'Withdrawn'),
        ],
        onChanged: _setDoneStatus,
      ),
  ];

  Map<int, FilterSpec> _tableColumnFilters() {
    final filtersByLabel = {
      for (final filter in _filterSpecs()) filter.label: filter,
    };
    return {
      2: ?filtersByLabel['Branch'],
      3: filtersByLabel['Department']!,
      4: filtersByLabel['Designation']!,
      5: filtersByLabel['Leave type']!,
      6: filtersByLabel['From date']!,
      9: filtersByLabel['Half day']!,
      if (_tab == 1) 12: filtersByLabel['Status']!,
    };
  }

  Widget _body(BuildContext context) {
    // A non-scrolling header block + a flexible PagedListView (which owns its own scroll + pull-to-
    // refresh + loading/empty/error states). The header stays put while the list scrolls.
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // The page-level gutter is the W4 workforce body contract, not
        // AttendanceContent's legacy 16/24 (which bands at 900). Handing
        // `horizontalPadding: 0` to the shell leaves AttendanceContent doing only
        // what it is still needed for — the max-width cap — while the inset itself
        // comes from `workforceHeaderPadding`, so the header and the list/table
        // below share one measured number. The bottom of that inset IS the gap to
        // the body, which is why the block no longer ends in a spacer SizedBox.
        AttendanceContent(
          horizontalPadding: 0,
          child: Padding(
            key: leaveApprovalHeaderKey,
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
                if (!context.useDataTable && _tab == 0) ...[
                  const SizedBox(height: AppSpacing.sm),
                  _bulkBar(context),
                ],
              ],
            ),
          ),
        ),
        Expanded(child: context.useDataTable ? _table(context) : _list()),
      ],
    );
  }

  Widget _table(BuildContext context) {
    if (_tab == 1) return _doneTable(context);
    return AppPagedDataTable<LeaveRequest>(
      key: const ValueKey('leave-pending-table'),
      controller: _pendingController,
      refreshKey: 'pending|$_refreshKey',
      pageSize: 50,
      // The table shell's outer gutter IS the page gutter under the header — it
      // must be the same W4 number, not the shell's legacy 24px default.
      padding: context.workforceBodyPadding,
      minTableWidth: 1960,
      fetch: _fetchPendingTable,
      columnFilters: _tableColumnFilters(),
      controlBand: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _filterRow(),
          if (_pendingLoaded.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            _bulkBar(context),
          ],
        ],
      ),
      emptyBuilder: (_) => _empty(pending: true, embedded: true),
      columns: [
        // Identity columns carry per-column contains funnels (16-Jul-2026
        // owner order) — same trigger visual as the value-set funnels.
        appTableTextFilteredColumn(
          const DataColumn(label: Text('EMP CODE')),
          label: 'Emp code',
          value: _fEmpCode,
          onChanged: _setEmpCodeFilter,
        ),
        appTableTextFilteredColumn(
          const DataColumn(label: Text('EMPLOYEE')),
          label: 'Employee',
          value: _fName,
          onChanged: _setNameFilter,
        ),
        const DataColumn(label: Text('BRANCH')),
        const DataColumn(label: Text('DEPARTMENT')),
        const DataColumn(label: Text('DESIGNATION')),
        const DataColumn(label: Text('LEAVE TYPE')),
        const DataColumn(label: Text('FROM')),
        const DataColumn(label: Text('TO')),
        const DataColumn(label: Text('DURATION'), numeric: true),
        const DataColumn(label: Text('HALF DAY')),
        const DataColumn(label: Text('SESSION')),
        const DataColumn(label: Text('REASON')),
        const DataColumn(label: Text('STATUS')),
        const DataColumn(label: Text('SELECT')),
        const DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (context, request, _) =>
          _leaveTableCells(context, request, selectable: true),
    );
  }

  Widget _doneTable(BuildContext context) {
    return AppPagedDataTable<LeaveRequest>(
      key: const ValueKey('leave-done-table'),
      controller: _doneController,
      refreshKey: 'done|$_refreshKey',
      pageSize: 50,
      // Same page gutter as the Pending table and the header above it.
      padding: context.workforceBodyPadding,
      minTableWidth: 1960,
      fetch: _fetchDone,
      columnFilters: _tableColumnFilters(),
      controlBand: _filterRow(),
      emptyBuilder: (_) => _empty(pending: false, embedded: true),
      columns: [
        // Identity columns carry per-column contains funnels (16-Jul-2026
        // owner order) — same trigger visual as the value-set funnels.
        appTableTextFilteredColumn(
          const DataColumn(label: Text('EMP CODE')),
          label: 'Emp code',
          value: _fEmpCode,
          onChanged: _setEmpCodeFilter,
        ),
        appTableTextFilteredColumn(
          const DataColumn(label: Text('EMPLOYEE')),
          label: 'Employee',
          value: _fName,
          onChanged: _setNameFilter,
        ),
        const DataColumn(label: Text('BRANCH')),
        const DataColumn(label: Text('DEPARTMENT')),
        const DataColumn(label: Text('DESIGNATION')),
        const DataColumn(label: Text('LEAVE TYPE')),
        const DataColumn(label: Text('FROM')),
        const DataColumn(label: Text('TO')),
        const DataColumn(label: Text('DURATION'), numeric: true),
        const DataColumn(label: Text('HALF DAY')),
        const DataColumn(label: Text('SESSION')),
        const DataColumn(label: Text('REASON')),
        const DataColumn(label: Text('STATUS')),
        const DataColumn(label: Text('DECISION NOTE')),
        const DataColumn(label: Text('DECIDED')),
        const DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (context, request, _) =>
          _leaveTableCells(context, request, selectable: false),
    );
  }

  Widget _list() {
    // The list carries the SAME page gutter as the header (W4 body contract): the
    // enclosing AttendanceContent only caps the width, the inset is spent here so
    // the card edge lines up with the header edge at every band. No top inset —
    // the header's bottom gap already separates the first card from the toolbar.
    final pad = context.workforceBodyPadding;
    if (_tab == 0) {
      return AttendanceContent(
        horizontalPadding: 0,
        child: PagedListView<LeaveRequest>(
          key: const ValueKey('leave-pending'),
          controller: _pendingController,
          refreshKey: 'pending|$_refreshKey',
          fetch: _fetchPending,
          padding: pad,
          onItemsChanged: _onPendingItems,
          onTotalChanged: (t) {
            if (mounted && t != _pendingTotal) {
              setState(() => _pendingTotal = t);
            }
          },
          emptyBuilder: (_) => _empty(pending: true),
          itemBuilder: (context, r, _) => _card(context, r, selectable: true),
        ),
      );
    }
    return AttendanceContent(
      horizontalPadding: 0,
      child: PagedListView<LeaveRequest>(
        key: const ValueKey('leave-done'),
        controller: _doneController,
        refreshKey: 'done|$_refreshKey',
        fetch: _fetchDone,
        padding: pad,
        emptyBuilder: (_) => _empty(pending: false),
        itemBuilder: (context, r, _) => _card(context, r, selectable: false),
      ),
    );
  }

  Widget _pageHeader() => AttendancePageHeader(
    icon: Icons.event_available_outlined,
    title: 'Leave requests',
  );

  // The ONE shared filter toolbar: search + branch (admin) + date-range and Download as
  // right-aligned actions — same one-row treatment as the Call report (the reference).
  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search employee name, code, or reason',
    filters: _filterSpecs(),
    externalCompactFilterTrigger: true,
    actions: [
      AppButton(
        label: _exporting ? 'Preparing…' : 'Download',
        icon: Icons.download_rounded,
        variant: AppButtonVariant.secondary,
        loading: _exporting,
        onPressed: _exporting ? null : _exportCsv,
      ),
    ],
  );

  Widget _tabs() {
    return LayoutBuilder(
      builder: (context, constraints) {
        final tabs = [
          _tabChip(
            context,
            label: 'Pending',
            count: _pendingTotal,
            idx: 0,
            color: AppColors.warning,
            icon: Icons.pending_actions_rounded,
          ),
          _tabChip(
            context,
            label: 'Done',
            count: null,
            idx: 1,
            color: AppColors.success,
            icon: Icons.task_alt_rounded,
          ),
        ];
        if (constraints.maxWidth < 560) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              tabs[0],
              const SizedBox(height: AppSpacing.sm),
              tabs[1],
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: tabs[0]),
            const SizedBox(width: AppSpacing.md),
            Expanded(child: tabs[1]),
          ],
        );
      },
    );
  }

  Widget _tabChip(
    BuildContext context, {
    required String label,
    required int? count,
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
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          if (_tab == idx) return;
          setState(() {
            _tab = idx;
            _filterOptions = LeaveRequestFilterOptions.empty;
            _selected.clear();
          });
          _loadFilterOptions();
        },
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: AnimatedContainer(
          duration: AppDuration.hover,
          height: 76,
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          decoration: context.isHrmsClay
              ? context.hrmsClay.raisedDecoration(
                  accent: active ? color : null,
                  compact: !active,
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
                  color: color.withValues(alpha: active ? 0.18 : 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(icon, size: 20, color: color),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      count == null ? label : '$count',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: active ? color : colors.textPrimary,
                        fontSize: count == null
                            ? 15
                            : context.prominentValueSize,
                        height: 1,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    if (count != null) ...[
                      const SizedBox(height: 5),
                      Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: active ? color : colors.textSecondary,
                          fontSize: 12,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // The Day-4 select-all + bulk action bar — Pending tab only. Hidden until a page has rows; the
  // bulk buttons enable only with a selection. Single-tier, so the labels are plain Approve/Reject.
  Widget _bulkBar(BuildContext context) {
    if (_pendingLoaded.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    final selectedCount = _selectedIdsOnPage().length;
    final hasSelection = selectedCount > 0;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.xs,
      ),
      decoration: context.isHrmsClay
          ? context.hrmsClay.recessedDecoration(radius: AppRadius.md)
          : BoxDecoration(
              color: colors.surfaceMuted.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: colors.softBorder),
            ),
      child: Row(
        children: [
          Checkbox(
            value: _allOnPageSelected ? true : (hasSelection ? null : false),
            tristate: true,
            onChanged: _bulkBusy ? null : _toggleSelectAll,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              hasSelection
                  ? '$selectedCount selected'
                  : 'Select all on this page',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (hasSelection) ...[
            AppButton(
              label: 'Reject $selectedCount',
              icon: Icons.close_rounded,
              variant: AppButtonVariant.danger,
              loading: _bulkBusy,
              onPressed: _bulkBusy ? null : _bulkReject,
            ),
            const SizedBox(width: AppSpacing.sm),
            AppButton(
              label: 'Approve $selectedCount',
              icon: Icons.check_rounded,
              loading: _bulkBusy,
              onPressed: _bulkBusy ? null : _bulkApprove,
            ),
          ],
        ],
      ),
    );
  }

  Widget _empty({required bool pending, bool embedded = false}) {
    if (_hasActiveConstraints) {
      return Padding(
        padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
        child: EmptyState(
          embedded: embedded,
          title: 'No matching requests',
          message: 'Try a different search or clear the selected filters.',
          actionLabel: 'Clear filters & search',
          onAction: _clearFiltersAndSearch,
        ),
      );
    }
    final (title, msg) = pending
        ? (
            'No pending requests',
            'New leave requests will appear here for review.',
          )
        : (
            'Nothing decided yet',
            'Approved, rejected, cancelled and withdrawn requests are listed here.',
          );
    return Padding(
      padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
      child: EmptyState(embedded: embedded, title: title, message: msg),
    );
  }

  List<DataCell> _leaveTableCells(
    BuildContext context,
    LeaveRequest request, {
    required bool selectable,
  }) {
    final statusStyle = _LeaveStatusStyle.of(request.status, context.colors);
    final common = <DataCell>[
      DataCell(Text(_tableValue(request.employeeCode))),
      DataCell(_tableText(request.employeeName, maxWidth: 180)),
      DataCell(_tableText(request.branchName, maxWidth: 150)),
      DataCell(_tableText(request.departmentName, maxWidth: 150)),
      DataCell(_tableText(request.designationName, maxWidth: 150)),
      DataCell(_tableText(request.leaveTypeName, maxWidth: 170)),
      DataCell(Text(formatDate(request.fromDate))),
      DataCell(Text(formatDate(request.toDate))),
      DataCell(Text(_days(request.totalDays))),
      DataCell(Text(request.isHalfDay ? 'Yes' : 'No')),
      DataCell(
        Text(
          request.isHalfDay && (request.halfDaySession ?? '').trim().isNotEmpty
              ? request.halfDaySession!.trim().toUpperCase()
              : '—',
        ),
      ),
      DataCell(_tableText(request.reason, maxWidth: 220)),
      DataCell(
        AppChip(
          label: statusStyle.label,
          variant: statusStyle.variant,
          dense: true,
        ),
      ),
    ];
    if (selectable) {
      final actionable =
          request.isPending && (_myId == null || request.userId != _myId);
      return [
        ...common,
        DataCell(
          Checkbox(
            value: _selected.contains(request.id),
            onChanged: actionable && !_bulkBusy
                ? (value) => _toggleOne(request.id, value)
                : null,
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
        ),
        DataCell(_leaveTableActions(context, request, actionable: actionable)),
      ];
    }
    return [
      ...common,
      DataCell(_tableText(request.rejectedReason, maxWidth: 220)),
      DataCell(
        Text(
          request.approvedAt == null ? '—' : formatDateTime(request.approvedAt),
        ),
      ),
      DataCell(_leaveTableActions(context, request, actionable: false)),
    ];
  }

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

  Widget _leaveTableActions(
    BuildContext context,
    LeaveRequest request, {
    required bool actionable,
  }) {
    if (_busyId == request.id) {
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
          label: 'View leave request',
          icon: Icons.visibility_outlined,
          variant: AppButtonVariant.tertiary,
          forceIconOnly: true,
          onPressed: () => context.push('/app/leave/${request.id}'),
        ),
        if (actionable) ...[
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Reject leave',
            icon: Icons.close_rounded,
            variant: AppButtonVariant.danger,
            forceIconOnly: true,
            onPressed: () => _reject(request),
          ),
          const SizedBox(width: AppSpacing.xs),
          AppButton(
            label: 'Approve leave',
            icon: Icons.check_rounded,
            forceIconOnly: true,
            onPressed: () => _decide(request, approve: true),
          ),
        ],
      ],
    );
  }

  Widget _card(
    BuildContext context,
    LeaveRequest r, {
    required bool selectable,
  }) {
    final style = _LeaveStatusStyle.of(r.status, context.colors);
    final busy = _busyId == r.id;
    // Defence in depth: the server already excludes the viewer's own requests (exclude_self), so a
    // self row should never appear — but never offer actions on one if it somehow does.
    final actionable =
        !busy && r.isPending && (_myId == null || r.userId != _myId);
    final selected = _selected.contains(r.id);
    final colors = context.colors;

    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(
              accent: selected ? AppColors.primary : style.color,
            )
          : BoxDecoration(
              gradient: colors.isDark ? null : AppGradients.surfaceSheen,
              color: colors.isDark ? colors.surface : null,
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
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (selectable && actionable) ...[
                      Checkbox(
                        value: selected,
                        onChanged: _bulkBusy
                            ? null
                            : (v) => _toggleOne(r.id, v),
                        visualDensity: VisualDensity.compact,
                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      const SizedBox(width: AppSpacing.xs),
                    ],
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
                                  r.employeeName ?? 'Employee',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    color: colors.textPrimary,
                                    fontSize: 15,
                                    fontWeight: FontWeight.w800,
                                  ),
                                ),
                              ),
                              if ((r.employeeCode ?? '').trim().isNotEmpty) ...[
                                const SizedBox(width: AppSpacing.sm),
                                EmployeeCodeChip(r.employeeCode, dense: true),
                              ],
                            ],
                          ),
                          Text(
                            r.leaveTypeName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    AppChip(label: style.label, variant: style.variant),
                  ],
                ),
                _metadataPills(r),
                const SizedBox(height: AppSpacing.md),
                _detailGrid([
                  (label: 'Leave', value: r.leaveTypeName),
                  (label: 'Dates', value: _dateLine(r)),
                  (label: 'Duration', value: _days(r.totalDays)),
                  if ((r.reason ?? '').trim().isNotEmpty)
                    (label: 'Reason', value: r.reason!.trim()),
                  if (r.isTerminal &&
                      (r.rejectedReason ?? '').trim().isNotEmpty)
                    (label: 'Decision note', value: r.rejectedReason!.trim()),
                ]),
                if (actionable) ...[
                  const SizedBox(height: AppSpacing.md),
                  Row(
                    children: [
                      Expanded(
                        child: AppButton(
                          label: 'Reject',
                          icon: Icons.close_rounded,
                          variant: AppButtonVariant.danger,
                          keepLabelOnMobile: true,
                          onPressed: () => _reject(r),
                        ),
                      ),
                      const SizedBox(width: AppSpacing.sm),
                      Expanded(
                        child: AppButton(
                          label: 'Approve',
                          icon: Icons.check_rounded,
                          keepLabelOnMobile: true,
                          onPressed: () => _decide(r, approve: true),
                        ),
                      ),
                    ],
                  ),
                ],
                if (busy) ...[
                  const SizedBox(height: AppSpacing.md),
                  const Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _metadataPills(LeaveRequest r) {
    final code = (r.employeeCode ?? '').trim();
    final branch = (r.branchName ?? '').trim();
    final items = <({IconData icon, String label})>[
      (
        icon: Icons.badge_outlined,
        label: code.isEmpty ? 'Code not set' : 'Code $code',
      ),
      (
        icon: Icons.apartment_outlined,
        label: branch.isEmpty ? 'Branch not set' : branch,
      ),
      if ((r.departmentName ?? '').trim().isNotEmpty)
        (icon: Icons.account_tree_outlined, label: r.departmentName!.trim()),
      if ((r.designationName ?? '').trim().isNotEmpty)
        (icon: Icons.work_outline_rounded, label: r.designationName!.trim()),
    ];
    final colors = context.colors;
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
                color: colors.surfaceMuted.withValues(alpha: 0.72),
                borderRadius: BorderRadius.circular(AppRadius.pill),
                border: Border.all(color: colors.softBorder),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(item.icon, size: 13, color: colors.textSecondary),
                  const SizedBox(width: 5),
                  // Flexible so a long branch/department name ellipsizes inside
                  // the pill instead of overflowing it at phone widths (§1.2).
                  Flexible(
                    child: Text(
                      item.label,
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
                child: _detailItem(item.label, item.value),
              ),
          ],
        );
      },
    );
  }

  Widget _detailItem(String label, String value) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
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

/// Leave `status` → accent colour (card stripe) + label + the shared [AppChip]
/// variant, mirroring the history page's helper so both surfaces render the
/// SAME centralized status pill.
class _LeaveStatusStyle {
  const _LeaveStatusStyle(this.color, this.label, this.variant);
  final Color color;
  final String label;
  final AppChipVariant variant;

  static _LeaveStatusStyle of(String status, AppPalette colors) {
    switch (status) {
      case 'pending':
        return const _LeaveStatusStyle(
          AppColors.warning,
          'Pending',
          AppChipVariant.warning,
        );
      case 'approved':
        return const _LeaveStatusStyle(
          AppColors.success,
          'Approved',
          AppChipVariant.success,
        );
      case 'rejected':
        return const _LeaveStatusStyle(
          AppColors.error,
          'Rejected',
          AppChipVariant.danger,
        );
      case 'cancelled':
        return _LeaveStatusStyle(
          colors.textSecondary,
          'Cancelled',
          AppChipVariant.neutral,
        );
      case 'withdrawn':
        return _LeaveStatusStyle(
          colors.textSecondary,
          'Withdrawn',
          AppChipVariant.neutral,
        );
      default:
        return _LeaveStatusStyle(
          colors.textSecondary,
          'Processing',
          AppChipVariant.neutral,
        );
    }
  }
}
