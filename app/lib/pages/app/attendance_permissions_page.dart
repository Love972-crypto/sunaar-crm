import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/attendance_permission.dart';
import '../../models/branch.dart';
import '../../services/attendance_permissions_api.dart';
import '../../services/branch_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_permissions_widgets.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import 'app_shell.dart';

/// The page header block — title + filter toolbar — that carries the page-level
/// W4 gutter (`context.workforceHeaderPadding`). Tests read the inset through
/// this key.
const Key attendancePermissionsHeaderKey = ValueKey<String>(
  'attendance-permissions-header',
);

/// What sits under that header — the desktop matrix, the mobile card list or the
/// empty state — at the SAME gutter (`context.workforceBodyPadding`). The header
/// already spent the body's top pad, so this block opens at 0.
const Key attendancePermissionsBodyKey = ValueKey<String>(
  'attendance-permissions-body',
);

/// AttendancePermissionsPage (HRMS Phase 4 · Day 1 · §5.7, item 13) — the
/// per-employee punch-control matrix: Mobile Attendance / Geofencing toggles
/// + the biometric-registered state + attendance method,
/// per in-scope employee, over the global baseline defaults.
///
/// It consumes the Day-1 backend (`GET /v1/attendance/permissions`,
/// `PATCH …/:userId`) via [AttendancePermissionsApi]. The ABSENCE of an override
/// row is the baseline (today's behaviour) — the backend COALESCEs each flag to
/// the migration default, so a never-touched employee shows the baseline and
/// still punches exactly as today.
///
/// Layout splits on width (mobile-no-horizontal-scroll lock, R19):
///   • ≥1024 (large screen): frozen atomic identity columns (emp code, employee name,
///     branch name) + one switch cell per control, scrolled horizontally INSIDE a bounded grid, with a shared
///     vertical scroll controller syncing the frozen column to the grid (the
///     attendance_register_page matrix anatomy).
///   • <1024 (phone/tablet/small window): a per-employee CARD with labelled switch
///     rows — there is NO page-level horizontal scroll.
///
/// Admin/super_admin get a Branch picker (default = all branches, server-merged);
/// a manager is force-scoped server-side (picker hidden). Turning Mobile
/// Attendance OFF routes through the shared [showAppConfirm] with consequence copy
/// ("… will no longer be able to punch from mobile"), since it makes that
/// employee's mobile punch 403.
///
/// Page gutter: the W5/W4 workforce body contract (`D-401`) —
/// [ResponsiveContext.workforceHeaderPadding] on the header block and
/// [ResponsiveContext.workforceBodyPadding] on everything under it. Figma
/// Attendance permissions Desktop `98:714` / DARK `103:2621`, Tablet `101:1862`,
/// Mobile `102:2200` / DARK `103:3532`: 28 across and 24 down at gap 16 on
/// tablet+desktop, 16/16 at gap 12 on mobile. Banded by `anvBandFor` (edges 600
/// and 1024), NOT by `Responsive` (edge 900): the page used to inherit
/// [AttendanceContent]'s app-wide `isCompact ? 16 : 24`, so a 700px window took a
/// phone's 16 and a 1000px window a desktop's 24 — both wrong against a contract
/// that asks for 28 at each.
class AttendancePermissionsPage extends StatefulWidget {
  const AttendancePermissionsPage({super.key});

  @override
  State<AttendancePermissionsPage> createState() =>
      _AttendancePermissionsPageState();
}

class _AttendancePermissionsPageState extends State<AttendancePermissionsPage> {
  static const int _pageSize = 50;

  List<AttendancePermissionRow> _rows = const [];
  bool _loading = true;
  String? _error;
  String? _errorCode;
  bool _didInit = false;

  final TextEditingController _searchController = TextEditingController();
  final ScrollController _pageScroll = ScrollController();
  List<Branch> _branches = const [];
  String? _selectedBranchId;
  int _visibleCount = _pageSize;

  bool _isAdmin = false; // super_admin / admin → may pick a branch
  String? _expandedUserId; // mobile: which employee card is expanded
  final Set<String> _saving =
      {}; // user ids with an in-flight PATCH (busy-gate)

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
    _pageScroll.addListener(_onPageScroll);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final role = context.read<AppState>().currentUser?.role ?? '';
    _isAdmin = role == 'super_admin' || role == 'admin';
    _loadBranches();
    _fetch();
  }

  @override
  void dispose() {
    _pageScroll
      ..removeListener(_onPageScroll)
      ..dispose();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (!mounted) return;
    setState(_resetVisibleWindow);
    _jumpPageScrollToTop();
  }

  void _onPageScroll() {
    if (!_pageScroll.hasClients) return;
    if (_pageScroll.position.extentAfter > 400) return;
    _growVisibleWindow(_filteredRows.length);
  }

  void _resetVisibleWindow() {
    _visibleCount = _pageSize;
    _expandedUserId = null;
  }

  void _jumpPageScrollToTop() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_pageScroll.hasClients) return;
      _pageScroll.jumpTo(0);
    });
  }

  void _growVisibleWindow(int total) {
    if (!mounted) return;
    if (_visibleCount >= total) return;
    setState(() {
      _visibleCount = math.min(_visibleCount + _pageSize, total);
    });
  }

  List<AttendancePermissionRow> _visibleRows(
    List<AttendancePermissionRow> rows,
  ) {
    final end = math.min(_visibleCount, rows.length);
    return rows.take(end).toList(growable: false);
  }

  // ── data ────────────────────────────────────────────────────────────────────
  Future<void> _loadBranches() async {
    if (!_isAdmin) return;
    try {
      final branches = await context.read<BranchApi>().listAll(active: true);
      if (!mounted) return;
      setState(() => _branches = branches);
    } catch (_) {
      // The matrix still works with "All branches"; the picker is a convenience.
    }
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
      _errorCode = null;
    });
    try {
      final matrix = await context.read<AttendancePermissionsApi>().list(
        branchId: _isAdmin ? _selectedBranchId : null,
      );
      if (!mounted) return;
      setState(() {
        _rows = matrix.rows;
        _loading = false;
        _resetVisibleWindow();
      });
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      setState(() {
        _loading = false;
        _errorCode = code;
        _error = switch (code) {
          'no_branch_assigned' =>
            'You are not assigned to a branch yet. Ask your admin to set your branch.',
          'not_migrated' =>
            'Attendance permissions are not enabled yet. Ask your admin to finish setup.',
          _ =>
            e.type == DioExceptionType.connectionError
                ? 'Could not reach the server. Check your connection and retry.'
                : 'Could not load permissions. Please try again.',
        };
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load permissions. Please try again.';
      });
    }
  }

  void _onPickBranch(String? id) {
    if (id == _selectedBranchId) return;
    setState(() {
      _selectedBranchId = id;
      _resetVisibleWindow();
    });
    _jumpPageScrollToTop();
    _fetch();
  }

  // ── a single flag change (changed-fields-only PATCH, optimistic + revert) ──────
  Future<void> _toggle(
    AttendancePermissionRow row,
    AttendancePermissionField field,
    bool next,
  ) async {
    if (field == AttendancePermissionField.biometricRegistered) return;
    if (_saving.contains(row.userId)) return;

    // Mobile Attendance OFF locks the employee out of mobile punching → confirm
    // with the human consequence (R12) BEFORE the call.
    if (field == AttendancePermissionField.mobileAttendance && next == false) {
      final who = row.name.trim().isEmpty ? 'This employee' : row.name.trim();
      final result = await showAppConfirm(
        context,
        title: 'Turn off mobile attendance?',
        message:
            '$who will no longer be able to punch in or out from the mobile app. '
            'Biometric or web punches (if enabled) still work. You can turn this back on anytime.',
        confirmLabel: 'Turn off',
        danger: true,
        icon: Icons.phonelink_erase_rounded,
      );
      if (!result.confirmed) return; // dismissed → leave the switch as-is
    }
    if (!mounted) return;

    setState(() => _saving.add(row.userId));
    try {
      final settings = await context.read<AttendancePermissionsApi>().patch(
        row.userId,
        mobileAttendance: field == AttendancePermissionField.mobileAttendance
            ? next
            : null,
        geofencing: field == AttendancePermissionField.geofencing ? next : null,
        biometricRegistered:
            field == AttendancePermissionField.biometricRegistered
            ? next
            : null,
      );
      if (!mounted) return;
      setState(() {
        _saving.remove(row.userId);
        final i = _rows.indexWhere((r) => r.userId == row.userId);
        if (i >= 0) _rows[i] = _rows[i].merge(settings);
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving.remove(row.userId));
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == 'out_of_scope'
            ? 'That employee is in another branch.'
            : 'Could not save the change. Please try again.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving.remove(row.userId));
      AppSnack.error(context, 'Could not save the change. Please try again.');
    }
  }

  // ── client filter ─────────────────────────────────────────────────────────────
  String get _searchText => _searchController.text.trim();

  List<AttendancePermissionRow> get _filteredRows {
    final q = _searchText.toLowerCase();
    if (q.isEmpty) return _rows;
    return _rows.where((r) {
      final haystack = [
        r.name,
        r.empCode,
        r.branchName,
      ].join(' ').toLowerCase();
      return haystack.contains(q);
    }).toList();
  }

  // ── build ────────────────────────────────────────────────────────────────────
  @override
  Widget build(BuildContext context) {
    return AppShell(activeNav: 'attendance-permissions', child: _body());
  }

  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Branch',
      allLabel: 'All branches',
      icon: Icons.apartment_outlined,
      value: _selectedBranchId,
      options: [
        for (final b in _branches) AppSearchableItem<String?>(b.id, b.name),
      ],
      onChanged: _onPickBranch,
    ),
  ];

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return _errorCode == 'no_branch_assigned'
          ? AttendancePermissionsNoBranchState(message: _error)
          : AppErrorState(message: _error!, onRetry: _fetch);
    }

    final useDataTable = context.useDataTable;
    final scrollBody = RefreshIndicator(
      onRefresh: _fetch,
      child: ListView(
        controller: _pageScroll,
        physics: const AlwaysScrollableScrollPhysics(),
        // The page's own vertical pad now lives on the header/body blocks
        // (`D-401`), so the scroll view keeps ONLY the floating-filter
        // clearance — that 72 is FAB anatomy, not the body gutter.
        padding: EdgeInsets.only(
          bottom: !context.useDataTable && _isAdmin ? 72 : 0,
        ),
        children: [
          // `AttendanceContent` keeps the centred content cap; the gutter is
          // handed over (`horizontalPadding: 0`) so the header and the body
          // share ONE banded inset instead of layering the contract's gutter
          // on top of the legacy `isCompact ? 16 : 24`.
          AttendanceContent(
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  key: attendancePermissionsHeaderKey,
                  padding: context.workforceHeaderPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _pageHeader(),
                      const SizedBox(height: AppSpacing.md),
                      _filterRow(),
                    ],
                  ),
                ),
                Padding(
                  key: attendancePermissionsBodyKey,
                  padding: context.workforceBodyPadding,
                  child: _content(useDataTable),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (context.useDataTable || !_isAdmin) return scrollBody;

    return Stack(
      children: [
        scrollBody,
        Positioned(
          right: AppSpacing.lg,
          bottom: AppSpacing.lg,
          child: FilterFab(
            filters: _filterSpecs(),
            heroTag: 'attendance-permissions-filter-fab',
          ),
        ),
      ],
    );
  }

  Widget _pageHeader() => const AttendancePageHeader(
    icon: Icons.fingerprint_rounded,
    title: 'Attendance permissions',
  );

  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search emp code, name, branch...',
    filters: !context.useDataTable || !_isAdmin ? const [] : _filterSpecs(),
  );

  Widget _content(bool useDataTable) {
    if (_rows.isEmpty) return _emptyState(searchActive: false);
    final rows = _filteredRows;
    if (rows.isEmpty) return _emptyState(searchActive: true);
    final visibleRows = _visibleRows(rows);
    return useDataTable
        ? _desktopMatrix(visibleRows, totalRows: rows.length)
        : _mobileList(visibleRows);
  }

  Widget _emptyState({required bool searchActive}) {
    return AttendancePermissionsEmptyState(
      searchActive: searchActive,
      onClearSearch: searchActive
          ? () {
              _searchController.clear();
              setState(_resetVisibleWindow);
              _jumpPageScrollToTop();
            }
          : null,
    );
  }

  // ── desktop: frozen first column + scrollable control grid ─────────────────────
  Widget _desktopMatrix(
    List<AttendancePermissionRow> rows, {
    required int totalRows,
  }) {
    return AttendancePermissionsDesktopMatrix(
      rows: rows,
      hasMore: rows.length < totalRows,
      onNearEnd: () => _growVisibleWindow(totalRows),
      saving: _saving,
      onToggle: _toggle,
    );
  }

  // ── mobile: per-employee card with labelled switch rows (NO horizontal scroll) ──
  Widget _mobileList(List<AttendancePermissionRow> rows) {
    return AttendancePermissionsMobileList(
      rows: rows,
      saving: _saving,
      expandedUserId: _expandedUserId,
      onExpandedChanged: (id) => setState(() => _expandedUserId = id),
      onToggle: _toggle,
    );
  }
}
