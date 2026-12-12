import 'dart:async';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/department.dart';
import '../../services/branch_api.dart';
import '../../services/department_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/anv_chip.dart';
import '../../widgets/anv_paged_table.dart';
import '../../widgets/anv_record_row.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';
import 'sheets.dart';

/// Department management list (apptask Day-29 T1) — every department (per branch)
/// with name · branch · head · #employees, search, and the full set of mandatory
/// states. Admin/super_admin/manager read; admin/super_admin write.
/// Data: `GET /v1/departments`.
/// The page body's own box and the header inside it, so a test can read the
/// band gutter each was given rather than its position on screen — which the
/// desktop nav rail shifts (`CF-003`).
const Key departmentsBodyKey = ValueKey<String>('departments-body');
const Key departmentsHeaderKey = ValueKey<String>('departments-header');

class DepartmentsPage extends StatefulWidget {
  const DepartmentsPage({super.key, this.openAdd = false});

  /// Set by `/app/departments/new`, which mounts THIS page and opens the add form
  /// over it (`D-371`). A GoRouter `builder` returns a Widget while
  /// `showAnvDialog` is an imperative push, so a route cannot "mount a
  /// sheet" — a builder that returned a bare host would render a scrim
  /// over nothing on a cold deep link, and one Escape would leave the
  /// user on an empty screen. The list is the screen behind it.
  final bool openAdd;

  @override
  State<DepartmentsPage> createState() => _DepartmentsPageState();
}

class _DepartmentsPageState extends State<DepartmentsPage> {
  final _searchController = TextEditingController();
  final _tableController = PagedListController();
  final _windowController = InMemoryWindowController();
  Timer? _debounce;

  List<Department> _items = const [];
  bool _loading = true;
  String? _error;
  int _total = 0;
  String _search = '';
  String? _branchFilter;
  String? _headFilter;
  String? _statusFilter;
  List<Branch> _branches = const [];
  bool _filterOptionsRequested = false;
  bool? _lastUseDataTable;
  int _reqSeq = 0;

  bool get _hasFilters =>
      _branchFilter != null || _headFilter != null || _statusFilter != null;

  bool? get _activeFilter => switch (_statusFilter) {
    'active' => true,
    'inactive' => false,
    _ => null,
  };

  String get _refreshKey =>
      '$_search|$_branchFilter|$_headFilter|$_statusFilter';

  // Compact bounded registry window; the shared host reveals 50 rows at a time.
  static const int _pageSize = 50;

  bool _autoOpened = false;

  @override
  void initState() {
    super.initState();
    if (!widget.openAdd) return;
    // Post-frame: the sheet needs a Navigator and an AnvTheme above it,
    // and neither is resolvable from initState.
    WidgetsBinding.instance.addPostFrameCallback((_) => _autoOpenAdd());
  }

  /// The deep-link arm of [_openAdd]. It differs in one way: when the
  /// sheet closes it rewrites the URL to the clean list path, so a back
  /// press or a reload does not re-open the form the user just dismissed.
  Future<void> _autoOpenAdd() async {
    if (_autoOpened || !mounted) return;
    _autoOpened = true;
    final bool? created = await openAddDepartmentSheet(context);
    if (!mounted) return;
    if (created == true) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
    if (mounted) context.go('/app/departments');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_filterOptionsRequested) {
      _filterOptionsRequested = true;
      _loadBranchOptions();
    }
    final useDataTable = context.useDataTable;
    final switchedToCompact = !useDataTable && _lastUseDataTable != false;
    _lastUseDataTable = useDataTable;
    if (switchedToCompact) {
      _fetch();
    }
  }

  Future<void> _loadBranchOptions() async {
    try {
      final api = context.read<BranchApi>();
      final loaded = <Branch>[];
      var page = 1;
      var total = 0;
      do {
        final result = await api.list(page: page, limit: 200);
        loaded.addAll(result.items);
        total = result.total;
        page += 1;
        if (result.items.isEmpty) break;
      } while (loaded.length < total);
      if (!mounted) return;
      final branches = [...loaded]..sort((a, b) => a.name.compareTo(b.name));
      setState(() => _branches = branches);
    } catch (_) {
      // The registry can still load and Status/Head filters remain usable.
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _tableController.dispose();
    _windowController.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final reqId = ++_reqSeq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await context.read<DepartmentApi>().listRegistry(
        branchId: _branchFilter,
        search: _search,
        active: _activeFilter,
        headState: _headFilter,
        limit: 200,
      );
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        _items = res.items;
        _total = res.total;
        _loading = false;
      });
      _windowController.reset();
    } on DioException catch (e) {
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        _loading = false;
        _error = _errMsg(e);
      });
    } catch (_) {
      if (!mounted || reqId != _reqSeq) return;
      setState(() {
        _loading = false;
        _error = 'Could not load departments. Please try again.';
      });
    }
  }

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? e.response!.data['error']?.toString()
        : null;
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'You don\'t have access to department management.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load departments. Please try again.';
  }

  void _onSearchChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      setState(() => _search = v);
      if (!context.useDataTable) _fetch();
    });
  }

  void _changeFilter(VoidCallback update) {
    setState(update);
    if (context.useDataTable) {
      _tableController.refresh();
    } else {
      _fetch();
    }
  }

  void _clearFilters() {
    _changeFilter(() {
      _branchFilter = null;
      _headFilter = null;
      _statusFilter = null;
    });
  }

  void _clearConstraints() {
    _debounce?.cancel();
    _searchController.clear();
    _changeFilter(() {
      _search = '';
      _branchFilter = null;
      _headFilter = null;
      _statusFilter = null;
    });
  }

  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Branch',
      allLabel: 'All branches',
      icon: Icons.apartment_rounded,
      value: _branchFilter,
      options: [
        for (final branch in _branches)
          AppSearchableItem<String?>(branch.id, branch.name),
      ],
      onChanged: (value) => _changeFilter(() => _branchFilter = value),
    ),
    FilterSpec(
      label: 'Head',
      allLabel: 'All head states',
      icon: Icons.supervisor_account_outlined,
      value: _headFilter,
      options: const [
        AppSearchableItem<String?>('assigned', 'Assigned'),
        AppSearchableItem<String?>('unassigned', 'Unassigned'),
      ],
      onChanged: (value) => _changeFilter(() => _headFilter = value),
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _statusFilter,
      options: const [
        AppSearchableItem<String?>('active', 'Active'),
        AppSearchableItem<String?>('inactive', 'Inactive'),
      ],
      onChanged: (value) => _changeFilter(() => _statusFilter = value),
    ),
  ];

  Future<void> _openAdd() async {
    final created = await openAddDepartmentSheet(context);
    if (created == true && mounted) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
  }

  Future<void> _openEdit(Department d) async {
    final changed = await openEditDepartmentSheet(context, d);
    if (changed == true && mounted) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
  }

  Future<void> _deactivate(Department d) async {
    final res = await showAppConfirm(
      context,
      title: 'Deactivate “${d.name}”?',
      message:
          'It will be hidden from the active list. You can reactivate it anytime from its edit form.',
      confirmLabel: 'Deactivate',
      danger: true,
      icon: Icons.block_rounded,
    );
    if (!res.confirmed || !mounted) return;
    final api = context.read<DepartmentApi>();
    try {
      await context.runLoading(() => api.deactivate(d.id));
      if (!mounted) return;
      AppSnack.success(context, '“${d.name}” deactivated.');
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      if (code == 'department_has_users') {
        final n = data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
        AppSnack.error(
          context,
          'Reassign its $n ${n == 1 ? 'employee' : 'employees'} to another department first.',
        );
      } else {
        AppSnack.error(context, 'Could not deactivate. Please try again.');
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not deactivate. Please try again.');
    }
  }

  Future<void> _reactivate(Department d) async {
    final api = context.read<DepartmentApi>();
    try {
      await context.runLoading(() => api.reactivate(d.id));
      if (!mounted) return;
      AppSnack.success(context, '“${d.name}” re-activated.');
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    } on DioException catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not re-activate. Please try again.');
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not re-activate. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final canWrite = const {
      'super_admin',
      'admin',
    }.contains(context.watch<AppState>().currentUser?.role);
    final child = context.useDataTable
        ? ListView(
            key: departmentsBodyKey,
            children: [_header(canWrite), _body(canWrite)],
          )
        : Column(
            key: departmentsBodyKey,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(canWrite),
              Expanded(child: _body(canWrite)),
            ],
          );
    return AppShell(
      activeNav: 'departments',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasFilters ? _clearFilters : null,
              heroTag: 'departments-filter-fab',
            )
          : null,
      child: child,
    );
  }

  Widget _header(bool canWrite) {
    return Padding(
      key: departmentsHeaderKey,
      // `CF-003` — the body gutter the frames draw, not the app-wide one.
      padding: context.registryHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Departments',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: context.pageTitleSize,
                          fontWeight: FontWeight.w800,
                          color: context.colors.textPrimary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (canWrite) ...[
                const SizedBox(width: AppSpacing.md),
                AppButton(
                  label: 'Add department',
                  icon: Icons.add,
                  onPressed: _openAdd,
                ),
              ],
            ],
          ),
          if (context.showHeaderSubtitle) ...[
            const SizedBox(height: 2),
            Text(
              'Teams within each branch.',
              style: TextStyle(color: context.colors.textSecondary),
            ),
          ],
          if (!context.useDataTable) ...[
            const SizedBox(height: AppSpacing.lg),
            _searchField(),
          ],
        ],
      ),
    );
  }

  Widget _searchField() {
    return AttendanceSearchField(
      controller: _searchController,
      onChanged: _onSearchChanged,
      hintText: 'Search departments, branches or heads',
    );
  }

  /// A `FilterSpec` is the compact sheet's shape; `AnvColumnFilter` is the
  /// table header's. The same three filters drive both, so they are mapped
  /// rather than duplicated.
  AnvColumnFilter _headerFilter(int i) {
    final FilterSpec f = _filterSpecs()[i];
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

  Widget _body(bool canWrite) {
    if (context.useDataTable) {
      final AnvColors c = context.anv.colors;
      // Column widths are the frame's own: 60:656 header cells 600:20290,
      // 600:20292, 600:20295, 600:20298, 600:20300, 600:20303. BRANCH is the
      // one that flexes, which is how 960 of columns sits in a 984 card.
      // The three funnels are the frame's too - 600:20294, 600:20297,
      // 600:20302 - and they are exactly the three the screen already filters.
      return Padding(
        // `CF-003` — the table shell is a child of the body at the same
        // inset as the header above it, not flush to the window edge.
        padding: context.registryBodyPadding,
        child: AnvPagedTable<Department>(
          controller: _tableController,
          refreshKey: _refreshKey,
          pageSize: _pageSize,
          minTableWidth: 940,
          countNoun: 'department',
          countNounPlural: 'departments',
          loadErrorMessage: 'Could not load departments. Please try again.',
          fetch: (int page, int limit) async {
            final result = await context.read<DepartmentApi>().listRegistry(
              branchId: _branchFilter,
              search: _search,
              active: _activeFilter,
              headState: _headFilter,
              page: page,
              limit: limit,
            );
            return PagedResult<Department>(result.items, result.total);
          },
          onTotalChanged: (int total) {
            if (mounted && total != _total) setState(() => _total = total);
          },
          controlBand: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: _searchField(),
            ),
          ),
          emptyBuilder: (_) => _emptyState(canWrite, embedded: true),
          onRowTap: canWrite ? _openEdit : null,
          columns: <AnvColumn>[
            const AnvColumn('DEPARTMENT', width: 128),
            AnvColumn('BRANCH', flex: 1, filter: _headerFilter(0)),
            AnvColumn('HEAD', width: 95, filter: _headerFilter(1)),
            const AnvColumn('EMPLOYEES', width: 80, alignEnd: true),
            AnvColumn('STATUS', width: 89, filter: _headerFilter(2)),
            const AnvColumn('ACTION', width: 55),
          ],
          cellsBuilder: (BuildContext context, Department d, int _) => <Widget>[
            Text(
              d.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AnvType.bodySm.copyWith(
                color: c.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            // 600:20309 - the branch is a metadata tag, not a status chip.
            if ((d.branchName ?? '').trim().isEmpty)
              Text(
                '\u2014',
                style: AnvType.bodySm.copyWith(color: c.textTertiary),
              )
            else
              AnvTableTag(d.branchName!.trim()),
            Text(
              _tableValue(d.headName),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AnvType.bodySm.copyWith(color: c.textSecondary),
            ),
            // 600:20314 - the headcount is a pill too, right-aligned as a count.
            AnvTableTag('${d.employeeCount}'),
            // 600:20317 IS a Status chip instance, so this one is the real chip.
            AnvChip(
              label: d.isActive ? 'Active' : 'Inactive',
              tone: d.isActive ? AnvChipTone.success : AnvChipTone.neutral,
            ),
            _tableActions(d, canWrite),
          ],
        ),
      );
    }

    if (_loading && _items.isEmpty) return const BrandLoadingView();
    if (_error != null) return _errorState(_error!);
    if (_items.isEmpty) {
      if (_search.trim().isNotEmpty) {
        return _emptyState(canWrite);
      }
      return _emptyState(canWrite);
    }
    // 67:1941's list 600:7197 is FULL BLEED — itemSpacing 0, no side padding,
    // and 88 reserved at the bottom for the filter FAB at (318,700). The rows
    // meet, and the divider each one draws is the only thing between them.
    return InMemoryWindowedListView<Department>(
      items: _items,
      pageSize: _pageSize,
      controller: _windowController,
      refreshKey: _refreshKey,
      onRefresh: _fetch,
      padding: const EdgeInsets.only(
        bottom: AnvComponentGeometry.recordRowListBottomInset,
      ),
      itemBuilder: (BuildContext context, Department d, int i) {
        final String head = (d.headName ?? '').trim();
        final String branch = (d.branchName ?? '').trim();
        return AnvRecordRow(
          title: d.name,
          // 600:7266, the inactive slot, is an EMPTY 22x22 frame. The shipped
          // screen draws a muted glyph and an empty slot reads as an oversight
          // rather than a decision, so the glyph stays. Recorded in `D-376`.
          icon: d.isActive
              ? Icons.account_tree_rounded
              : Icons.account_tree_outlined,
          muted: !d.isActive,
          // 600:7270 IS a Status chip instance, neutral tone.
          titleTrailing: <Widget>[
            if (!d.isActive) const AnvChip(label: 'Inactive'),
          ],
          // 600:7203. Omitted entirely when there is no head, which is why the
          // frame's rows are 128, 128, 104, 98 and 78 rather than one height.
          subtitle: head.isEmpty ? null : 'Head: $head',
          chips: <Widget>[
            if (branch.isNotEmpty)
              AnvMetaChip(label: branch, icon: Icons.apartment_rounded),
            AnvMetaChip(
              label:
                  '${d.employeeCount} '
                  '${d.employeeCount == 1 ? 'employee' : 'employees'}',
              icon: Icons.people_alt_outlined,
            ),
          ],
          trailing: canWrite ? _tableActions(d, true) : null,
          onTap: canWrite ? () => _openEdit(d) : null,
        ).animate().fadeIn(
          duration: AppDuration.entrance,
          delay: (i.clamp(0, 8) * 70).ms,
        );
      },
    );
  }

  String _tableValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  Widget _emptyState(bool canWrite, {bool embedded = false}) => Center(
    child: EmptyState(
      embedded: embedded,
      title: _search.trim().isEmpty && !_hasFilters
          ? 'No departments yet'
          : 'No matching departments',
      message: _search.trim().isEmpty && !_hasFilters
          ? 'Add departments to organise teams within each branch.'
          : 'Try another search or clear the current filters.',
      actionLabel: _search.trim().isNotEmpty || _hasFilters
          ? _hasFilters
                ? 'Clear filters & search'
                : 'Clear search'
          : canWrite
          ? 'Add your first department'
          : null,
      onAction: _search.trim().isNotEmpty || _hasFilters
          ? _clearConstraints
          : canWrite
          ? _openAdd
          : null,
    ),
  );

  Widget _tableActions(Department department, bool canWrite) {
    if (!canWrite) return const Text('—');
    return PopupMenuButton<String>(
      tooltip: 'Department actions',
      position: PopupMenuPosition.under,
      onSelected: (value) {
        if (value == 'edit') _openEdit(department);
        if (value == 'deactivate') _deactivate(department);
        if (value == 'reactivate') _reactivate(department);
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'edit', child: Text('Edit')),
        PopupMenuItem(
          value: department.isActive ? 'deactivate' : 'reactivate',
          child: Text(department.isActive ? 'Deactivate' : 'Re-activate'),
        ),
      ],
      child: const Icon(Icons.more_vert_rounded, size: 20),
    );
  }

  Widget _errorState(String message) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: AppSpacing.xxl),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: _fetch,
            keepLabelOnMobile: true,
          ),
        ),
      ],
    );
  }
}
