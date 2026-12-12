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
import '../../models/department.dart';
import '../../models/designation.dart';
import '../../services/department_api.dart';
import '../../services/designation_api.dart';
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

/// Designation (job title) management list (apptask Day-29 T2) — every designation
/// (per department) with name · level · department · #employees, search, and all the
/// mandatory states. Admin/super_admin/manager read; admin/super_admin write.
/// Data: `GET /v1/designations`.
/// The page body's own box and the header inside it, so a test can read the
/// band gutter each was given rather than its position on screen — which the
/// desktop nav rail shifts (`CF-003`).
const Key designationsBodyKey = ValueKey<String>('designations-body');
const Key designationsHeaderKey = ValueKey<String>('designations-header');

class DesignationsPage extends StatefulWidget {
  const DesignationsPage({super.key, this.openAdd = false});

  /// Set by `/app/designations/new`, which mounts THIS page and opens the add form
  /// over it (`D-371`). A GoRouter `builder` returns a Widget while
  /// `showAnvDialog` is an imperative push, so a route cannot "mount a
  /// sheet" — a builder that returned a bare host would render a scrim
  /// over nothing on a cold deep link, and one Escape would leave the
  /// user on an empty screen. The list is the screen behind it.
  final bool openAdd;

  @override
  State<DesignationsPage> createState() => _DesignationsPageState();
}

class _DesignationsPageState extends State<DesignationsPage> {
  final _searchController = TextEditingController();
  final _tableController = PagedListController();
  final _windowController = InMemoryWindowController();
  Timer? _debounce;

  List<Designation> _items = const [];
  bool _loading = true;
  String? _error;
  int _total = 0;
  String _search = '';
  String? _departmentFilter;
  String? _branchFilter;
  String? _levelFilter;
  String? _statusFilter;
  List<Department> _departments = const [];
  bool _filterOptionsRequested = false;
  bool? _lastUseDataTable;
  int _reqSeq = 0;

  bool get _hasFilters =>
      _departmentFilter != null ||
      _branchFilter != null ||
      _levelFilter != null ||
      _statusFilter != null;

  bool? get _activeFilter => switch (_statusFilter) {
    'active' => true,
    'inactive' => false,
    _ => null,
  };

  String get _refreshKey =>
      '$_search|$_departmentFilter|$_branchFilter|$_levelFilter|$_statusFilter';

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
    final bool? created = await openAddDesignationSheet(context);
    if (!mounted) return;
    if (created == true) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
    if (mounted) context.go('/app/designations');
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_filterOptionsRequested) {
      _filterOptionsRequested = true;
      _loadDepartmentOptions();
    }
    final useDataTable = context.useDataTable;
    final switchedToCompact = !useDataTable && _lastUseDataTable != false;
    _lastUseDataTable = useDataTable;
    if (switchedToCompact) {
      _fetch();
    }
  }

  Future<void> _loadDepartmentOptions() async {
    try {
      final api = context.read<DepartmentApi>();
      final loaded = <Department>[];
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
      final departments = [...loaded]..sort((a, b) => a.name.compareTo(b.name));
      setState(() => _departments = departments);
    } catch (_) {
      // The registry can still load and Level/Status filters remain usable.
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
      final res = await context.read<DesignationApi>().listRegistry(
        departmentId: _departmentFilter,
        branchId: _branchFilter,
        search: _search,
        active: _activeFilter,
        levelBand: _levelFilter,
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
        _error = 'Could not load designations. Please try again.';
      });
    }
  }

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? e.response!.data['error']?.toString()
        : null;
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'You don\'t have access to designation management.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load designations. Please try again.';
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
      _departmentFilter = null;
      _branchFilter = null;
      _levelFilter = null;
      _statusFilter = null;
    });
  }

  void _clearConstraints() {
    _debounce?.cancel();
    _searchController.clear();
    _changeFilter(() {
      _search = '';
      _departmentFilter = null;
      _branchFilter = null;
      _levelFilter = null;
      _statusFilter = null;
    });
  }

  List<FilterSpec> _filterSpecs() {
    final branchNames = <String, String>{};
    for (final department in _departments) {
      final name = department.branchName?.trim() ?? '';
      if (department.branchId.isNotEmpty && name.isNotEmpty) {
        branchNames[department.branchId] = name;
      }
    }
    final branches = branchNames.entries.toList()
      ..sort((a, b) => a.value.compareTo(b.value));
    return [
      FilterSpec(
        label: 'Department',
        allLabel: 'All departments',
        icon: Icons.account_tree_outlined,
        value: _departmentFilter,
        options: [
          for (final department in _departments)
            AppSearchableItem<String?>(
              department.id,
              department.branchName?.trim().isNotEmpty == true
                  ? '${department.name} · ${department.branchName}'
                  : department.name,
            ),
        ],
        onChanged: (value) => _changeFilter(() => _departmentFilter = value),
      ),
      FilterSpec(
        label: 'Branch',
        allLabel: 'All branches',
        icon: Icons.apartment_rounded,
        value: _branchFilter,
        options: [
          for (final branch in branches)
            AppSearchableItem<String?>(branch.key, branch.value),
        ],
        onChanged: (value) => _changeFilter(() => _branchFilter = value),
      ),
      FilterSpec(
        label: 'Level',
        allLabel: 'All levels',
        icon: Icons.stairs_outlined,
        value: _levelFilter,
        options: const [
          AppSearchableItem<String?>('one_to_three', 'Level 1–3'),
          AppSearchableItem<String?>('four_to_six', 'Level 4–6'),
          AppSearchableItem<String?>('seven_plus', 'Level 7+'),
          AppSearchableItem<String?>('unset', 'Not set'),
        ],
        onChanged: (value) => _changeFilter(() => _levelFilter = value),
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
  }

  Future<void> _openAdd() async {
    final created = await openAddDesignationSheet(context);
    if (created == true && mounted) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
  }

  Future<void> _openEdit(Designation g) async {
    final changed = await openEditDesignationSheet(context, g);
    if (changed == true && mounted) {
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    }
  }

  Future<void> _deactivate(Designation g) async {
    final res = await showAppConfirm(
      context,
      title: 'Deactivate “${g.name}”?',
      message:
          'It will be hidden from the active list. You can reactivate it anytime from its edit form.',
      confirmLabel: 'Deactivate',
      danger: true,
      icon: Icons.block_rounded,
    );
    if (!res.confirmed || !mounted) return;
    final api = context.read<DesignationApi>();
    try {
      await context.runLoading(() => api.deactivate(g.id));
      if (!mounted) return;
      AppSnack.success(context, '“${g.name}” deactivated.');
      _tableController.refresh();
      if (!context.useDataTable) _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      final data = e.response?.data;
      final code = data is Map ? data['error']?.toString() : null;
      if (code == 'designation_has_users') {
        final n = data is Map ? (data['count'] as num?)?.toInt() ?? 0 : 0;
        AppSnack.error(
          context,
          'Reassign its $n ${n == 1 ? 'employee' : 'employees'} to another designation first.',
        );
      } else {
        AppSnack.error(context, 'Could not deactivate. Please try again.');
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not deactivate. Please try again.');
    }
  }

  Future<void> _reactivate(Designation g) async {
    final api = context.read<DesignationApi>();
    try {
      await context.runLoading(() => api.reactivate(g.id));
      if (!mounted) return;
      AppSnack.success(context, '“${g.name}” re-activated.');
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
            key: designationsBodyKey,
            children: [_header(canWrite), _body(canWrite)],
          )
        : Column(
            key: designationsBodyKey,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _header(canWrite),
              Expanded(child: _body(canWrite)),
            ],
          );
    return AppShell(
      activeNav: 'designations',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasFilters ? _clearFilters : null,
              heroTag: 'designations-filter-fab',
            )
          : null,
      child: child,
    );
  }

  Widget _header(bool canWrite) {
    return Padding(
      key: designationsHeaderKey,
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
                        'Designations',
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
                  label: 'Add designation',
                  icon: Icons.add,
                  onPressed: _openAdd,
                ),
              ],
            ],
          ),
          if (context.showHeaderSubtitle) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Job titles within each department.',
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
      hintText: 'Search designations by name',
    );
  }

  Widget _body(bool canWrite) {
    if (context.useDataTable) {
      final AnvColors c = context.anv.colors;
      // Column widths are 4034:148's own header cells 4034:337, :339, :343,
      // :347, :351, :353, :357. BRANCH is the widest and the one that flexes:
      // 115+134+296+63+80+89+55 + six 16 gaps + 32 of padding is exactly 960.
      // The four funnels are 4034:339, :343, :347 and :353 - the same four the
      // screen already filters on (columnFilters 1, 2, 3, 5).
      return Padding(
        // `CF-003` — the table shell is a child of the body at the same
        // inset as the header above it, not flush to the window edge.
        padding: context.registryBodyPadding,
        child: AnvPagedTable<Designation>(
          controller: _tableController,
          refreshKey: _refreshKey,
          pageSize: _pageSize,
          minTableWidth: 1020,
          countNoun: 'designation',
          countNounPlural: 'designations',
          loadErrorMessage: 'Could not load designations. Please try again.',
          fetch: (int page, int limit) async {
            final result = await context.read<DesignationApi>().listRegistry(
              departmentId: _departmentFilter,
              branchId: _branchFilter,
              search: _search,
              active: _activeFilter,
              levelBand: _levelFilter,
              page: page,
              limit: limit,
            );
            return PagedResult<Designation>(result.items, result.total);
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
            const AnvColumn('DESIGNATION', width: 115),
            AnvColumn('DEPARTMENT', width: 134, filter: _headerFilter(0)),
            AnvColumn('BRANCH', flex: 1, filter: _headerFilter(1)),
            AnvColumn(
              'LEVEL',
              width: 63,
              alignEnd: true,
              filter: _headerFilter(2),
            ),
            const AnvColumn('EMPLOYEES', width: 80, alignEnd: true),
            AnvColumn('STATUS', width: 89, filter: _headerFilter(3)),
            const AnvColumn('ACTION', width: 55),
          ],
          cellsBuilder: (BuildContext context, Designation g, int _) => <Widget>[
            Text(
              g.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AnvType.bodySm.copyWith(
                color: c.textPrimary,
                fontWeight: FontWeight.w600,
              ),
            ),
            // 4034:362 dept-tag, 4034:365 branch-tag, 4034:368 level-pill and
            // 4034:371 count-pill are all the SAME 20-tall metadata pill.
            _cellTag(c, g.departmentName),
            _cellTag(c, g.branchName),
            _cellTag(c, g.level?.toString()),
            AnvTableTag('${g.employeeCount}'),
            // 4034:374 IS a Status chip instance.
            AnvChip(
              label: g.isActive ? 'Active' : 'Inactive',
              tone: g.isActive ? AnvChipTone.success : AnvChipTone.neutral,
            ),
            _tableActions(g, canWrite),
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
    // 289:13865's list 289:13879 is FULL BLEED — itemSpacing 0, no side
    // padding, 88 reserved at the bottom for the filter FAB.
    return InMemoryWindowedListView<Designation>(
      items: _items,
      pageSize: _pageSize,
      controller: _windowController,
      refreshKey: _refreshKey,
      onRefresh: _fetch,
      padding: const EdgeInsets.only(
        bottom: AnvComponentGeometry.recordRowListBottomInset,
      ),
      itemBuilder: (BuildContext context, Designation g, int i) {
        final String dept = (g.departmentName ?? '').trim();
        return AnvRecordRow(
          title: g.name,
          icon: g.isActive
              ? Icons.workspace_premium_rounded
              : Icons.workspace_premium_outlined,
          muted: !g.isActive,
          // 289:13998 is an INFO-tone Status chip carrying the level, and
          // 289:14088 is a NEUTRAL one carrying Inactive — the same slot. The
          // frames never draw both, because their inactive fixture has no
          // level; the data allows it, so both may appear (`D-377`).
          titleTrailing: <Widget>[
            if (g.level != null)
              AnvChip(label: 'L${g.level}', tone: AnvChipTone.info),
            if (!g.isActive) const AnvChip(label: 'Inactive'),
          ],
          chips: <Widget>[
            if (dept.isNotEmpty)
              AnvMetaChip(label: dept, icon: Icons.account_tree_outlined),
            AnvMetaChip(
              label:
                  '${g.employeeCount} '
                  '${g.employeeCount == 1 ? 'employee' : 'employees'}',
              icon: Icons.people_alt_outlined,
            ),
          ],
          trailing: canWrite ? _tableActions(g, true) : null,
          onTap: canWrite ? () => _openEdit(g) : null,
        ).animate().fadeIn(
          duration: AppDuration.entrance,
          delay: (i.clamp(0, 8) * 70).ms,
        );
      },
    );
  }

  /// A metadata pill, or an em dash when there is nothing to show. Four of the
  /// seven cells are this shape, so it is a helper rather than four copies.
  Widget _cellTag(AnvColors c, String? value) {
    final String v = (value ?? '').trim();
    return v.isEmpty
        ? Text('\u2014', style: AnvType.bodySm.copyWith(color: c.textTertiary))
        : AnvTableTag(v);
  }

  /// A `FilterSpec` is the compact sheet's shape; `AnvColumnFilter` is the table
  /// header's. The same four filters drive both.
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

  Widget _emptyState(bool canWrite, {bool embedded = false}) => Center(
    child: EmptyState(
      embedded: embedded,
      title: _search.trim().isEmpty && !_hasFilters
          ? 'No designations yet'
          : 'No matching designations',
      message: _search.trim().isEmpty && !_hasFilters
          ? 'Add job titles to define roles within each department.'
          : 'Try another search or clear the current filters.',
      actionLabel: _search.trim().isNotEmpty || _hasFilters
          ? _hasFilters
                ? 'Clear filters & search'
                : 'Clear search'
          : canWrite
          ? 'Add your first designation'
          : null,
      onAction: _search.trim().isNotEmpty || _hasFilters
          ? _clearConstraints
          : canWrite
          ? _openAdd
          : null,
    ),
  );

  Widget _tableActions(Designation designation, bool canWrite) {
    if (!canWrite) return const Text('—');
    return PopupMenuButton<String>(
      tooltip: 'Designation actions',
      position: PopupMenuPosition.under,
      onSelected: (value) {
        if (value == 'edit') _openEdit(designation);
        if (value == 'deactivate') _deactivate(designation);
        if (value == 'reactivate') _reactivate(designation);
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'edit', child: Text('Edit')),
        PopupMenuItem(
          value: designation.isActive ? 'deactivate' : 'reactivate',
          child: Text(designation.isActive ? 'Deactivate' : 'Re-activate'),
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
