import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/branch.dart';
import '../../models/managed_user.dart';
import '../../models/payroll_group.dart';
import '../../services/branch_api.dart';
import '../../services/payroll_group_api.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/form_section.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

// `D-401` — the two page-level blocks this screen insets. Named so the band test
// can measure what the header and the body are actually padded by, and where
// they render, rather than trusting the getter was called.
const Key payrollGroupsHeaderKey = ValueKey<String>('payroll-groups-header');
const Key payrollGroupsBodyKey = ValueKey<String>('payroll-groups-body');

// Human labels for the head calc types (mirror payrollGroups.js / wageComponents.js CALC_TYPES).
// A payroll-group head is NOT bound to the wage_components master — it carries its own calc rule.
const Map<String, String> _kCalcTypes = {
  'fixed': 'Fixed ₹/month',
  'percent_of_ctc': 'Legacy % of CTC — unsupported',
  'percent_of_basic': '% of Basic',
  'percent_of_gross': '% of Gross',
  'balancing': 'Balancing (residual)',
};

// Human labels for the daily-wage proration basis (the locked tenant default is calendar_days;
// per-branch group rules may override). Drives the Day-4 proration divisor.
const Map<String, String> _kDailyWageBases = {
  'calendar_days': 'Calendar days',
  'working_days': 'Working days',
  'fixed_26': 'Fixed 26 days',
  'fixed_custom': 'Fixed custom divisor',
  'flexible_entitlement': 'Calendar days minus flexible offs',
};

// The statutory wage-base flags carried by every head (the columns the Day-4 expander +
// the statutory engines read). Rendered as small on/off pills on the card + switches in the editor.
const List<({String key, String short, String label})> _kHeadFlags = [
  (key: 'is_pf_wage', short: 'PF', label: 'Counts toward PF wage'),
  (key: 'is_esi_wage', short: 'ESI', label: 'Counts toward ESI wage'),
  (key: 'is_bonus_wage', short: 'Bonus', label: 'Counts toward Bonus wage'),
  (
    key: 'is_gratuity_wage',
    short: 'Gratuity',
    label: 'Counts toward Gratuity wage',
  ),
  (key: 'is_lta_eligible', short: 'LTA', label: 'LTA eligible'),
  (key: 'is_taxable', short: 'Taxable', label: 'Taxable'),
];

// The statutory on/off toggles inside config.statutory (a per-statute line is levied only when
// BOTH this toggle AND the employee's own flag are on — Day-4 D4.4).
const List<({String key, String label, String help})> _kStatutoryToggles = [
  (
    key: 'pf_enabled',
    label: 'EPF (Provident Fund)',
    help: 'EPF on earned Basic + DA.',
  ),
  (
    key: 'esi_enabled',
    label: 'ESI',
    help: 'Eligibility on full gross, contribution on earned.',
  ),
  (
    key: 'pt_enabled',
    label: 'Professional Tax',
    help: 'PT slab on full gross.',
  ),
  (
    key: 'lwf_enabled',
    label: 'Labour Welfare Fund',
    help: 'State LWF, where applicable.',
  ),
  (
    key: 'tds_enabled',
    label: 'TDS',
    help: 'Placeholder only — TDS is descoped from the v1 run.',
  ),
];

/// Title-case a snake_case rule token for display ("calendar_month" → "Calendar month").
String _humanizeRuleToken(String s) {
  final clean = s.replaceAll('_', ' ').trim();
  if (clean.isEmpty) return clean;
  return clean[0].toUpperCase() + clean.substring(1);
}

/// Payroll-groups management page (HRMS Phase 3 · Day 3). A payroll_group is a per-tenant
/// COMPENSATION TEMPLATE (gross-wage heads + other-deduction heads + statutory toggles + payroll
/// rules) that branches/employees are assigned to — distinct from the legacy per-employee salary
/// builder, which coexists. Lists every group with its name / employee count / created-edited / an
/// action menu (§2.7), with active/inactive filter + search, footer pagination,
/// and a create/edit side-sheet. Reads are manager-tier; writes (create / edit / deactivate /
/// assign) are admin-tier:
///   • super_admin / admin → create / edit / deactivate / assign employees + branch
///   • manager      → READ-ONLY list (no write actions; backend 403s anyway)
///
/// Bulk-assign is a primary IN-PAGE ACTION on this page (an "Assign employees" button that opens
/// `showAppSideSheet` with a multi-select + branch picker), NOT a separate nav route (Risk L-NAV-1).
class PayrollGroupsPage extends StatefulWidget {
  const PayrollGroupsPage({super.key});

  @override
  State<PayrollGroupsPage> createState() => _PayrollGroupsPageState();
}

class _PayrollGroupsPageState extends State<PayrollGroupsPage> {
  List<PayrollGroup> _items = const [];
  bool _loading = true;
  String? _error;
  bool _didInit = false;

  bool _canWrite =
      false; // super_admin / admin → create / edit / deactivate / assign

  final TextEditingController _searchController = TextEditingController();
  Timer? _searchDebounce;
  String _appliedSearch = '';
  // Active filter: null = all, 'true' = active only, 'false' = inactive only.
  // Default to active-only so the list isn't cluttered with deactivated templates.
  String? _dailyWageBasisFilter;
  String? _epfFilter;
  String? _esiFilter;
  String? _activeFilter = 'true';
  String? _busyId; // a deactivate in flight for this group id

  int _page = 1;
  int _total = 0;
  bool _loadingMore = false;
  int _refreshEpoch = 0;
  int _requestSequence = 0;
  static const int _limit = 50;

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
      _appliedSearch = next;
      _fetch();
    });
  }

  String get _searchText => _appliedSearch;

  Future<void> _fetch({bool append = false}) async {
    final requestId = ++_requestSequence;
    final target = append ? _page + 1 : 1;
    setState(() {
      if (append) {
        _loadingMore = true;
      } else {
        _loading = true;
      }
      _error = null;
    });
    try {
      final res = await _queryGroups(
        page: target,
        limit: _limit,
        search: _searchText,
        dailyWageBasis: _dailyWageBasisFilter,
        epfEnabled: _boolFilter(_epfFilter),
        esiEnabled: _boolFilter(_esiFilter),
        isActive: _activeFilter == null ? null : _activeFilter == 'true',
      );
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _items = append ? [..._items, ...res.items] : res.items;
        _page = res.page;
        _total = res.total;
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
            : 'Could not load payroll groups. Please try again.';
      });
    } catch (_) {
      if (!mounted || requestId != _requestSequence) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        _error = 'Could not load payroll groups. Please try again.';
      });
    }
  }

  bool? _boolFilter(String? value) => value == null ? null : value == 'true';

  /// Search and every registry predicate execute before the server's exact
  /// count and 50-row window, so both table pages and compact append windows
  /// represent the full filtered scope rather than the currently loaded rows.
  Future<PayrollGroupPage> _queryGroups({
    required int page,
    required int limit,
    required String search,
    required String? dailyWageBasis,
    required bool? epfEnabled,
    required bool? esiEnabled,
    required bool? isActive,
  }) => context.read<PayrollGroupApi>().listRegistry(
    search: search,
    dailyWageBasis: dailyWageBasis,
    epfEnabled: epfEnabled,
    esiEnabled: esiEnabled,
    isActive: isActive,
    page: page,
    limit: limit,
  );

  void _changeFilter(VoidCallback change) {
    setState(() {
      change();
      _page = 1;
    });
    _fetch();
  }

  void _onPickDailyWageBasis(String? id) {
    if (id == _dailyWageBasisFilter) return;
    _changeFilter(() => _dailyWageBasisFilter = id);
  }

  void _onPickEpf(String? id) {
    if (id == _epfFilter) return;
    _changeFilter(() => _epfFilter = id);
  }

  void _onPickEsi(String? id) {
    if (id == _esiFilter) return;
    _changeFilter(() => _esiFilter = id);
  }

  void _onPickActive(String? id) {
    if (id == _activeFilter) return;
    _changeFilter(() => _activeFilter = id);
  }

  bool get _hasAppliedFilters =>
      _searchText.isNotEmpty ||
      _dailyWageBasisFilter != null ||
      _epfFilter != null ||
      _esiFilter != null ||
      _activeFilter != null;

  void _clearFiltersAndSearch() {
    _searchController.clear();
    _searchDebounce?.cancel();
    setState(() {
      _appliedSearch = '';
      _dailyWageBasisFilter = null;
      _epfFilter = null;
      _esiFilter = null;
      _activeFilter = null;
      _page = 1;
      _total = 0;
      _items = const [];
      _loadingMore = false;
      _refreshEpoch++;
    });
    _fetch();
  }

  Future<void> _openEditor({PayrollGroup? existing}) async {
    if (!_canWrite) return;
    final saved = await showAppSideSheet<bool>(
      context,
      child: _PayrollGroupEditor(existing: existing),
    );
    if (saved == true) await _fetch();
  }

  Future<void> _openAssign(PayrollGroup g) async {
    if (!_canWrite) return;
    final assigned = await showAppSideSheet<bool>(
      context,
      child: _AssignEmployeesSheet(group: g),
    );
    // Re-fetch so the employee_count badge reflects the new assignments.
    if (assigned == true) await _fetch();
  }

  Future<void> _deactivate(PayrollGroup g) async {
    if (!_canWrite || _busyId != null) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => HrmsClayAlertDialog(
        backgroundColor: context.colors.surface,
        title: const Text('Deactivate this group?'),
        content: Text(
          '"${g.name}" will be hidden from new payroll runs. You can re-activate it '
          'later. A group still assigned to any branch or employee cannot be deactivated.',
        ),
        actions: [
          AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.tertiary,
            onPressed: () => Navigator.pop(ctx, false),
          ),
          AppButton(
            label: 'Deactivate',
            icon: Icons.block_rounded,
            variant: AppButtonVariant.danger,
            keepLabelOnMobile: true,
            onPressed: () => Navigator.pop(ctx, true),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(() => _busyId = g.id);
    try {
      await context.read<PayrollGroupApi>().deactivate(g.id);
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.success(context, 'Deactivated "${g.name}".');
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (e.response?.statusCode == 409 && code == 'group_in_use') {
        AppSnack.error(
          context,
          'This group is still assigned to a branch or employee. Re-assign them first.',
        );
      } else {
        AppSnack.error(context, 'Could not deactivate. Please try again.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not deactivate. Please try again.');
    }
  }

  Future<void> _reactivate(PayrollGroup g) async {
    if (!_canWrite || _busyId != null) return;
    setState(() => _busyId = g.id);
    try {
      await context.read<PayrollGroupApi>().reactivate(g.id);
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.success(context, 'Re-activated "${g.name}".');
      await _fetch();
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not re-activate. Please try again.');
    }
  }

  // ── Filters (FilterToolbar dropdown + the mobile FilterFab) ─────────────────
  List<FilterSpec> _filterSpecs() => [
    FilterSpec(
      label: 'Daily wage basis',
      allLabel: 'All daily wage bases',
      icon: Icons.calendar_month_outlined,
      value: _dailyWageBasisFilter,
      options: [
        for (final entry in _kDailyWageBases.entries)
          AppSearchableItem<String?>(entry.key, entry.value),
      ],
      onChanged: _onPickDailyWageBasis,
    ),
    FilterSpec(
      label: 'EPF',
      allLabel: 'All EPF states',
      icon: Icons.account_balance_outlined,
      value: _epfFilter,
      options: const [
        AppSearchableItem<String?>('true', 'Enabled'),
        AppSearchableItem<String?>('false', 'Disabled'),
      ],
      onChanged: _onPickEpf,
    ),
    FilterSpec(
      label: 'ESI',
      allLabel: 'All ESI states',
      icon: Icons.health_and_safety_outlined,
      value: _esiFilter,
      options: const [
        AppSearchableItem<String?>('true', 'Enabled'),
        AppSearchableItem<String?>('false', 'Disabled'),
      ],
      onChanged: _onPickEsi,
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _activeFilter,
      options: const [
        AppSearchableItem<String?>('true', 'Active'),
        AppSearchableItem<String?>('false', 'Inactive'),
      ],
      onChanged: _onPickActive,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'payroll-groups',
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(filters: _filterSpecs())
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
        // `D-401` — the page gutter and the body's top pad now live on the
        // header / body sections themselves, so the scroll view keeps only its
        // tail.
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          AttendanceContent(
            // The shared wrapper's own inset is the app-wide 16/24 banded on
            // `Responsive`'s 900 edge — the scheme the contract replaced. Switch
            // it off here and spend the inset in this page's own keyed blocks;
            // the shared widget itself is not edited.
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageHeader(),
                Padding(
                  key: payrollGroupsBodyKey,
                  // The header already spent the body's top pad and the section
                  // gap below itself, so the card body starts flush under it.
                  padding: context.workforceBodyPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_items.isNotEmpty) ...[
                        _insightStrip(),
                        SizedBox(height: context.workforceGap),
                      ],
                      _filterRow(),
                      SizedBox(height: context.workforceGap),
                      if (_items.isEmpty)
                        _empty()
                      else ...[
                        _countLine(),
                        const SizedBox(height: AppSpacing.sm),
                        for (final g in _items) ...[
                          _card(g),
                          const SizedBox(height: AppSpacing.md),
                        ],
                        if (_items.length < _total) _loadMoreButton(),
                      ],
                    ],
                  ),
                ),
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
        padding: const EdgeInsets.only(bottom: AppSpacing.xxl),
        children: [
          AttendanceContent(
            horizontalPadding: 0,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _pageHeader(),
                Padding(
                  key: payrollGroupsBodyKey,
                  // `D-401` — the table shell is a child of the body at the
                  // SAME inset as the page header, not flush to the window
                  // edge. Before this the header sat inside the shared wrapper
                  // and the table sat outside it, so the column titles and the
                  // page title started at different x on every band.
                  padding: context.workforceBodyPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_items.isNotEmpty) ...[
                        _insightStrip(),
                        SizedBox(height: context.workforceGap),
                      ],
                      _registryTable(tableFilters),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _registryTable(List<FilterSpec> tableFilters) =>
      AppPagedDataTable<PayrollGroup>(
        naturalHeight: true,
        pageSize: _limit,
        minTableWidth: 1960,
        refreshKey: (
          _refreshEpoch,
          _searchText,
          _dailyWageBasisFilter,
          _epfFilter,
          _esiFilter,
          _activeFilter,
        ),
        fetch: _pagedGroups,
        columnFilters: {
          4: tableFilters[0],
          5: tableFilters[1],
          6: tableFilters[2],
          10: tableFilters[3],
        },
        controlBand: _filterRow(),
        emptyBuilder: (_) => _empty(embedded: true),
        columns: const [
          DataColumn(label: Text('GROUP')),
          DataColumn(label: Text('EMPLOYEES'), numeric: true),
          DataColumn(label: Text('GROSS HEADS'), numeric: true),
          DataColumn(label: Text('DEDUCTION HEADS'), numeric: true),
          DataColumn(label: Text('DAILY WAGE BASIS')),
          DataColumn(label: Text('EPF')),
          DataColumn(label: Text('ESI')),
          DataColumn(label: Text('PT')),
          DataColumn(label: Text('LWF')),
          DataColumn(label: Text('TDS')),
          DataColumn(label: Text('STATUS')),
          DataColumn(label: Text('CREATED')),
          DataColumn(label: Text('UPDATED')),
          DataColumn(label: Text('ACTION')),
        ],
        cellsBuilder: (context, group, _) {
          return [
            DataCell(_tableText(group.name, maxWidth: 220)),
            DataCell(Text('${group.employeeCount}')),
            DataCell(Text('${group.config.grossWagesHeads.length}')),
            DataCell(Text('${group.config.otherDeductionHeads.length}')),
            DataCell(
              _tableText(
                _kDailyWageBases[group.config.rules.dailyWageBasis] ??
                    _humanizeRuleToken(group.config.rules.dailyWageBasis),
                maxWidth: 180,
              ),
            ),
            DataCell(_statutoryFlag(group.config.statutory.pfEnabled)),
            DataCell(_statutoryFlag(group.config.statutory.esiEnabled)),
            DataCell(_statutoryFlag(group.config.statutory.ptEnabled)),
            DataCell(_statutoryFlag(group.config.statutory.lwfEnabled)),
            DataCell(_statutoryFlag(group.config.statutory.tdsEnabled)),
            DataCell(_statusChip(group.isActive)),
            DataCell(Text(_dateValue(group.createdAt))),
            DataCell(Text(_dateValue(group.updatedAt))),
            DataCell(_tableActions(group)),
          ];
        },
      );

  Future<PagedResult<PayrollGroup>> _pagedGroups(int page, int limit) async {
    final result = await _queryGroups(
      page: page,
      limit: limit,
      search: _searchText,
      dailyWageBasis: _dailyWageBasisFilter,
      epfEnabled: _boolFilter(_epfFilter),
      esiEnabled: _boolFilter(_esiFilter),
      isActive: _activeFilter == null ? null : _activeFilter == 'true',
    );
    return PagedResult(result.items, result.total);
  }

  Widget _statutoryFlag(bool enabled) => Text(enabled ? 'Enabled' : 'Disabled');

  Widget _tableText(String value, {required double maxWidth}) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: maxWidth),
    child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
  );

  String _dateValue(DateTime? value) => value == null ? '—' : formatDate(value);

  Widget _tableActions(PayrollGroup group) {
    if (!_canWrite) return const Text('—');
    if (_busyId == group.id) {
      return const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 2.4),
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (group.isActive) ...[
          AppButton(
            label: 'Assign employees',
            icon: Icons.person_add_alt_1_outlined,
            forceIconOnly: true,
            onPressed: () => _openAssign(group),
          ),
          const SizedBox(width: AppSpacing.xs),
        ],
        AppButton(
          label: 'Edit',
          icon: Icons.edit_outlined,
          variant: AppButtonVariant.secondary,
          forceIconOnly: true,
          onPressed: () => _openEditor(existing: group),
        ),
        const SizedBox(width: AppSpacing.xs),
        AppButton(
          label: group.isActive ? 'Deactivate' : 'Re-activate',
          icon: group.isActive
              ? Icons.block_rounded
              : Icons.restart_alt_rounded,
          variant: AppButtonVariant.tertiary,
          forceIconOnly: true,
          onPressed: group.isActive
              ? () => _deactivate(group)
              : () => _reactivate(group),
        ),
      ],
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

  // Header + the approved W6 notice. Built together because the page renders
  // this in BOTH table and card mode, and the notice must not drift between them.
  Widget _pageHeader() => Padding(
    key: payrollGroupsHeaderKey,
    // `D-401` — the W4 workforce body: 28 across and 24 down on tablet and
    // desktop at gap 16, 16 across and down at gap 12 on a phone. Banded by
    // `anvBandFor` (320-599 / 600-1023 / 1024+), NOT by `Responsive`, whose
    // single edge at 900 hands a 700px window a phone's inset and a 1000px one
    // a desktop's.
    padding: context.workforceHeaderPadding,
    child: const Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        AttendancePageHeader(
          icon: Icons.workspaces_outline,
          title: 'Payroll groups',
        ),
        SizedBox(height: AppSpacing.lg),
        AppInlineNotice(
          title:
              'Moving someone between groups does not change a run that is '
              'already finalized or paid.',
          message:
              'It applies from the next run that is computed. A finalized run '
              'keeps the rules it was computed under.',
        ),
      ],
    ),
  );

  // A compact Claymorphism insight strip built from the shared StatGrid + StatTile
  // (KPI cards) — gives the page an at-a-glance "template health"
  // read (active templates, employees assigned, statutory coverage) instead of
  // opening on a bare list. Computed from the loaded page only (honest, no guessing).
  Widget _insightStrip() {
    final activeCount = _items.where((g) => g.isActive).length;
    final assigned = _items.fold<int>(0, (sum, g) => sum + g.employeeCount);
    final statutoryGroups = _items
        .where(
          (g) =>
              g.config.statutory.pfEnabled ||
              g.config.statutory.esiEnabled ||
              g.config.statutory.ptEnabled ||
              g.config.statutory.lwfEnabled ||
              g.config.statutory.tdsEnabled,
        )
        .length;
    return StatGrid(
      mobileCols: 3,
      tabletCols: 3,
      desktopCols: 3,
      children: [
        StatTile(
          label: 'Active templates',
          value: '$activeCount',
          color: AppColors.success,
          icon: Icons.workspaces_outline,
          caption: _total > _items.length ? 'On this page' : null,
        ),
        StatTile(
          label: 'Employees assigned',
          value: '$assigned',
          color: AppColors.primary,
          icon: Icons.groups_outlined,
          caption: 'Direct + branch defaults',
        ),
        StatTile(
          label: 'With statutory',
          value: '$statutoryGroups',
          color: AppColors.tertiary,
          icon: Icons.verified_outlined,
          caption: 'PF / ESI / PT / LWF',
        ),
      ],
    );
  }

  // One shared source supplies the desktop header funnels and compact FilterFab.
  // The attached band keeps only group-name search plus the admin action.
  Widget _filterRow() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search group name...',
    filters: _filterSpecs(),
    externalCompactFilterTrigger: true,
    actions: [
      if (_canWrite)
        AppButton(
          label: 'New group',
          icon: Icons.add_rounded,
          onPressed: () => _openEditor(),
        ),
    ],
  );

  Widget _countLine() {
    final total = _total;
    final word = total == 1 ? 'group' : 'groups';
    return Text(
      _searchText.isNotEmpty ? '$total matching $word' : '$total $word',
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 12.5,
        fontWeight: FontWeight.w700,
      ),
    );
  }

  Widget _empty({bool embedded = false}) {
    if (_hasAppliedFilters) {
      return Padding(
        padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
        child: EmptyState(
          embedded: embedded,
          title: 'No matching groups',
          message: 'Clear filters and search to see all payroll groups.',
          actionLabel: 'Clear filters & search',
          onAction: _clearFiltersAndSearch,
        ),
      );
    }
    return Padding(
      padding: EdgeInsets.only(top: embedded ? 0 : AppSpacing.lg),
      child: EmptyState(
        embedded: embedded,
        title: 'No payroll groups',
        message: _canWrite
            ? 'Create your first compensation template, then assign branches and employees to it.'
            : 'No payroll groups are configured for the selected filters.',
        actionLabel: _canWrite ? 'New group' : null,
        onAction: _canWrite ? () => _openEditor() : null,
      ),
    );
  }

  Widget _card(PayrollGroup g) {
    final colors = context.colors;
    final busy = _busyId == g.id;
    final cfg = g.config;
    final headCount =
        cfg.grossWagesHeads.length + cfg.otherDeductionHeads.length;
    final statutoryOn = [
      if (cfg.statutory.pfEnabled) 'PF',
      if (cfg.statutory.esiEnabled) 'ESI',
      if (cfg.statutory.ptEnabled) 'PT',
      if (cfg.statutory.lwfEnabled) 'LWF',
      if (cfg.statutory.tdsEnabled) 'TDS',
    ];

    return HrmsClaySurface(
      accent: AppColors.primary,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Title row: group name + active/inactive chip.
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Text(
                    g.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                _statusChip(g.isActive),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            // Employee count + created/edited (§2.7 columns, stacked for narrow cards).
            Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.xs,
              children: [
                _meta(
                  Icons.groups_outlined,
                  '${g.employeeCount} ${g.employeeCount == 1 ? 'employee' : 'employees'}',
                ),
                _meta(
                  Icons.layers_outlined,
                  '$headCount ${headCount == 1 ? 'head' : 'heads'}',
                ),
                _meta(Icons.event_note_outlined, _createdEdited(g)),
              ],
            ),
            if (statutoryOn.isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.xs,
                runSpacing: AppSpacing.xs,
                children: [for (final s in statutoryOn) _statutePill(s)],
              ),
            ],
            _rulesPreview(cfg),
            if (_canWrite) ...[
              const SizedBox(height: AppSpacing.md),
              busy
                  ? const Align(
                      alignment: Alignment.centerRight,
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.4),
                      ),
                    )
                  : Wrap(
                      alignment: WrapAlignment.end,
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.xs,
                      children: [
                        if (g.isActive)
                          AppButton(
                            label: 'Assign employees',
                            icon: Icons.person_add_alt_1_outlined,
                            onPressed: () => _openAssign(g),
                          ),
                        AppButton(
                          label: 'Edit',
                          icon: Icons.edit_outlined,
                          variant: AppButtonVariant.secondary,
                          onPressed: () => _openEditor(existing: g),
                        ),
                        if (g.isActive)
                          AppButton(
                            label: 'Deactivate',
                            icon: Icons.block_rounded,
                            variant: AppButtonVariant.tertiary,
                            onPressed: () => _deactivate(g),
                          )
                        else
                          AppButton(
                            label: 'Re-activate',
                            icon: Icons.restart_alt_rounded,
                            variant: AppButtonVariant.tertiary,
                            onPressed: () => _reactivate(g),
                          ),
                      ],
                    ),
            ],
          ],
        ),
      ),
    );
  }

  // The shared AppChip (Risk H-THEME-1) — NO local status-badge styling. Active/inactive
  // each pair a colour variant with an icon so the state never reads by colour alone (§5.4).
  Widget _statusChip(bool isActive) => isActive
      ? const AppChip(
          label: 'Active',
          variant: AppChipVariant.success,
          icon: Icons.check_circle_outline_rounded,
        )
      : const AppChip(
          label: 'Inactive',
          variant: AppChipVariant.neutral,
          icon: Icons.pause_circle_outline_rounded,
        );

  Widget _meta(IconData icon, String text) {
    final colors = context.colors;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 14, color: colors.textTertiary),
        const SizedBox(width: 5),
        Flexible(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }

  /// The statutory on/off pill — shared [AppChip] dense info variant (§1.2 chip system).
  Widget _statutePill(String short) =>
      AppChip(label: short, variant: AppChipVariant.info, dense: true);

  /// A one-line rules preview (daily-wage basis · cycle · rounding) so the card
  /// communicates HOW the template pays without opening the editor. These live in
  /// config.rules and were previously invisible on the list. Human-readable labels
  /// via [_kDailyWageBases] + [_humanizeRuleToken]; hidden entirely when empty.
  Widget _rulesPreview(PayrollGroupConfig cfg) {
    final parts = <String>[
      if ((cfg.rules.dailyWageBasis).trim().isNotEmpty)
        _kDailyWageBases[cfg.rules.dailyWageBasis] ??
            _humanizeRuleToken(cfg.rules.dailyWageBasis),
      if ((cfg.rules.cycle ?? '').trim().isNotEmpty)
        _humanizeRuleToken(cfg.rules.cycle!),
      if ((cfg.rules.rounding ?? '').trim().isNotEmpty)
        _humanizeRuleToken(cfg.rules.rounding!),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Row(
        children: [
          Icon(
            Icons.rule_folder_outlined,
            size: 14,
            color: colors.textTertiary,
          ),
          const SizedBox(width: 5),
          Expanded(
            child: Text(
              parts.join('  ·  '),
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
    );
  }

  // §2.7 "Created / Edited" column: prefer "Edited <date>" when the group has been touched
  // since creation, else "Created <date>". Falls back gracefully when timestamps are missing.
  // Dates via the canonical `formatDate` (§4.7 — never a hand-rolled `_fmtDate`).
  String _createdEdited(PayrollGroup g) {
    final created = g.createdAt;
    final updated = g.updatedAt;
    if (updated != null &&
        (created == null ||
            updated.isAfter(created.add(const Duration(seconds: 1))))) {
      return 'Edited ${formatDate(updated)}';
    }
    if (created != null) return 'Created ${formatDate(created)}';
    if (updated != null) return 'Edited ${formatDate(updated)}';
    return 'No date';
  }

  Widget _retry(String message) => AppErrorState(
    title: 'Could not load payroll groups',
    message: message,
    onRetry: () => _fetch(),
  );
}

// ── A single editable head row in the form (gross-wage / other-deduction). ─────────────────────
// A mutable draft of [PayrollHead] the editor mutates in place; serialised to PayrollHead on save.
class _HeadDraft {
  _HeadDraft({
    String? key,
    String? name,
    this.calcType = 'fixed',
    String? calcValue,
    Map<String, bool>? flags,
  }) : key = TextEditingController(text: key ?? ''),
       name = TextEditingController(text: name ?? ''),
       calcValue = TextEditingController(text: calcValue ?? ''),
       flags =
           flags ?? {for (final f in _kHeadFlags) f.key: f.key == 'is_taxable'};

  final TextEditingController key;
  final TextEditingController name;
  String calcType;
  final TextEditingController calcValue;
  final Map<String, bool> flags;

  bool get isPercent => calcType.startsWith('percent_');
  bool get needsValue => isPercent || calcType == 'fixed';

  factory _HeadDraft.from(PayrollHead h) => _HeadDraft(
    key: h.key,
    name: h.name,
    calcType: h.calcType,
    calcValue: h.calcValue != null ? _trimNum(h.calcValue!) : '',
    flags: {for (final f in _kHeadFlags) f.key: _flagOf(h, f.key)},
  );

  static bool _flagOf(PayrollHead h, String key) => switch (key) {
    'is_pf_wage' => h.isPfWage,
    'is_esi_wage' => h.isEsiWage,
    'is_bonus_wage' => h.isBonusWage,
    'is_gratuity_wage' => h.isGratuityWage,
    'is_lta_eligible' => h.isLtaEligible,
    'is_taxable' => h.isTaxable,
    _ => false,
  };

  void dispose() {
    key.dispose();
    name.dispose();
    calcValue.dispose();
  }

  static String _trimNum(num n) {
    final d = n.toDouble();
    return d == d.roundToDouble() ? d.toInt().toString() : d.toString();
  }
}

/// Create / edit side-sheet for a payroll group (admin-tier). Builds the whole `config` template —
/// gross-wage heads + other-deduction heads + statutory toggles + rule fields — and POSTs/PATCHes it
/// in one shot (config REPLACES wholesale; no per-key merge). Mirrors the wage-component editor's
/// client-side percent-coherence so the user gets an inline message instead of an avoidable 400; a
/// 409 duplicate_name surfaces a clear message. Pops `true` on a successful save so the list refreshes.
class _PayrollGroupEditor extends StatefulWidget {
  const _PayrollGroupEditor({this.existing});

  final PayrollGroup? existing;

  bool get isEdit => existing != null;

  @override
  State<_PayrollGroupEditor> createState() => _PayrollGroupEditorState();
}

class _PayrollGroupEditorState extends State<_PayrollGroupEditor> {
  late final TextEditingController _name;
  late final List<_HeadDraft> _grossHeads;
  late final List<_HeadDraft> _deductionHeads;
  late final Map<String, bool> _statutory;
  bool _pfApplyWageCeiling = false;

  late String _dailyWageBasis;
  late final TextEditingController _fixedDivisor;
  late String _unusedFlexOffAction;
  late final TextEditingController _unusedFlexOffMultiplier;
  late final TextEditingController _offDayMultiplier;
  late final TextEditingController _otModel;
  late final TextEditingController _rounding;
  late final TextEditingController _cycle;

  bool _saving = false;
  String? _formError; // inline coherence / validation message

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    final cfg = e?.config ?? const PayrollGroupConfig();
    _name = TextEditingController(text: e?.name ?? '');
    _grossHeads = [for (final h in cfg.grossWagesHeads) _HeadDraft.from(h)];
    _deductionHeads = [
      for (final h in cfg.otherDeductionHeads) _HeadDraft.from(h),
    ];
    _statutory = {
      'pf_enabled': cfg.statutory.pfEnabled,
      'esi_enabled': cfg.statutory.esiEnabled,
      'pt_enabled': cfg.statutory.ptEnabled,
      'lwf_enabled': cfg.statutory.lwfEnabled,
      'tds_enabled': cfg.statutory.tdsEnabled,
    };
    _pfApplyWageCeiling = cfg.statutory.pfApplyWageCeiling;
    _dailyWageBasis = cfg.rules.dailyWageBasis;
    _fixedDivisor = TextEditingController(
      text: cfg.rules.fixedDivisor?.toString() ?? '',
    );
    _unusedFlexOffAction = cfg.rules.unusedFlexOffAction;
    _unusedFlexOffMultiplier = TextEditingController(
      text: cfg.rules.unusedFlexOffMultiplier != null
          ? _HeadDraft._trimNum(cfg.rules.unusedFlexOffMultiplier!)
          : '',
    );
    _offDayMultiplier = TextEditingController(
      text: cfg.rules.offDayMultiplier != null
          ? _HeadDraft._trimNum(cfg.rules.offDayMultiplier!)
          : '',
    );
    _otModel = TextEditingController(text: cfg.rules.otModel ?? '');
    _rounding = TextEditingController(text: cfg.rules.rounding ?? '');
    _cycle = TextEditingController(text: cfg.rules.cycle ?? 'calendar_month');
  }

  @override
  void dispose() {
    _name.dispose();
    for (final h in _grossHeads) {
      h.dispose();
    }
    for (final h in _deductionHeads) {
      h.dispose();
    }
    _offDayMultiplier.dispose();
    _fixedDivisor.dispose();
    _unusedFlexOffMultiplier.dispose();
    _otModel.dispose();
    _rounding.dispose();
    _cycle.dispose();
    super.dispose();
  }

  void _addHead(List<_HeadDraft> into) =>
      setState(() => into.add(_HeadDraft()));

  void _removeHead(List<_HeadDraft> from, _HeadDraft h) {
    setState(() => from.remove(h));
    h.dispose();
  }

  // Build a PayrollHead from a draft, enforcing client-side percent-coherence (percent_* needs a
  // value 0–1000; fixed/balancing forbid one). Returns null + sets _formError on the first problem.
  PayrollHead? _headFromDraft(_HeadDraft d, {required String table}) {
    final key = d.key.text.trim();
    final name = d.name.text.trim();
    if (key.isEmpty || name.isEmpty) {
      setState(() => _formError = 'Every $table head needs a key and a name.');
      return null;
    }
    if (d.calcType == 'percent_of_ctc') {
      setState(
        () => _formError =
            'Head "$name" uses legacy % of CTC, which payroll cannot calculate. Change it to % of Gross, % of Basic, Fixed, or Balancing.',
      );
      return null;
    }
    double? value;
    if (d.isPercent) {
      final v = double.tryParse(d.calcValue.text.trim());
      if (v == null || v < 0 || v > 1000) {
        setState(
          () => _formError =
              'Head "$name" is a percentage — enter a value between 0 and 1000.',
        );
        return null;
      }
      value = v;
    } else if (d.calcType == 'fixed') {
      final v = double.tryParse(d.calcValue.text.trim());
      if (v == null || v < 0) {
        setState(
          () => _formError =
              'Fixed head "$name" needs a non-negative rupee amount.',
        );
        return null;
      }
      value = v;
    }
    return PayrollHead(
      key: key,
      name: name,
      calcType: d.calcType,
      calcValue: value, // fixed/percent carry a value; balancing carries null
      isPfWage: d.flags['is_pf_wage'] ?? false,
      isEsiWage: d.flags['is_esi_wage'] ?? false,
      isBonusWage: d.flags['is_bonus_wage'] ?? false,
      isGratuityWage: d.flags['is_gratuity_wage'] ?? false,
      isLtaEligible: d.flags['is_lta_eligible'] ?? false,
      isTaxable: d.flags['is_taxable'] ?? true,
    );
  }

  PayrollGroupConfig? _buildConfig() {
    final gross = <PayrollHead>[];
    for (final d in _grossHeads) {
      final h = _headFromDraft(d, table: 'gross-wage');
      if (h == null) return null;
      gross.add(h);
    }
    final deductions = <PayrollHead>[];
    for (final d in _deductionHeads) {
      final h = _headFromDraft(d, table: 'other-deduction');
      if (h == null) return null;
      deductions.add(h);
    }
    if (_dailyWageBasis == 'fixed_custom') {
      final divisor = int.tryParse(_fixedDivisor.text.trim());
      if (divisor == null || divisor < 1 || divisor > 31) {
        setState(() => _formError = 'Fixed divisor must be from 1 to 31.');
        return null;
      }
    }
    if (_unusedFlexOffAction == 'cash') {
      final multiplier = double.tryParse(_unusedFlexOffMultiplier.text.trim());
      if (multiplier == null || multiplier <= 0 || multiplier > 10) {
        setState(
          () => _formError =
              'Unused flexible-off cash multiplier must be above 0 and at most 10.',
        );
        return null;
      }
    }
    return PayrollGroupConfig(
      grossWagesHeads: gross,
      otherDeductionHeads: deductions,
      statutory: PayrollStatutory(
        pfEnabled: _statutory['pf_enabled'] ?? false,
        esiEnabled: _statutory['esi_enabled'] ?? false,
        ptEnabled: _statutory['pt_enabled'] ?? false,
        lwfEnabled: _statutory['lwf_enabled'] ?? false,
        tdsEnabled: _statutory['tds_enabled'] ?? false,
        pfApplyWageCeiling: _pfApplyWageCeiling,
      ),
      rules: PayrollRules(
        dailyWageBasis: _dailyWageBasis,
        fixedDivisor: _dailyWageBasis == 'fixed_custom'
            ? int.tryParse(_fixedDivisor.text.trim())
            : null,
        unusedFlexOffAction: _unusedFlexOffAction,
        unusedFlexOffMultiplier: _unusedFlexOffAction == 'cash'
            ? double.tryParse(_unusedFlexOffMultiplier.text.trim())
            : null,
        offDayMultiplier: double.tryParse(_offDayMultiplier.text.trim()),
        otModel: _otModel.text.trim().isEmpty ? null : _otModel.text.trim(),
        rounding: _rounding.text.trim().isEmpty ? null : _rounding.text.trim(),
        cycle: _cycle.text.trim().isEmpty ? null : _cycle.text.trim(),
      ),
    );
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _formError = null);

    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _formError = 'Enter a name for the group.');
      return;
    }
    final config = _buildConfig();
    if (config == null) return; // _formError already set by _buildConfig

    setState(() => _saving = true);
    final api = context.read<PayrollGroupApi>();
    try {
      if (widget.isEdit) {
        await api.update(
          widget.existing!.id,
          name: name,
          config: config.toJson(),
        );
      } else {
        await api.create(name: name, config: config.toJson());
      }
      if (!mounted) return;
      AppSnack.success(
        context,
        widget.isEdit ? 'Group updated.' : 'Group created.',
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
      AppSnack.error(context, 'Could not save the group. Please try again.');
    }
  }

  void _handleDioError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    if (e.response?.statusCode == 409 && code == 'duplicate_name') {
      setState(
        () => _formError =
            'A group with this name already exists. Pick a different name.',
      );
      AppSnack.error(context, 'That name is already used by another group.');
      return;
    }
    if (code == 'invalid_body') {
      setState(
        () => _formError =
            'Check the heads — a percentage head needs a value, fixed/balancing heads must not.',
      );
      AppSnack.error(context, 'Please fix the highlighted fields.');
      return;
    }
    if (e.type == DioExceptionType.connectionError) {
      AppSnack.error(
        context,
        'Could not reach the server. Check your connection.',
      );
      return;
    }
    AppSnack.error(context, 'Could not save the group. Please try again.');
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: widget.isEdit ? 'Edit payroll group' : 'New payroll group',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _identitySection(),
              const SizedBox(height: AppSpacing.lg),
              _headsSection(
                title: 'Gross-wage heads',
                subtitle:
                    'Earnings that build the gross (Basic, HRA, allowances…)',
                icon: Icons.add_chart_outlined,
                heads: _grossHeads,
                addLabel: 'Add gross-wage head',
              ),
              const SizedBox(height: AppSpacing.lg),
              _headsSection(
                title: 'Other-deduction heads',
                subtitle: 'Non-statutory deductions (advances, recoveries…)',
                icon: Icons.remove_circle_outline,
                heads: _deductionHeads,
                addLabel: 'Add deduction head',
              ),
              const SizedBox(height: AppSpacing.lg),
              _statutorySection(),
              const SizedBox(height: AppSpacing.lg),
              _rulesSection(),
              if (_formError != null) ...[
                const SizedBox(height: AppSpacing.md),
                _errorLine(_formError!),
              ],
              const SizedBox(height: AppSpacing.xl),
              AppButton(
                label: widget.isEdit ? 'Save changes' : 'Create group',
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

  Widget _identitySection() => FormSection(
    title: 'Group',
    subtitle: 'A reusable compensation template',
    icon: Icons.workspaces_outline,
    children: [
      AppTextField(
        controller: _name,
        label: 'Group name *',
        hint: 'e.g. Factory Workers — Monthly',
        icon: Icons.label_outline_rounded,
      ),
    ],
  );

  Widget _headsSection({
    required String title,
    required String subtitle,
    required IconData icon,
    required List<_HeadDraft> heads,
    required String addLabel,
  }) {
    return FormSection(
      title: title,
      subtitle: subtitle,
      icon: icon,
      children: [
        if (heads.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Text(
              'No heads yet.',
              style: TextStyle(
                color: context.colors.textTertiary,
                fontSize: 13,
              ),
            ),
          )
        else
          for (var i = 0; i < heads.length; i++) ...[
            if (i > 0) const SizedBox(height: AppSpacing.md),
            _headRow(heads, heads[i]),
          ],
        const SizedBox(height: AppSpacing.md),
        AppButton(
          label: addLabel,
          icon: Icons.add_rounded,
          variant: AppButtonVariant.secondary,
          onPressed: () => _addHead(heads),
        ),
      ],
    );
  }

  Widget _headRow(List<_HeadDraft> owner, _HeadDraft d) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfaceMuted.withValues(
          alpha: colors.isDark ? 0.4 : 0.55,
        ),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: AppTextField(
                  controller: d.key,
                  label: 'Key *',
                  hint: 'e.g. HRA',
                  icon: Icons.key_outlined,
                  textCapitalization: TextCapitalization.characters,
                  inputFormatters: [
                    FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_]')),
                    TextInputFormatter.withFunction(
                      (oldV, newV) =>
                          newV.copyWith(text: newV.text.toUpperCase()),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Remove head',
                icon: const Icon(Icons.delete_outline_rounded),
                color: AppColors.error,
                onPressed: () => _removeHead(owner, d),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          AppTextField(
            controller: d.name,
            label: 'Name *',
            hint: 'e.g. House Rent Allowance',
            icon: Icons.label_outline_rounded,
          ),
          const SizedBox(height: AppSpacing.sm),
          AppSearchableSelect<String>(
            value: d.calcType,
            label: 'Calculation type',
            icon: Icons.calculate_outlined,
            items: [
              for (final e in _kCalcTypes.entries)
                AppSearchableItem(e.key, e.value),
            ],
            onChanged: (v) {
              if (v == null) return;
              setState(() {
                d.calcType = v;
                _formError = null;
                if (!d.needsValue) d.calcValue.clear();
              });
            },
          ),
          if (d.needsValue) ...[
            const SizedBox(height: AppSpacing.sm),
            AppTextField(
              controller: d.calcValue,
              label: d.isPercent ? 'Percentage (%) *' : 'Amount (₹) *',
              hint: d.isPercent ? 'e.g. 40' : 'e.g. 1500',
              icon: d.isPercent
                  ? Icons.percent_rounded
                  : Icons.currency_rupee_rounded,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
              ],
              helper: d.isPercent
                  ? 'Required for a percentage head (0–1000).'
                  : 'Fixed rupee amount per payroll cycle.',
              onChanged: (_) {
                if (_formError != null) setState(() => _formError = null);
              },
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          // Statutory wage-base flags for this head (which bases it counts toward).
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            children: [for (final f in _kHeadFlags) _flagToggle(d, f)],
          ),
        ],
      ),
    );
  }

  Widget _flagToggle(
    _HeadDraft d,
    ({String key, String short, String label}) f,
  ) {
    final colors = context.colors;
    final on = d.flags[f.key] ?? false;
    final clayEnabled = context.isHrmsClay;
    final activeFill = clayEnabled
        ? context.hrmsClay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: colors.isDark ? 0.22 : 0.12);
    final activeInk = clayEnabled
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: activeFill,
          )
        : AppColors.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      onTap: () => setState(() => d.flags[f.key] = !on),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: on ? activeFill : colors.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(
            color: on
                ? (clayEnabled
                      ? context.hrmsClay.semanticBorder(AppColors.primary)
                      : AppColors.primary.withValues(alpha: 0.40))
                : colors.softBorder,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              on ? Icons.check_circle_rounded : Icons.circle_outlined,
              size: 14,
              color: on ? activeInk : colors.textTertiary,
            ),
            const SizedBox(width: 5),
            Text(
              f.short,
              style: TextStyle(
                color: on ? activeInk : colors.textSecondary,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _statutorySection() {
    return FormSection(
      title: 'Statutory deductions',
      subtitle:
          'Which statutes this group levies (also gated by each employee\'s own flag)',
      icon: Icons.verified_outlined,
      children: [
        for (var i = 0; i < _kStatutoryToggles.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.xs),
          _toggleRow(
            label: _kStatutoryToggles[i].label,
            help: _kStatutoryToggles[i].help,
            value: _statutory[_kStatutoryToggles[i].key] ?? false,
            onChanged: (v) =>
                setState(() => _statutory[_kStatutoryToggles[i].key] = v),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        _toggleRow(
          label: 'Apply EPF ₹15,000 wage ceiling',
          help: 'Cap PF wage at ₹15,000 (turn off for full-Basic PF).',
          value: _pfApplyWageCeiling,
          onChanged: (v) => setState(() => _pfApplyWageCeiling = v),
        ),
      ],
    );
  }

  Widget _toggleRow({
    required String label,
    required String help,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final colors = context.colors;
    // Plain Row + Switch (NOT SwitchListTile) — FormSection paints a coloured card and a
    // ListTile inside trips the "ink may be invisible" assertion (per wage-component editor note).
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  Text(
                    help,
                    style: TextStyle(color: colors.textTertiary, fontSize: 12),
                  ),
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Switch(
              value: value,
              activeThumbColor: AppColors.primary,
              onChanged: onChanged,
            ),
          ],
        ),
      ),
    );
  }

  Widget _rulesSection() {
    return FormSection(
      title: 'Payroll rules',
      subtitle: 'Proration, off-day pay, overtime and cycle',
      icon: Icons.rule_folder_outlined,
      children: [
        AppSearchableSelect<String>(
          value: _dailyWageBasis,
          label: 'Daily-wage basis',
          icon: Icons.calendar_month_outlined,
          items: [
            for (final e in _kDailyWageBases.entries)
              AppSearchableItem(e.key, e.value),
          ],
          onChanged: (v) {
            if (v == null) return;
            setState(() => _dailyWageBasis = v);
          },
        ),
        if (_dailyWageBasis == 'fixed_custom') ...[
          const SizedBox(height: AppSpacing.lg),
          AppTextField(
            controller: _fixedDivisor,
            label: 'Fixed divisor *',
            hint: 'e.g. 22, 25, 26, 27 or 28',
            icon: Icons.pin_outlined,
            keyboardType: TextInputType.number,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            helper: 'Required whole number from 1 to 31.',
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        AppSearchableSelect<String>(
          value: _unusedFlexOffAction,
          label: 'Unused flexible-off treatment',
          icon: Icons.event_repeat_outlined,
          items: const [
            AppSearchableItem('none', 'No extra payment'),
            AppSearchableItem('cash', 'Pay extra cash'),
            AppSearchableItem('compoff', 'Credit comp-off'),
          ],
          onChanged: (value) => setState(() {
            _unusedFlexOffAction = value ?? 'none';
          }),
        ),
        if (_unusedFlexOffAction == 'cash') ...[
          const SizedBox(height: AppSpacing.lg),
          AppTextField(
            controller: _unusedFlexOffMultiplier,
            label: 'Unused-off cash multiplier *',
            hint: 'e.g. 1',
            icon: Icons.currency_rupee_rounded,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
            ],
            helper:
                'Applied only to attendance-proven unused flexible-off days.',
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _offDayMultiplier,
          label: 'Scheduled off-work multiplier',
          hint: 'e.g. 2 (week-off worked at 2× daily wage)',
          icon: Icons.weekend_outlined,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: [
            FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
          ],
          helper:
              'Separate from flexible offs; applies to a fixed weekly-off day actually worked.',
        ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _otModel,
          label: 'Overtime model',
          hint: 'e.g. 2x_hourly',
          icon: Icons.more_time_outlined,
          helper: 'Optional — how overtime hours are paid.',
        ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _rounding,
          label: 'Rounding',
          hint: 'e.g. nearest_rupee',
          icon: Icons.exposure_outlined,
          helper: 'Optional — how net pay is rounded.',
        ),
        const SizedBox(height: AppSpacing.lg),
        AppTextField(
          controller: _cycle,
          label: 'Payroll cycle',
          hint: 'e.g. calendar_month',
          icon: Icons.event_repeat_outlined,
          helper: 'The locked default is the calendar month.',
        ),
      ],
    );
  }

  Widget _errorLine(String msg) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const Icon(Icons.error_outline_rounded, size: 15, color: AppColors.error),
      const SizedBox(width: AppSpacing.xs),
      Expanded(
        child: Text(
          msg,
          style: const TextStyle(color: AppColors.errorInk, fontSize: 12.5),
        ),
      ),
    ],
  );
}

/// The bulk-assign side-sheet (Risk L-NAV-1 — an IN-PAGE action, not a route). Lets an admin
/// multi-select employees and/or set a branch's default to [group], then POSTs the assignment and
/// pops `true` so the list refreshes. Reuses the shared form widgets; the branch picker writes the
/// per-branch default (`branches.payroll_group_id`), the employee multi-select writes the per-employee
/// override (`users.payroll_group_id`).
class _AssignEmployeesSheet extends StatefulWidget {
  const _AssignEmployeesSheet({required this.group});

  final PayrollGroup group;

  @override
  State<_AssignEmployeesSheet> createState() => _AssignEmployeesSheetState();
}

class _AssignEmployeesSheetState extends State<_AssignEmployeesSheet> {
  // 'unassigned' → employees in NO group (to ADD) · 'members' → this group's
  // current direct members (to REMOVE). The toggle owns which list + save action.
  String _mode = 'unassigned';

  // Server-side filters (branch NARROWS the list, it is not a gate — Doubt-2 fix).
  final TextEditingController _searchCtrl = TextEditingController();
  Timer? _searchDebounce;
  String _search = '';
  String? _branchFilter;

  List<Branch> _branches = const [];

  // Paged, infinite-scroll employee window — exactly 50/page, server-filtered.
  static const int _pageSize = 50;
  final ScrollController _scrollCtrl = ScrollController();
  final List<ManagedUser> _rows = [];
  final Set<String> _selected = {};
  int _page = 1;
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadError = false;
  bool _saving = false;

  bool get _hasMore => _rows.length < _total;

  @override
  void initState() {
    super.initState();
    _scrollCtrl.addListener(_onScroll);
    _searchCtrl.addListener(_onSearchChanged);
    _loadBranches();
    _reload();
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _scrollCtrl.dispose();
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadBranches() async {
    try {
      final branches = await context.read<BranchApi>().list(
        active: true,
        limit: 200,
      );
      if (!mounted) return;
      setState(() => _branches = branches.items);
    } catch (_) {
      /* branch filter is best-effort; the list still works with All branches */
    }
  }

  void _onSearchChanged() {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      final v = _searchCtrl.text.trim();
      if (!mounted || v == _search) return;
      _search = v;
      _reload();
    });
  }

  void _onScroll() {
    if (!_loading &&
        !_loadingMore &&
        _hasMore &&
        _scrollCtrl.hasClients &&
        _scrollCtrl.position.pixels >=
            _scrollCtrl.position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  // A mode / branch / search change starts a fresh page-1 window AND a fresh
  // selection (so an Assign/Remove never acts on a stale, now-hidden pick).
  Future<void> _reload() async {
    setState(() {
      _loading = true;
      _loadError = false;
      _page = 1;
      _rows.clear();
      _selected.clear();
    });
    await _fetch();
  }

  Future<void> _loadMore() async {
    setState(() => _loadingMore = true);
    _page += 1;
    await _fetch();
  }

  Future<void> _fetch() async {
    final api = context.read<UserApi>();
    final wantMode = _mode;
    try {
      final res = await api.list(
        active: true,
        excludeOwner: true,
        search: _search.isEmpty ? null : _search,
        branchId: _branchFilter,
        unassigned: wantMode == 'unassigned',
        payrollGroupId: wantMode == 'members' ? widget.group.id : null,
        page: _page,
        limit: _pageSize,
      );
      if (!mounted || wantMode != _mode)
        return; // a fast toggle superseded this
      setState(() {
        _rows.addAll(res.items);
        _total = res.total;
        _loading = false;
        _loadingMore = false;
        _loadError = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (_rows.isEmpty) {
          _loadError = true; // first page failed → distinct error state (§11.3)
        } else {
          _page -= 1; // load-more failed → keep rows; a later scroll retries
        }
      });
    }
  }

  void _setMode(String mode) {
    if (mode == _mode) return;
    setState(() => _mode = mode);
    _reload();
  }

  void _toggleSelectAll() {
    final ids = _rows.map((e) => e.id).toSet();
    final allOn = ids.isNotEmpty && ids.every(_selected.contains);
    setState(() {
      if (allOn) {
        _selected.removeAll(ids);
      } else {
        _selected.addAll(ids);
      }
    });
  }

  Future<void> _save() async {
    if (_saving) return;
    final isRemove = _mode == 'members';
    if (_selected.isEmpty) {
      AppSnack.warning(
        context,
        isRemove
            ? 'Select at least one member to remove.'
            : 'Select at least one employee to assign.',
      );
      return;
    }
    if (_selected.length > 500) {
      AppSnack.warning(
        context,
        'Do at most 500 employees in one batch, then continue with the next.',
      );
      return;
    }
    setState(() => _saving = true);
    final api = context.read<PayrollGroupApi>();
    final ids = _selected.toList();
    try {
      final int n;
      final String verb;
      if (isRemove) {
        n = await api.unassignEmployees(widget.group.id, userIds: ids);
        verb = n == 1 ? 'member removed' : 'members removed';
      } else {
        n = await api.assignEmployees(widget.group.id, userIds: ids);
        verb = n == 1 ? 'employee assigned' : 'employees assigned';
      }
      if (!mounted) return;
      AppSnack.success(
        context,
        '$n $verb — "${widget.group.name}".',
        title: 'Saved',
      );
      Navigator.of(context).pop(true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(
        context,
        e.type == DioExceptionType.connectionError
            ? 'Could not reach the server. Check your connection.'
            : 'Could not save. Please try again.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not save. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Assign employees',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(
        child: Column(
          children: [
            // Fixed header: banner + mode toggle + filters + select-all stay put
            // while the employee window scrolls (infinite-scroll owns its own list).
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.lg,
                AppSpacing.lg,
                AppSpacing.sm,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _groupBanner(),
                  const SizedBox(height: AppSpacing.md),
                  _modeToggle(),
                  const SizedBox(height: AppSpacing.md),
                  _filtersRow(),
                  const SizedBox(height: AppSpacing.sm),
                  _selectAllRow(),
                ],
              ),
            ),
            Divider(height: 1, color: context.colors.softBorder),
            Expanded(child: _listArea()),
            _saveBar(),
          ],
        ),
      ),
    );
  }

  Widget _groupBanner() {
    final colors = context.colors;
    final claySurface = context.hrmsClay.semanticSurface(AppColors.primary);
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      accent: AppColors.primary,
      radius: AppRadius.md,
      compact: true,
      child: Row(
        children: [
          Icon(
            Icons.workspaces_outline,
            size: 18,
            color: context.isHrmsClay
                ? context.hrmsClay.semanticInk(
                    AppColors.primary,
                    background: claySurface,
                  )
                : AppColors.primary,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'Assigning to "${widget.group.name}"',
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // Mode toggle: Unassigned (add) ↔ Assigned members (remove).
  Widget _modeToggle() {
    return Row(
      children: [
        Expanded(
          child: _modePill(
            'unassigned',
            'Unassigned',
            Icons.person_add_alt_1_outlined,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: _modePill(
            'members',
            'Assigned members',
            Icons.group_remove_outlined,
          ),
        ),
      ],
    );
  }

  Widget _modePill(String mode, String label, IconData icon) {
    final on = _mode == mode;
    final colors = context.colors;
    final fill = on
        ? AppColors.primary.withValues(alpha: colors.isDark ? 0.22 : 0.12)
        : colors.surfaceMuted;
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.md),
      onTap: () => _setMode(mode),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: on
                ? AppColors.primary.withValues(alpha: 0.40)
                : colors.softBorder,
          ),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 17,
              color: on ? AppColors.primary : colors.textSecondary,
            ),
            const SizedBox(width: 6),
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: on ? AppColors.primary : colors.textSecondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  // Search + branch FILTER (stacked → overflow-safe on a narrow side-sheet).
  Widget _filtersRow() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppTextField(
          controller: _searchCtrl,
          label: 'Search',
          hint: 'Name, email or code',
          icon: Icons.search_rounded,
        ),
        const SizedBox(height: AppSpacing.sm),
        AppSearchableSelect<String?>(
          value: _branchFilter,
          label: 'Branch',
          icon: Icons.apartment_outlined,
          items: [
            const AppSearchableItem<String?>(null, 'All branches'),
            for (final b in _branches) AppSearchableItem<String?>(b.id, b.name),
          ],
          onChanged: (v) {
            setState(() => _branchFilter = v);
            _reload();
          },
          onClear: () {
            setState(() => _branchFilter = null);
            _reload();
          },
        ),
      ],
    );
  }

  Widget _selectAllRow() {
    final colors = context.colors;
    final ids = _rows.map((e) => e.id).toSet();
    final allOn = ids.isNotEmpty && ids.every(_selected.contains);
    final count = _total == 0
        ? 'No employees'
        : '$_total ${_total == 1 ? 'employee' : 'employees'}'
              '${_selected.isNotEmpty ? ' · ${_selected.length} selected' : ''}';
    return Row(
      children: [
        Expanded(
          child: Text(
            count,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (_rows.isNotEmpty)
          TextButton.icon(
            onPressed: _toggleSelectAll,
            icon: Icon(
              allOn ? Icons.remove_done_rounded : Icons.done_all_rounded,
              size: 18,
            ),
            label: Text(allOn ? 'Deselect all' : 'Select all'),
          ),
      ],
    );
  }

  Widget _listArea() {
    if (_loading) return const BrandLoadingView();
    if (_loadError) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Could not load',
          message: 'Check your connection and try again.',
          actionLabel: 'Retry',
          onAction: _reload,
        ),
      );
    }
    if (_rows.isEmpty) {
      return Center(
        child: EmptyState(
          title: _mode == 'members'
              ? 'No members in this group'
              : 'No unassigned employees',
          message: _mode == 'members'
              ? 'This group has no directly-assigned employees to remove.'
              : (_search.isNotEmpty || _branchFilter != null)
              ? 'No unassigned employees match these filters.'
              : 'Every active employee is already in a payroll group.',
        ),
      );
    }
    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.sm,
        AppSpacing.lg,
        AppSpacing.lg,
      ),
      itemCount: _rows.length + (_hasMore ? 1 : 0),
      itemBuilder: (context, i) {
        if (i >= _rows.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: AppSpacing.md),
            child: Center(
              child: SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.4),
              ),
            ),
          );
        }
        return _employeeRow(_rows[i]);
      },
    );
  }

  Widget _employeeRow(ManagedUser e) {
    final colors = context.colors;
    final on = _selected.contains(e.id);
    final selectedInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.lilac,
          )
        : AppColors.primary;
    // Employee identity = code + name + branch together wherever a person appears
    // — show BOTH code and branch when the model carries them.
    final sub = [
      if ((e.empCode ?? '').trim().isNotEmpty) e.empCode!.trim(),
      if ((e.branchName ?? '').trim().isNotEmpty) e.branchName!.trim(),
    ].join(' · ');
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadius.sm),
      onTap: () => setState(() {
        if (on) {
          _selected.remove(e.id);
        } else {
          _selected.add(e.id);
        }
      }),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Icon(
              on
                  ? Icons.check_box_rounded
                  : Icons.check_box_outline_blank_rounded,
              color: on ? selectedInk : colors.textTertiary,
              size: 22,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    e.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (sub.isNotEmpty)
                    Text(
                      sub,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textTertiary,
                        fontSize: 12,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _saveBar() {
    final colors = context.colors;
    final isRemove = _mode == 'members';
    final n = _selected.length;
    return HrmsClayControlBar(
      padding: const EdgeInsets.all(AppSpacing.lg),
      fallbackBorderColor: colors.border,
      child: AppButton(
        label: isRemove
            ? (n == 0 ? 'Remove' : 'Remove $n')
            : (n == 0 ? 'Assign' : 'Assign $n'),
        icon: isRemove ? Icons.group_remove_outlined : Icons.check_rounded,
        fullWidth: true,
        loading: _saving,
        keepLabelOnMobile: true,
        onPressed: _saving ? null : _save,
      ),
    );
  }
}
