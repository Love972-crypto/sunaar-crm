import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/department.dart';
import '../../models/designation.dart';
import '../../models/managed_user.dart';
import '../../models/shift.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../widgets/anv_employee_card.dart';
import '../../widgets/anv_paged_table.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';
import 'sheets.dart';
import 'user_role_ui.dart';

/// User management list (apptask Day-27 T1) — every teammate in the workspace with
/// name · role · status · contact, search, invite, and the full set of mandatory
/// states. Admin/super_admin/manager read; admin/super_admin invite + edit.
/// Data: `GET /v1/users`.
typedef UsersCsvSaver = Future<void> Function(Uint8List bytes);

/// The page body's own box and the header inside it, so a test can read the
/// band gutter each was given rather than its position on screen (`D-392`).
const Key usersBodyKey = ValueKey<String>('users-body');
const Key usersHeaderKey = ValueKey<String>('users-header');

class UsersPage extends StatefulWidget {
  const UsersPage({super.key, this.csvSaver});

  /// Test seam for verifying the complete CSV payload without invoking a
  /// platform file picker. Production leaves this null and uses [saveBytes].
  final UsersCsvSaver? csvSaver;

  @override
  State<UsersPage> createState() => _UsersPageState();
}

class _UsersPageState extends State<UsersPage> {
  final _searchController = TextEditingController();
  final _tableController = PagedListController();
  Timer? _debounce;

  // Both the compact directory and the desktop register are genuinely server
  // paged in 50-row windows. CSV export independently walks 200-row API pages.
  static const int _pageSize = 50;
  int _total = 0;
  String _search = '';
  bool _didInit = false;

  // Directory filters (T4) — independent AND filters; options loaded once.
  String? _fRole;
  String? _fBranch;
  String? _fDept;
  String? _fDesig;
  String? _fShift;
  String? _fStatus;
  // Per-column identity funnels (desktop table headers; contains-match,
  // applied server-side). Compact widths cover the same fields via search.
  String? _fEmpCode;
  String? _fName;
  String? _fEmail;
  String? _fMobile;
  List<Branch> _branches = const [];
  List<Department> _departments = const [];
  List<Designation> _designations = const [];
  List<Shift> _shifts = const [];
  bool _exporting = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didInit) {
      _didInit = true;
      _loadFilterOptions();
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _tableController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? e.response!.data['error']?.toString()
        : null;
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'You don\'t have access to user management.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load users. Please try again.';
  }

  void _onSearchChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      setState(() => _search = v);
      _reloadVisibleMode();
    });
  }

  Future<void> _loadFilterOptions() async {
    // The server owns catalogue completeness and manager branch scoping. Tolerate
    // a missing provider (for example a narrow render test): the list still works.
    final UserApi api;
    try {
      api = context.read<UserApi>();
    } catch (_) {
      return;
    }
    try {
      final options = await api.filterOptions();
      if (!mounted) return;
      setState(() {
        _branches = options.branches;
        _departments = options.departments;
        _designations = options.designations;
        _shifts = options.shifts;
      });
    } catch (_) {
      // A catalogue failure must not prevent the employee register from loading.
    }
  }

  bool get _hasFilters =>
      _fRole != null ||
      _fBranch != null ||
      _fDept != null ||
      _fDesig != null ||
      _fShift != null ||
      _fStatus != null ||
      _fEmpCode != null ||
      _fName != null ||
      _fEmail != null ||
      _fMobile != null;

  void _clearFilters() {
    setState(() {
      _fRole = null;
      _fBranch = null;
      _fDept = null;
      _fDesig = null;
      _fShift = null;
      _fStatus = null;
      _fEmpCode = null;
      _fName = null;
      _fEmail = null;
      _fMobile = null;
    });
    _reloadVisibleMode();
  }

  void _reloadVisibleMode() => _tableController.refresh();

  Future<void> _exportCsv() async {
    if (_exporting || _total <= 0) return;
    setState(() => _exporting = true);
    try {
      final rows = await _loadAllExportRows();
      final bytes = Uint8List.fromList(utf8.encode(_buildCsv(rows)));
      final testSaver = widget.csvSaver;
      if (testSaver != null) {
        await testSaver(bytes);
      } else {
        await saveBytes(
          name: 'employees',
          bytes: bytes,
          ext: 'csv',
          mime: 'text/csv',
        );
      }
      if (mounted) {
        final n = rows.length;
        AppSnack.success(
          context,
          'Exported all $n matching ${n == 1 ? 'row' : 'rows'} to CSV.',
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

  Future<List<ManagedUser>> _loadAllExportRows() async {
    // Freeze the active query for the entire export. Typing or changing a filter
    // while pages are in flight must not mix two different result sets.
    final search = _search;
    final role = _fRole;
    final branchId = _fBranch;
    final departmentId = _fDept;
    final designationId = _fDesig;
    final shiftId = _fShift;
    final status = _fStatus;
    // The identity funnels are part of the query too — an export that ignored them would hand back
    // rows the screen is not showing while the toast claims "all matching rows".
    final empCode = _fEmpCode;
    final name = _fName;
    final email = _fEmail;
    final mobile = _fMobile;
    final api = context.read<UserApi>();

    const batchSize = 200; // backend hard cap
    final rows = <ManagedUser>[];
    final seenIds = <String>{};
    var page = 1;
    int? expectedTotal;

    while (true) {
      final result = await api.list(
        search: search,
        role: role,
        branchId: branchId,
        departmentId: departmentId,
        designationId: designationId,
        shiftId: shiftId,
        status: status,
        empCode: empCode,
        name: name,
        email: email,
        mobile: mobile,
        excludeOwner: true,
        page: page,
        limit: batchSize,
      );
      expectedTotal ??= result.total;

      var added = 0;
      for (final user in result.items) {
        if (seenIds.add(user.id)) {
          rows.add(user);
          added += 1;
        }
      }

      final target = expectedTotal;
      if (rows.length >= target) return rows;

      // A truthful all-rows export either reaches the server-reported total or
      // fails. Never save a silently truncated CSV when a page is missing,
      // repeated, or the endpoint stops early.
      if (result.items.isEmpty || added == 0) {
        throw StateError(
          'User export stopped at ${rows.length} of $target rows.',
        );
      }
      page += 1;
    }
  }

  String _buildCsv(List<ManagedUser> rows) {
    String esc(String? s) => '"${(s ?? '').replaceAll('"', '""')}"';
    final sb = StringBuffer()
      ..writeln(
        'Employee code,Name,Email,Mobile,Role,Branch,Department,Designation,Shift,'
        'Reports to,Status',
      );
    for (final u in rows) {
      sb.writeln(
        [
          esc(u.empCode),
          esc(u.name),
          esc(u.email),
          esc(u.mobile),
          esc(u.roleLabel),
          esc(u.branchName),
          esc(u.departmentName),
          esc(u.designationName),
          esc(u.shiftName),
          esc(u.reportingToName),
          esc(_statusLabel(u)),
        ].join(','),
      );
    }
    return sb.toString();
  }

  Future<void> _openInvite() async {
    final created = await openInviteUserSheet(context);
    if (created == true && mounted) _reloadVisibleMode();
  }

  Future<void> _openUser(String id) async {
    // Refresh the instant an edit/deactivate/resend succeeds (onChanged) — robust to
    // closing the sheet via scrim / back / ESC (which drop the popped value).
    var refreshed = false;
    void refresh() {
      if (!mounted || refreshed) return;
      refreshed = true;
      _reloadVisibleMode();
    }

    final changed = await openUserSheet(context, id, onChanged: refresh);
    if (changed == true) refresh();
  }

  /// Straight to the employee's Compensation tab — the canonical place to set
  /// monthly salary or daily rate. Admin-only (gated by the caller); reuses the
  /// same `?tab=compensation` route the payroll "Set salary" fix links use.
  void _openCompensation(String id) {
    context.push('/app/users/$id?tab=compensation');
  }

  @override
  Widget build(BuildContext context) {
    // Invite/edit only for the write tier — a manager has READ access but the
    // backend 403s their writes, so don't offer a dead-end action.
    final currentUser = context.watch<AppState>().currentUser;
    final canWrite = const {'super_admin', 'admin'}.contains(currentUser?.role);
    // A manager with no branch assigned can never see a roster (the backend safely
    // returns nobody) — show an honest "no branch" state, not "invite your team" (Day-50 UX-D).
    final isUnbranchedManager =
        currentUser?.role == 'manager' && currentUser?.branchId == null;
    return AppShell(
      activeNav: 'users',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasFilters ? _clearFilters : null,
            )
          : null,
      child: Column(
        key: usersBodyKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(canWrite),
          // `119:2040` sits at dx 0 — the table card is FLUSH to the content
          // edge here, unlike the registries' 28 (`CF-003`). Its own 24 of
          // internal pad is what insets the columns.
          Expanded(child: _body(canWrite, isUnbranchedManager)),
        ],
      ),
    );
  }

  /// The exact desktop-header filter set, reused unchanged by the compact FAB.
  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Role',
      allLabel: 'All roles',
      icon: Icons.badge_outlined,
      value: _fRole,
      options: [
        for (final role in kAssignableRoles)
          AppSearchableItem<String?>(role, roleLabelOf(role)),
      ],
      onChanged: (v) {
        setState(() => _fRole = v);
        _reloadVisibleMode();
      },
    ),
    FilterSpec(
      label: 'Branch',
      allLabel: 'All branches',
      icon: Icons.apartment_rounded,
      value: _fBranch,
      options: [
        for (final b in _branches) AppSearchableItem<String?>(b.id, b.name),
      ],
      onChanged: (v) {
        setState(() => _fBranch = v);
        _reloadVisibleMode();
      },
    ),
    FilterSpec(
      label: 'Department',
      allLabel: 'All departments',
      icon: Icons.account_tree_outlined,
      value: _fDept,
      options: [
        for (final d in _departments) AppSearchableItem<String?>(d.id, d.name),
      ],
      onChanged: (v) {
        setState(() => _fDept = v);
        _reloadVisibleMode();
      },
    ),
    FilterSpec(
      label: 'Designation',
      allLabel: 'All designations',
      icon: Icons.workspace_premium_outlined,
      value: _fDesig,
      options: [
        for (final d in _designations) AppSearchableItem<String?>(d.id, d.name),
      ],
      onChanged: (v) {
        setState(() => _fDesig = v);
        _reloadVisibleMode();
      },
    ),
    FilterSpec(
      label: 'Shift',
      allLabel: 'All shifts',
      icon: Icons.schedule_outlined,
      value: _fShift,
      options: [
        for (final s in _shifts) AppSearchableItem<String?>(s.id, s.name),
      ],
      onChanged: (v) {
        setState(() => _fShift = v);
        _reloadVisibleMode();
      },
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _fStatus,
      options: const [
        AppSearchableItem<String?>('active', 'Active'),
        AppSearchableItem<String?>('pending', 'Pending'),
        AppSearchableItem<String?>('inactive', 'Inactive'),
      ],
      onChanged: (v) {
        setState(() => _fStatus = v);
        _reloadVisibleMode();
      },
    ),
  ];

  /// `119:2008` pads 20, `121:2021` pads 24, `600:6909` pads 16. Three bands,
  /// three gutters — and none of them the app-wide `pageHeaderPadding` (24/16).
  double get _gutterX =>
      switch (anvBandFor(MediaQuery.sizeOf(context).width).name) {
        'mobile' => AnvComponentGeometry.employeePadXMobile,
        'tablet' => AnvComponentGeometry.employeePadXTablet,
        _ => AnvComponentGeometry.employeePadXDesktop,
      };

  Widget _header(bool canWrite) {
    final titleBlock = Row(
      children: [
        Flexible(
          child: Text(
            'Users',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: context.pageTitleSize,
              fontWeight: FontWeight.w800,
              color: context.colors.textPrimary,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        if (_total > 0) _countPill(),
      ],
    );

    final actionButtons = <Widget>[
      if (canWrite) ...[
        AppButton(
          label: 'Import',
          icon: Icons.upload_file_outlined,
          variant: AppButtonVariant.secondary,
          // Push (not go) so Back returns to this exact registry (§4.7).
          onPressed: () => context.push('/app/users/import'),
        ),
        AppButton(
          label: 'Invite user',
          icon: Icons.person_add_alt_1,
          onPressed: _openInvite,
        ),
      ],
    ];

    return Padding(
      key: usersHeaderKey,
      // `119:2008` pads 20, `121:2021` pads 24 and `600:6909` pads 16 —
      // this screen's own gutter, not the app-wide one (`D-392`).
      padding: EdgeInsets.fromLTRB(
        _gutterX,
        context.pageHeaderPadding.top,
        _gutterX,
        context.pageHeaderPadding.bottom,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Title row: only the page actions (Export / Import / Invite) ride on the
          // right; wraps gracefully on a narrow window (PageHeaderRow).
          PageHeaderRow(
            title: titleBlock,
            actions: [_exportButton(), ...actionButtons],
          ),
          if (!context.useDataTable) ...[
            const SizedBox(height: AppSpacing.lg),
            // Cards keep search visible; compact filters live in the one FAB.
            FilterToolbar(
              searchController: _searchController,
              searchHint: 'Search by name, employee code, email or mobile',
              onSearchChanged: _onSearchChanged,
              filters: _filterSpecs(),
              onClearAll: _hasFilters ? _clearFilters : null,
              externalCompactFilterTrigger: true,
            ),
          ],
        ],
      ),
    );
  }

  // The canonical count pill (AppChip info) — matches departments/designations.
  Widget _countPill() => AppChip(
    label: '$_total ${_total == 1 ? 'user' : 'users'}',
    variant: AppChipVariant.info,
    dense: true,
  );

  Widget _exportButton() => AppButton(
    // Toolbar density: a download icon on mobile (tooltip 'Export CSV'),
    // labeled on desktop.
    label: _exporting ? 'Exporting…' : 'Export CSV',
    icon: Icons.download_outlined,
    variant: AppButtonVariant.secondary,
    loading: _exporting,
    onPressed: _total <= 0 ? null : _exportCsv,
  );

  Widget _body(bool canWrite, bool isUnbranchedManager) {
    if (context.useDataTable) {
      final filters = _filterSpecs();
      final filtersByLabel = {
        for (final filter in filters) filter.label: filter,
      };
      return AnvPagedTable<ManagedUser>(
        controller: _tableController,
        refreshKey:
            '$_search|$_fRole|$_fBranch|$_fDept|$_fDesig|$_fShift|$_fStatus|'
            '$_fEmpCode|$_fName|$_fEmail|$_fMobile',
        pageSize: _pageSize,
        // `119:2041` IS 1368 AND THE CODE AGREES WITH IT. Eleven fixed tracks
        // (88, 189, 63, 88, 107, 109, 60, 177, 118, 89, 88) = 1176, ten gaps at
        // 16 = 160, row pad 32. Re-measured off the frame 14-Sep-2026.
        //
        // THIS WAS A DIVERGENCE AND IS NOT ONE ANY MORE — recorded so nobody
        // reopens it. The frame drew ACTION at **56** while its cell held two
        // 40x40 controls at a gap of 8: 88 of content in a 56 box, clipping
        // 32px off the second button. `D-392` first sized the code off the
        // CARD's actions (`288:14986` / `300:13476`) at an assumed gap of 6 and
        // landed on 86, which does not fit either; `D-399` re-measured the cell
        // that actually holds them — `119:2049` and its dark twin `300:13239` —
        // found gap **8**, and moved the code to 88. The frame has since been
        // corrected to match, in BOTH twins, and `121:2435`'s Status track came
        // back from 118 to 89 with it, so the light/dark pair is identical
        // again. `Q-ACT-2` and `Q-GAP-1` (`CF-004`) are closed.
        //
        // The header's cell gap was likewise **12** against the shared `Data
        // table header` component's `dataTableCellGap` **16**; the component
        // won, and the frame now uses 16 too.
        minTableWidth: 1368,
        countNoun: 'user',
        countNounPlural: 'users',
        loadErrorMessage: 'Could not load users. Please try again.',
        fetch: (page, limit) async {
          final result = await context.read<UserApi>().list(
            search: _search,
            role: _fRole,
            branchId: _fBranch,
            departmentId: _fDept,
            designationId: _fDesig,
            shiftId: _fShift,
            status: _fStatus,
            empCode: _fEmpCode,
            name: _fName,
            email: _fEmail,
            mobile: _fMobile,
            excludeOwner: true,
            page: page,
            limit: limit,
          );
          return PagedResult<ManagedUser>(result.items, result.total);
        },
        onTotalChanged: (total) {
          if (mounted && total != _total) setState(() => _total = total);
        },
        controlBand: FilterToolbar(
          searchController: _searchController,
          searchHint: 'Search by name, employee code, email or mobile',
          onSearchChanged: _onSearchChanged,
          filters: filters,
          onClearAll: _hasFilters ? _clearFilters : null,
          externalCompactFilterTrigger: true,
        ),
        emptyBuilder: (_) =>
            _emptyState(canWrite, isUnbranchedManager, embedded: true),
        onRowTap: (ManagedUser user) => _openUser(user.id),
        // Widths are `119:2041`'s own header cells `288:13411` … `288:13451`.
        // The four identity funnels are CONTAINS filters (16-Jul-2026 owner
        // order) and carry the same trigger the value-set ones do.
        columns: <AnvColumn>[
          AnvColumn(
            'EMP CODE',
            width: 88,
            filter: _textFilter(
              'Emp code',
              'All emp codes',
              _fEmpCode,
              (value) => setState(() => _fEmpCode = value),
            ),
          ),
          AnvColumn(
            'NAME',
            width: 189,
            filter: _textFilter(
              'Name',
              'All names',
              _fName,
              (value) => setState(() => _fName = value),
            ),
          ),
          AnvColumn(
            'ROLE',
            width: 63,
            filter: _headerFilter(filtersByLabel, 'Role'),
          ),
          AnvColumn(
            'BRANCH',
            width: 88,
            filter: _headerFilter(filtersByLabel, 'Branch'),
          ),
          AnvColumn(
            'DEPARTMENT',
            width: 107,
            filter: _headerFilter(filtersByLabel, 'Department'),
          ),
          AnvColumn(
            'DESIGNATION',
            width: 109,
            filter: _headerFilter(filtersByLabel, 'Designation'),
          ),
          AnvColumn(
            'SHIFT',
            width: 60,
            filter: _headerFilter(filtersByLabel, 'Shift'),
          ),
          AnvColumn(
            'EMAIL',
            width: 177,
            filter: _textFilter(
              'Email',
              'All emails',
              _fEmail,
              (value) => setState(() => _fEmail = value),
            ),
          ),
          AnvColumn(
            'MOBILE',
            width: 118,
            filter: _textFilter(
              'Mobile',
              'All mobiles',
              _fMobile,
              (value) => setState(() => _fMobile = value),
            ),
          ),
          AnvColumn(
            'STATUS',
            width: 89,
            filter: _headerFilter(filtersByLabel, 'Status'),
          ),
          const AnvColumn(
            'ACTION',
            width:
                AnvComponentGeometry.employeeTableActionSize * 2 +
                AnvComponentGeometry.employeeTableActionGap,
          ),
        ],
        cellsBuilder: (BuildContext context, ManagedUser user, int _) =>
            <Widget>[
              _cellText(_tableValue(user.empCode)),
              Text(
                user.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: AnvType.labelMd.copyWith(
                  color: context.anv.colors.textPrimary,
                ),
              ),
              _cellText(user.roleLabel),
              _cellText(_tableValue(user.branchName)),
              _cellText(_tableValue(user.departmentName)),
              _cellText(_tableValue(user.designationName)),
              _cellText(_tableValue(user.shiftName)),
              _cellText(_tableValue(user.email)),
              _cellText(_tableValue(user.mobile)),
              AppChip(
                label: _statusLabel(user),
                variant: !user.isActive
                    ? AppChipVariant.neutral
                    : user.isEmailVerified
                    ? AppChipVariant.success
                    : AppChipVariant.warning,
                dense: true,
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (canWrite) ...<Widget>[
                    _rowAction(
                      tooltip: 'Set salary',
                      icon: Icons.payments_outlined,
                      onPressed: () => _openCompensation(user.id),
                    ),
                    // `119:2049` sets 8 between the two controls; the row used
                    // to abut them, which read as one 80px slab (`D-399`).
                    const SizedBox(
                      width: AnvComponentGeometry.employeeTableActionGap,
                    ),
                  ],
                  _rowAction(
                    tooltip: 'Open employee',
                    icon: Icons.chevron_right_rounded,
                    onPressed: () => _openUser(user.id),
                  ),
                ],
              ),
            ],
      );
    }

    return PagedListView<ManagedUser>(
      key: const Key('users-compact-directory'),
      controller: _tableController,
      refreshKey:
          '$_search|$_fRole|$_fBranch|$_fDept|$_fDesig|$_fShift|$_fStatus|'
          '$_fEmpCode|$_fName|$_fEmail|$_fMobile',
      pageSize: _pageSize,
      // `600:6909` reserves 88 below the list for the filter FAB at (318,700)
      // and `121:2020` does the same. Without it the last card sits under the
      // button (`D-392`).
      padding: EdgeInsets.fromLTRB(
        _gutterX,
        0,
        _gutterX,
        AnvComponentGeometry.employeeFabReserve,
      ),
      separatorHeight: AnvComponentGeometry.employeeListGap,
      fetch: (page, limit) async {
        final result = await context.read<UserApi>().list(
          search: _search,
          role: _fRole,
          branchId: _fBranch,
          departmentId: _fDept,
          designationId: _fDesig,
          shiftId: _fShift,
          status: _fStatus,
          empCode: _fEmpCode,
          name: _fName,
          email: _fEmail,
          mobile: _fMobile,
          excludeOwner: true,
          page: page,
          limit: limit,
        );
        return PagedResult<ManagedUser>(result.items, result.total);
      },
      onTotalChanged: (total) {
        if (mounted && total != _total) setState(() => _total = total);
      },
      emptyBuilder: (_) => _emptyState(canWrite, isUnbranchedManager),
      errorBuilder: (_, error, retry) => _errorState(
        error is DioException
            ? _errMsg(error)
            : 'Could not load users. Please try again.',
        retry,
      ),
      itemBuilder: (context, user, i) => _employeeCard(user, canWrite)
          .animate()
          .fadeIn(
            duration: AppDuration.entrance,
            delay: (i.clamp(0, 8) * 70).ms,
          )
          .slideY(
            begin: 0.08,
            end: 0,
            duration: AppDuration.entrance,
            delay: (i.clamp(0, 8) * 70).ms,
            curve: AppCurve.standard,
          ),
    );
  }

  /// `121:2172` / `600:6929` — four children and no avatar. The shipped card
  /// drew a gradient tile with a glow; the frames draw none, on either compact
  /// band, and legacy widget styling is not an admissible source (`D-392`).
  Widget _employeeCard(ManagedUser user, bool canWrite) {
    final String contact = <String>[
      if ((user.empCode ?? '').trim().isNotEmpty) user.empCode!.trim(),
      if ((user.email ?? '').trim().isNotEmpty) user.email!.trim(),
      if ((user.mobile ?? '').trim().isNotEmpty) user.mobile!.trim(),
    ].join('  \u00b7  ');
    final String posting = <String>[
      'Role ${user.roleLabel}',
      if ((user.branchName ?? '').trim().isNotEmpty)
        'Branch ${user.branchName}',
      if ((user.departmentName ?? '').trim().isNotEmpty)
        'Department ${user.departmentName}',
      if ((user.designationName ?? '').trim().isNotEmpty)
        'Designation ${user.designationName}',
      if ((user.shiftName ?? '').trim().isNotEmpty) 'Shift ${user.shiftName}',
    ].join('  \u00b7  ');

    return AnvEmployeeCard(
      name: user.name,
      contact: contact,
      posting: posting,
      onTap: () => _openUser(user.id),
      status: AppChip(
        label: _statusLabel(user),
        variant: !user.isActive
            ? AppChipVariant.neutral
            : user.isEmailVerified
            ? AppChipVariant.success
            : AppChipVariant.warning,
        dense: true,
      ),
      actions: <Widget>[
        // `288:14986` and `300:13476` are both 40x40 at gap 6 — the card gets
        // real touch targets even where the table's ACTION column does not.
        if (canWrite)
          IconButton(
            tooltip: 'Set salary',
            padding: EdgeInsets.zero,
            icon: const Icon(Icons.payments_outlined, size: 20),
            onPressed: () => _openCompensation(user.id),
          ),
        IconButton(
          tooltip: 'Open employee',
          padding: EdgeInsets.zero,
          icon: const Icon(Icons.chevron_right_rounded, size: 20),
          onPressed: () => _openUser(user.id),
        ),
      ],
    );
  }

  Widget _cellText(String value) => Text(
    value,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: AnvType.bodySm.copyWith(color: context.anv.colors.textSecondary),
  );

  /// One row action at exactly 40x40 — `119:2049`'s action cell and its dark
  /// twin `300:13239`, which draw two of these at gap 8. The track itself is
  /// drawn 56 wide, too narrow for its own contents, which is `Q-ACT-2`.
  Widget _rowAction({
    required String tooltip,
    required IconData icon,
    required VoidCallback onPressed,
  }) => SizedBox(
    width: AnvComponentGeometry.employeeTableActionSize,
    height: AnvComponentGeometry.employeeTableActionSize,
    child: IconButton(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(
        width: AnvComponentGeometry.employeeTableActionSize,
        height: AnvComponentGeometry.employeeTableActionSize,
      ),
      icon: Icon(icon, size: 20),
      onPressed: onPressed,
    ),
  );

  /// A `FilterSpec` is the compact sheet's shape; `AnvColumnFilter` is the
  /// table header's. The same six value filters drive both.
  AnvColumnFilter _headerFilter(Map<String, FilterSpec> byLabel, String label) {
    final FilterSpec f = byLabel[label]!;
    return AnvColumnFilter(
      label: f.label,
      allLabel: f.allLabel,
      value: f.value,
      options: <AnvFilterOption>[
        for (final AppSearchableItem<String?> o in f.options)
          AnvFilterOption(o.value, o.label),
      ],
      onChanged: f.onChanged,
    );
  }

  /// A CONTAINS filter. `contains: true` is what makes the funnel draw a text
  /// field — an empty `options` list alone drew a menu with one dead row, which
  /// is how these four filters shipped unreachable (`D-397`).
  AnvColumnFilter _textFilter(
    String label,
    String allLabel,
    String? value,
    ValueChanged<String?> onChanged,
  ) => AnvColumnFilter(
    label: label,
    allLabel: allLabel,
    value: value,
    options: const <AnvFilterOption>[],
    contains: true,
    onChanged: onChanged,
  );

  String _tableValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  String _statusLabel(ManagedUser user) => !user.isActive
      ? 'Inactive'
      : user.isEmailVerified
      ? 'Active'
      : 'Pending';

  Widget _emptyState(
    bool canWrite,
    bool isUnbranchedManager, {
    bool embedded = false,
  }) {
    if (isUnbranchedManager) {
      return Center(
        child: EmptyState(
          embedded: embedded,
          icon: Icons.info_outline_rounded,
          title: 'No branch assigned',
          message:
              'Your account has no branch yet. Ask an admin to assign one so you can see your team.',
        ),
      );
    }
    if (_search.trim().isNotEmpty) {
      return Center(
        child: EmptyState(
          embedded: embedded,
          title: 'No matches',
          message: 'No users match “$_search”.',
        ),
      );
    }
    if (_hasFilters) {
      return Center(
        child: EmptyState(
          embedded: embedded,
          title: 'No matches',
          message: 'No users match the selected filters.',
        ),
      );
    }
    return Center(
      child: EmptyState(
        embedded: embedded,
        title: 'No users yet',
        message: 'Invite your teammates so they can log in and start working.',
        actionLabel: canWrite ? 'Invite your first user' : null,
        onAction: canWrite ? _openInvite : null,
      ),
    );
  }

  Widget _errorState(String message, VoidCallback retry) => EmptyState(
    icon: Icons.cloud_off_rounded,
    title: 'Could not load users',
    message: message,
    actionLabel: 'Retry',
    onAction: retry,
  );
}
