import 'dart:async';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../services/branch_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/anv_branch_card.dart';
import '../../widgets/anv_chip.dart';
import '../../widgets/anv_paged_table.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';
import 'sheets.dart';

/// Branch management list (apptask Day-26 T2) — every office/location in the
/// workspace with name · city · manager · #employees, search, and the full set of
/// mandatory states. Admin/super_admin/manager only (the nav hides it for
/// agents; the API also 403s). Data: `GET /v1/branches`.
/// The page body's own box and the header inside it, so a test can read the
/// band gutter each was given rather than its position on screen — which the
/// desktop nav rail shifts (`CF-003`).
const Key branchesBodyKey = ValueKey<String>('branches-body');
const Key branchesHeaderKey = ValueKey<String>('branches-header');

class BranchesPage extends StatefulWidget {
  const BranchesPage({super.key});

  @override
  State<BranchesPage> createState() => _BranchesPageState();
}

class _BranchesPageState extends State<BranchesPage> {
  final _searchController = TextEditingController();
  final _listController = PagedListController();
  Timer? _debounce;

  String _search = '';
  String? _geofenceFilter;
  String? _typeFilter;
  String? _statusFilter;
  // The BRANCH column's header text funnel (16-Jul-2026 owner order) — desktop
  // header only, applied server-side. Compact widths cover the name via search.
  String? _fName;
  int _total = 0; // last server total, for the header count pill

  bool get _hasFilters =>
      _geofenceFilter != null ||
      _typeFilter != null ||
      _statusFilter != null ||
      _fName != null;

  bool? get _activeFilter => switch (_statusFilter) {
    'active' => true,
    'inactive' => false,
    _ => null,
  };

  String get _refreshKey =>
      '$_search|$_geofenceFilter|$_typeFilter|$_statusFilter|${_fName ?? ''}';

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    _listController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String v) {
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (mounted) {
        setState(() => _search = v); // refreshKey change → list resets
      }
    });
  }

  void _changeFilter(VoidCallback update) {
    setState(update);
    _listController.refresh();
  }

  void _clearFilters() {
    _changeFilter(() {
      _geofenceFilter = null;
      _typeFilter = null;
      _statusFilter = null;
      _fName = null;
    });
  }

  void _clearConstraints() {
    _debounce?.cancel();
    _searchController.clear();
    _changeFilter(() {
      _search = '';
      _geofenceFilter = null;
      _typeFilter = null;
      _statusFilter = null;
      _fName = null;
    });
  }

  void _onNameFilter(String? value) {
    if (value == _fName) return;
    _changeFilter(() => _fName = value);
  }

  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Geofence',
      allLabel: 'All geofence states',
      icon: Icons.location_on_outlined,
      value: _geofenceFilter,
      options: const [
        AppSearchableItem<String?>('configured', 'Configured'),
        AppSearchableItem<String?>('missing', 'Not set'),
      ],
      onChanged: (value) => _changeFilter(() => _geofenceFilter = value),
    ),
    FilterSpec(
      label: 'Type',
      allLabel: 'All branch types',
      icon: Icons.account_balance_outlined,
      value: _typeFilter,
      options: const [
        AppSearchableItem<String?>('default', 'Default'),
        AppSearchableItem<String?>('standard', 'Standard'),
      ],
      onChanged: (value) => _changeFilter(() => _typeFilter = value),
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
    final created = await openAddBranchSheet(context);
    if (created == true && mounted) _listController.refresh();
  }

  Future<void> _openBranch(String id) async {
    // Refresh the instant an edit/deactivate succeeds (onChanged) — robust to
    // closing the sheet via scrim / back / ESC (which drop the popped value).
    var refreshed = false;
    void refresh() {
      if (!mounted || refreshed) return;
      refreshed = true;
      _listController.refresh();
    }

    final changed = await openBranchSheet(context, id, onChanged: refresh);
    if (changed == true) refresh();
  }

  @override
  Widget build(BuildContext context) {
    // Write affordances (Add) only for the write tier — a manager has READ
    // access but the backend 403s their writes, so don't offer a dead-end action.
    final canWrite = const {
      'super_admin',
      'admin',
    }.contains(context.watch<AppState>().currentUser?.role);
    return AppShell(
      activeNav: 'branches',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs(),
              onClearAll: _hasFilters ? _clearFilters : null,
              heroTag: 'branches-filter-fab',
            )
          : null,
      child: Column(
        key: branchesBodyKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(canWrite),
          Expanded(child: _body(canWrite)),
        ],
      ),
    );
  }

  Widget _header(bool canWrite) {
    return Padding(
      key: branchesHeaderKey,
      // `CF-003` — the body gutter the frames draw, not the app-wide one.
      padding: context.registryHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              // Title + count grouped in an Expanded (NOT a Flexible competing with a
              // Spacer — that splits the free space and leaves the Add button floating
              // mid-row). The Expanded takes all the slack, pinning the button right.
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        'Branches',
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
                  label: 'Add branch',
                  icon: Icons.add,
                  onPressed: _openAdd,
                ),
              ],
            ],
          ),
          if (context.showHeaderSubtitle) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              'Your offices and locations.',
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
      hintText: 'Search branches by name, code, city or manager',
    );
  }

  Widget _body(bool canWrite) {
    Future<PagedResult<Branch>> fetch(int page, int limit) async {
      final api = context.read<BranchApi>();
      final result = await api.listRegistry(
        search: _search,
        name: _fName,
        active: _activeFilter,
        geofence: _geofenceFilter,
        branchType: _typeFilter,
        page: page,
        limit: limit,
      );
      return PagedResult<Branch>(result.items, result.total);
    }

    void updateTotal(int total) {
      if (mounted && total != _total) setState(() => _total = total);
    }

    if (context.useDataTable) {
      final AnvColors c = context.anv.colors;
      // Widths are 60:434's own header cells 600:20082, :20085, :20087,
      // :20089, :20091, :20094, :20097, :20100 — eight of the shipped nine.
      //
      // CITY IS THE NINTH, AND THE FRAME SAYS SO ITSELF. Its scroll note
      // 600:20218 reads: "the shipped table has 9 columns; CITY is dropped here
      // so the remaining eight stay fully visible at 1280. AppPagedDataTable
      // scrolls the row horizontally and shows the bar below whenever the
      // columns overrun the viewport." So CITY is a drawing convenience, not a
      // design decision, and the column stays.
      //
      // It has no drawn width. Rather than invent one, it takes GEOFENCE's 110 —
      // a width this same table already carries — and BRANCH flexes, so the
      // name column absorbs anything above the drawn total. minTableWidth is
      // that total (1089), which is above the 984 a 1280 viewport gives: the
      // table scrolls there, exactly as the note anticipates.
      return Padding(
        // `CF-003` — the table shell is a child of the body at the same
        // inset as the header above it, not flush to the window edge.
        padding: context.registryBodyPadding,
        child: AnvPagedTable<Branch>(
          refreshKey: _refreshKey,
          controller: _listController,
          pageSize: 50,
          minTableWidth: 1089,
          countNoun: 'branch',
          countNounPlural: 'branches',
          loadErrorMessage: 'Could not load branches. Please try again.',
          fetch: fetch,
          onTotalChanged: updateTotal,
          controlBand: Align(
            alignment: Alignment.centerLeft,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 520),
              child: _searchField(),
            ),
          ),
          emptyBuilder: (_) => _emptyState(canWrite),
          // Opening a branch is a READ, so this is not gated on canWrite — which
          // is why the shipped table made the name cell tappable for everyone.
          onRowTap: (Branch b) => _openBranch(b.id),
          columns: <AnvColumn>[
            // 600:20082 carries a funnel, and it is a CONTAINS filter on the name
            // rather than a value set — the 16-Jul-2026 owner order. The frame
            // draws the same trigger for both kinds.
            AnvColumn('BRANCH', flex: 1, filter: _nameFilter()),
            const AnvColumn('CODE', width: 72),
            const AnvColumn('CITY', width: 110),
            const AnvColumn('MANAGER', width: 151),
            const AnvColumn('EMPLOYEES', width: 80, alignEnd: true),
            AnvColumn('GEOFENCE', width: 110, filter: _headerFilter(0)),
            AnvColumn('TYPE', width: 85, filter: _headerFilter(1)),
            AnvColumn('STATUS', width: 89, filter: _headerFilter(2)),
            const AnvColumn('ACTION', width: 55),
          ],
          cellsBuilder: (BuildContext context, Branch b, int _) => <Widget>[
            // 600:20103 is 14/Medium — Branches names its rows a size larger and
            // a weight lighter than Departments does. Measured, not unified.
            Text(
              b.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: AnvType.labelMd.copyWith(color: c.textPrimary),
            ),
            _cellTag(c, b.code), // 600:20105 code-badge
            _cellText(c, b.city),
            _cellText(c, b.managerName),
            AnvTableTag('${b.employeeCount}'), // 600:20110 count-pill
            // 600:20113 / :20117 / :20123 are all Status chip INSTANCES.
            AnvChip(
              label: b.hasLocation ? 'Configured' : 'Not set',
              tone: b.hasLocation ? AnvChipTone.success : AnvChipTone.neutral,
            ),
            b.isDefault
                ? const AnvChip(label: 'Default', tone: AnvChipTone.info)
                : _cellText(c, null),
            AnvChip(
              label: b.isActive ? 'Active' : 'Inactive',
              tone: b.isActive ? AnvChipTone.success : AnvChipTone.neutral,
            ),
            // 600:20127 `row actions` is 32x32 at radius 8 — the chevron's hit
            // area, not a three-dot menu. Branches opens; it does not edit inline.
            IconButton(
              tooltip: 'Open branch',
              icon: const Icon(Icons.chevron_right_rounded, size: 20),
              onPressed: () => _openBranch(b.id),
            ),
          ],
        ),
      );
    }

    return PagedListView<Branch>(
      padding: context.registryBodyPadding,
      // Reset to page 1 whenever the search term changes.
      refreshKey: _refreshKey,
      controller: _listController,
      pageSize: 50,
      onTotalChanged: updateTotal,
      fetch: fetch,
      emptyBuilder: (_) => _emptyState(canWrite),
      itemBuilder: (BuildContext context, Branch b, int i) {
        final String city = (b.city ?? '').trim();
        final String mgr = (b.managerName ?? '').trim();
        final String code = (b.code ?? '').trim();
        // 600:6813 joins the two with a bullet and drops whichever is missing,
        // rather than printing an em dash for an absent manager the way the
        // table's own cell does.
        final String sub = <String>[
          if (city.isNotEmpty) city,
          if (mgr.isNotEmpty) 'Mgr: $mgr',
        ].join(' • ');
        return AnvBranchCard(
          title: b.name,
          icon: Icons.apartment_rounded, // 600:6804 `nav/branches`
          // 600:6809 / 600:6811 — the state and the code sit beside the title.
          meta: <Widget>[
            if (b.isDefault)
              const AnvBranchChip(label: 'Default', tone: AnvChipTone.info),
            if (code.isNotEmpty) AnvBranchChip(label: code),
          ],
          subtitle: sub.isEmpty ? null : sub,
          // 600:6815 / 600:6818 — headcount and geofence, each with a glyph.
          chips: <Widget>[
            AnvBranchChip(
              label:
                  '${b.employeeCount} '
                  '${b.employeeCount == 1 ? 'employee' : 'employees'}',
              icon: Icons.people_alt_outlined,
            ),
            AnvBranchChip(
              label: b.hasLocation ? 'Geofenced' : 'No geofence',
              icon: Icons.location_on_outlined,
            ),
          ],
          // Opening a branch is a READ, so this is not gated on canWrite.
          onTap: () => _openBranch(b.id),
        ).animate().fadeIn(
          duration: AppDuration.entrance,
          delay: (i.clamp(0, 8) * 70).ms,
        );
      },
      // 600:6801 stacks its cards at gap 8.
      separatorHeight: AnvComponentGeometry.branchCardListGap,
    );
  }

  /// A metadata pill, or an em dash. `600:20105` and `600:20110` are the same
  /// 20-tall pill every list frame in this wave uses.
  Widget _cellTag(AnvColors c, String? value) {
    final String v = (value ?? '').trim();
    return v.isEmpty ? _cellText(c, null) : AnvTableTag(v);
  }

  /// `600:20108` — 14/Regular on text/secondary, and an em dash for nothing.
  Widget _cellText(AnvColors c, String? value) {
    final String v = (value ?? '').trim();
    return Text(
      v.isEmpty ? '\u2014' : v,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: AnvType.labelMd.copyWith(
        color: v.isEmpty ? c.textTertiary : c.textSecondary,
        fontWeight: FontWeight.w400,
      ),
    );
  }

  /// The name column's CONTAINS filter, which the frame draws with the same
  /// funnel as the value-set ones (`600:20082`).
  ///
  /// `contains: true` is what makes the funnel draw a text field. Without it an
  /// empty `options` list drew a menu whose only row was "All branches", so
  /// this filter could not be set from the UI at all. The ship-readiness audit
  /// named seven such funnels on Employees and Lead inbox; this is the eighth,
  /// found by checking the class rather than the two instances reported
  /// (`D-397`).
  AnvColumnFilter _nameFilter() => AnvColumnFilter(
    label: 'Branch',
    allLabel: 'All branches',
    value: _fName,
    options: const <AnvFilterOption>[],
    contains: true,
    onChanged: _onNameFilter,
  );

  /// A `FilterSpec` is the compact sheet's shape; `AnvColumnFilter` is the
  /// table header's. The same three value filters drive both.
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

  Widget _emptyState(bool canWrite) => _search.trim().isNotEmpty || _hasFilters
      ? Center(
          child: EmptyState(
            embedded: context.useDataTable,
            title: 'No matches',
            message: 'No branches match the current search and filters.',
            actionLabel: _hasFilters
                ? 'Clear filters & search'
                : 'Clear search',
            onAction: _clearConstraints,
          ),
        )
      : Center(
          child: EmptyState(
            embedded: context.useDataTable,
            title: 'No branches yet',
            message:
                'Add your first office or location to start building your org.',
            actionLabel: canWrite ? 'Add your first branch' : null,
            onAction: canWrite ? _openAdd : null,
          ),
        );
}

/// A branch row: icon tile + name (+ inactive badge) + city/manager + employee &
/// location chips. Tactile hover lift, matching the lead-card recipe.
