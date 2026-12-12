import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/import_preview.dart';
import '../../services/import_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page-level gutter — the ONE inset the control band (this page's header)
/// and the records under it share. Carries `context.workforceHeaderPadding`,
/// the shared W4/W5 body contract banded by `anvBandFor` at 600 and 1024.
/// Tests read the inset through this key.
const Key importHistoryGutterKey = ValueKey<String>('import-history-gutter');

/// Import history (apptask Day-24) — a FOCUSED page (own back, no nav rail) listing
/// finished imports. Each can be **Undone** (≤24h, removes the leads it added) or
/// **Deleted** (anytime — asks: just the history entry, or the leads too).
class ImportHistoryPage extends StatefulWidget {
  const ImportHistoryPage({super.key, this.inSheet = false, this.source});

  /// When opened as a right side-sheet (like Add lead) the header shows a CLOSE
  /// (X). A full route shows Back only when [source] preserves a widget origin;
  /// the canonical CRM → Imports nav entry does not render a redundant arrow.
  final bool inSheet;

  /// Validated full-route origin. The router only preserves this value for a
  /// CRM-enabled admin (or the owner) arriving from the CRM Settings card.
  final String? source;

  @override
  State<ImportHistoryPage> createState() => _ImportHistoryPageState();
}

class _ImportHistoryPageState extends State<ImportHistoryPage> {
  /// Room under the last record for the filter FAB that floats over it.
  static const double _fabClearance = 112;

  final _tableController = PagedListController();
  final _compactController = InMemoryWindowController();
  final _searchController = TextEditingController();
  List<ImportRunSummary> _items = const [];
  bool _loading = true;
  String? _error;
  bool _didFetch = false;
  String _query = '';
  String? _statusFilter;
  String? _errorsFilter;
  String? _createdFilter;
  DateTimeRange? _customCreatedRange;
  String? _undoFilter;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_didFetch) {
      _didFetch = true;
      _load();
    }
  }

  Future<void> _load() async {
    _compactController.reset();
    setState(() {
      _loading = _items.isEmpty;
      _error = null;
    });
    try {
      final items = await context.read<ImportApi>().history();
      if (!mounted) return;
      setState(() {
        _items = items;
        _loading = false;
      });
      _tableController.refresh();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load import history. Pull to refresh.';
      });
    }
  }

  @override
  void dispose() {
    _tableController.dispose();
    _compactController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  List<ImportRunSummary> get _filteredItems {
    final query = _query.trim().toLowerCase();
    return _items
        .where((run) {
          if (!_matchesStatus(run.status)) return false;
          if (_errorsFilter == 'has_errors' && run.errored <= 0) return false;
          if (_errorsFilter == 'no_errors' && run.errored > 0) return false;
          if (_undoFilter == 'available' && !run.undoable) return false;
          if (_undoFilter == 'unavailable' && run.undoable) return false;
          if (!_matchesCreatedFilter(run.createdAt)) return false;
          if (query.isEmpty) return true;
          return run.fileName.toLowerCase().contains(query) ||
              _statusLabel(run.status).toLowerCase().contains(query);
        })
        .toList(growable: false);
  }

  bool _matchesStatus(String status) => switch (_statusFilter) {
    'done' => status == 'done',
    'undone' => status == 'undone',
    'failed' => status == 'failed',
    'in_progress' => !const {'done', 'undone', 'failed'}.contains(status),
    _ => true,
  };

  bool _matchesCreatedFilter(DateTime? createdAt) {
    final filter = _createdFilter;
    if (filter == null) return true;
    if (createdAt == null) return false;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final local = createdAt.toLocal();
    final day = DateTime(local.year, local.month, local.day);
    return switch (filter) {
      'today' => day == today,
      'last_7_days' =>
        !day.isBefore(today.subtract(const Duration(days: 6))) &&
            !day.isAfter(today),
      'last_30_days' =>
        !day.isBefore(today.subtract(const Duration(days: 29))) &&
            !day.isAfter(today),
      'this_month' => day.year == today.year && day.month == today.month,
      'custom' => _dateWithin(day, _customCreatedRange),
      _ => true,
    };
  }

  bool _dateWithin(DateTime day, DateTimeRange? range) {
    if (range == null) return true;
    final start = DateTime(
      range.start.year,
      range.start.month,
      range.start.day,
    );
    final end = DateTime(range.end.year, range.end.month, range.end.day);
    return !day.isBefore(start) && !day.isAfter(end);
  }

  List<FilterSpec> get _filterSpecs => [
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.fact_check_outlined,
      value: _statusFilter,
      options: const [
        AppSearchableItem<String?>('done', 'Done'),
        AppSearchableItem<String?>('undone', 'Undone'),
        AppSearchableItem<String?>('failed', 'Failed'),
        AppSearchableItem<String?>('in_progress', 'In progress'),
      ],
      onChanged: (value) => _setFilter(() => _statusFilter = value),
    ),
    FilterSpec(
      label: 'Errors',
      allLabel: 'Any error state',
      icon: Icons.error_outline_rounded,
      value: _errorsFilter,
      options: const [
        AppSearchableItem<String?>('has_errors', 'Has errors'),
        AppSearchableItem<String?>('no_errors', 'No errors'),
      ],
      onChanged: (value) => _setFilter(() => _errorsFilter = value),
    ),
    _createdFilterSpec(),
    FilterSpec(
      label: 'Undo',
      allLabel: 'Any undo state',
      icon: Icons.undo_rounded,
      value: _undoFilter,
      options: const [
        AppSearchableItem<String?>('available', 'Available'),
        AppSearchableItem<String?>('unavailable', 'Unavailable'),
      ],
      onChanged: (value) => _setFilter(() => _undoFilter = value),
    ),
  ];

  FilterSpec _createdFilterSpec() {
    final custom = _customCreatedRange;
    return FilterSpec(
      label: 'Created',
      allLabel: 'All dates',
      icon: Icons.date_range_rounded,
      value: _createdFilter,
      options: [
        const AppSearchableItem<String?>('today', 'Today'),
        const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
        const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
        const AppSearchableItem<String?>('this_month', 'This month'),
        if (_createdFilter == 'custom' && custom != null)
          AppSearchableItem<String?>(
            'custom',
            '${formatDate(custom.start)} – ${formatDate(custom.end)}',
          ),
        const AppSearchableItem<String?>('choose', 'Choose date range...'),
      ],
      onChanged: _applyCreatedFilter,
    );
  }

  Future<void> _applyCreatedFilter(String? value) async {
    if (value == 'choose') {
      final today = DateTime.now();
      final picked = await showBrandDateRange(
        context,
        firstDate: DateTime(today.year - 3),
        lastDate: DateTime(today.year, today.month, today.day),
        initial: _customCreatedRange,
        title: 'Import created date',
      );
      if (picked == null || !mounted) return;
      _setFilter(() {
        _customCreatedRange = picked;
        _createdFilter = 'custom';
      });
      return;
    }
    if (value == 'custom') return;
    _setFilter(() {
      _createdFilter = value;
      _customCreatedRange = null;
    });
  }

  void _setFilter(VoidCallback update) {
    setState(update);
    _compactController.reset();
  }

  bool get _hasConstraints =>
      _query.trim().isNotEmpty ||
      _statusFilter != null ||
      _errorsFilter != null ||
      _createdFilter != null ||
      _undoFilter != null;

  void _clearFiltersAndSearch() {
    _searchController.clear();
    setState(() {
      _query = '';
      _statusFilter = null;
      _errorsFilter = null;
      _createdFilter = null;
      _customCreatedRange = null;
      _undoFilter = null;
    });
    _compactController.reset();
  }

  String get _registryRefreshKey => [
    _query,
    _statusFilter ?? '',
    _errorsFilter ?? '',
    _createdFilter ?? '',
    _customCreatedRange?.start.toIso8601String() ?? '',
    _customCreatedRange?.end.toIso8601String() ?? '',
    _undoFilter ?? '',
    for (final item in _items)
      '${item.id}:${item.fileName}:${item.status}:${item.total}:'
          '${item.imported}:${item.updated}:${item.errored}:${item.undoable}:'
          '${item.createdAt?.toIso8601String() ?? ''}',
  ].join('|');

  Widget _registryControls() => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search import files or status',
    onSearchChanged: (value) {
      setState(() => _query = value);
      _compactController.reset();
    },
    filters: widget.inSheet ? const <FilterSpec>[] : _filterSpecs,
    onClearAll: _clearFiltersAndSearch,
    externalCompactFilterTrigger: true,
    actions: [
      AppChip(
        label: _filteredItems.length == _items.length
            ? '${_items.length} ${_items.length == 1 ? 'import' : 'imports'}'
            : '${_filteredItems.length} of ${_items.length}',
        icon: Icons.manage_history_outlined,
        variant: AppChipVariant.info,
        dense: true,
      ),
      AppButton(
        label: 'Refresh',
        icon: Icons.refresh_rounded,
        variant: AppButtonVariant.secondary,
        forceIconOnly: true,
        onPressed: _load,
      ),
    ],
  );

  Future<void> _undo(ImportRunSummary run) async {
    final confirmation = await showAppConfirm(
      context,
      title: 'Undo this import?',
      message:
          'This removes the ${run.imported} new ${run.imported == 1 ? 'lead' : 'leads'} '
          'this import added. Leads merged into existing ones are kept.',
      confirmLabel: 'Undo',
      cancelLabel: 'Keep',
      danger: true,
      icon: Icons.undo_rounded,
    );
    if (!confirmation.confirmed || !mounted) return;
    try {
      final removed = await context.runLoading(
        () => context.read<ImportApi>().undo(run.id),
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        '$removed ${removed == 1 ? 'lead' : 'leads'} removed — import undone.',
      );
      _load();
    } on DioException {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not undo — it may be older than 24 hours.',
        );
      }
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not undo. Please try again.');
    }
  }

  // Delete asks (Vipin: "delete par poochho"): entry-only vs entry + its leads.
  Future<void> _delete(ImportRunSummary run) async {
    final hasLeads = run.imported > 0;
    final choice = await showAppFormDialog<_ImportDeleteChoice>(
      context,
      child: _ImportDeleteDialog(imported: run.imported, hasLeads: hasLeads),
    );
    if (choice == null || !mounted) return;
    final withLeads = choice == _ImportDeleteChoice.entryAndLeads;
    try {
      final removed = await context.runLoading(
        () => context.read<ImportApi>().deleteRun(run.id, withLeads: withLeads),
      );
      if (!mounted) return;
      if (withLeads && removed == 0) {
        // Honest signal: 0 removed ≠ success. These leads aren't linked to this
        // import (added before lead-tracking, or only merged/updated by it).
        AppSnack.warning(
          context,
          'Import removed, but 0 leads were deleted — they were added before import '
          'tracking, or only updated by this import. Remove them from the Leads list.',
        );
      } else {
        AppSnack.success(
          context,
          withLeads
              ? 'Import deleted — $removed ${removed == 1 ? 'lead' : 'leads'} removed.'
              : 'Removed from history.',
        );
      }
      _load();
    } on DioException {
      if (mounted) {
        AppSnack.error(context, 'Could not delete. Please try again.');
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not delete. Please try again.');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // Day-78 T2: bulk consent import (admin-only; the route guard also enforces it).
    final isAdmin = const {
      'super_admin',
      'admin',
    }.contains(context.read<AppState>().currentUser?.role ?? '');
    final body = SafeArea(child: _responsiveBody());
    final canFilter = !_loading && _error == null && _items.isNotEmpty;

    // In a side-sheet (like Add lead) the page keeps its own compact chrome with a
    // close-X; as a full route it adopts the shared app shell (sidebar + top bar).
    if (widget.inSheet) {
      final colors = context.colors;
      return AppSideSheetScaffold(
        title: 'Import history',
        onClose: () => Navigator.of(context).maybePop(),
        actions: [
          if (isAdmin)
            IconButton(
              tooltip: 'Import consent',
              icon: Icon(Icons.privacy_tip_outlined, color: colors.textPrimary),
              onPressed: () => context.push('/app/import/consent'),
            ),
        ],
        body: canFilter
            ? Stack(
                children: [
                  Positioned.fill(child: body),
                  Positioned(
                    right: AppSpacing.lg,
                    bottom: AppSpacing.lg,
                    child: FilterFab(
                      filters: _filterSpecs,
                      onClearAll: _clearFiltersAndSearch,
                      heroTag: 'import-history-sheet-filter-fab',
                      compactOnly: false,
                    ),
                  ),
                ],
              )
            : body,
      );
    }

    return AppShell(
      activeNav: 'import-history',
      title: 'Import history',
      showBack: widget.source == 'crm-settings',
      backFallback: widget.source == 'crm-settings'
          ? '/app/crm-settings'
          : null,
      floatingActionButton: canFilter && context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs,
              onClearAll: _clearFiltersAndSearch,
              heroTag: 'import-history-filter-fab',
            )
          : null,
      actions: [
        if (isAdmin)
          IconButton(
            tooltip: 'Import consent',
            icon: Icon(
              Icons.privacy_tip_outlined,
              color: context.colors.textPrimary,
            ),
            onPressed: () => context.push('/app/import/consent'),
          ),
      ],
      child: body,
    );
  }

  Widget _responsiveBody() {
    if (!widget.inSheet && context.useDataTable) {
      return _pageGutter(_body());
    }
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: _pageGutter(_body(forceCards: true)),
      ),
    );
  }

  // The page-level gutter: `context.workforceHeaderPadding`, the shared W4/W5
  // body contract, banded by `anvBandFor` at 600 and 1024 — 28/24/28/16 from
  // 600 up, 16/16/16/12 on a phone. It is applied ONCE, around whichever body
  // this width renders, so the control band and the records below it sit on one
  // inset in every branch.
  //
  // What it replaces: the compact list baked a flat 24 into its own scroll
  // padding — a number belonging to neither band, that moved at no edge at all
  // — and the desktop table had no page gutter whatsoever, sitting flush to the
  // window. Both are now the contract's. Only the FAB clearance stays inside
  // the scroll view, so the last card can still be lifted clear of the button.
  //
  // Figma Imports › History — Desktop `3906:12636` / DARK `103:2884`, Tablet
  // `101:2434`, Mobile `102:2555` / DARK `103:3734`.
  //
  // Card, chip, dialog and table-cell insets are component geometry and are
  // deliberately untouched by this contract.
  Widget _pageGutter(Widget child) => Padding(
    key: importHistoryGutterKey,
    padding: context.workforceHeaderPadding,
    child: child,
  );

  Widget _body({bool forceCards = false}) {
    if (_loading) return const BrandLoadingView(message: 'Loading imports…');
    if (_error != null) {
      return AppErrorState(
        title: 'Could not load',
        message: _error!,
        onRetry: _load,
      );
    }
    if (_items.isEmpty) {
      return const Center(
        child: EmptyState(
          title: 'No imports yet',
          message: 'Use “Import” on the Leads page to add some.',
        ),
      );
    }
    if (!forceCards && context.useDataTable) return _desktopTable();
    final visibleItems = _filteredItems;
    if (visibleItems.isEmpty) {
      return RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          // The gutter comes from the page contract above this scroll view.
          padding: const EdgeInsets.only(bottom: _fabClearance),
          children: [
            // Approved W5 banner, verified true against the repository.
            const AppInlineNotice(
              title:
                  'Each row is applied on its own. Rows that fail are reported and the rest '
                  'still apply — but if your plan\'s lead limit is already reached, every '
                  'remaining row is rejected and nothing is applied.',
              message:
                  'Lead imports that added new leads can be undone for 24 hours after the '
                  'import was started — the undo removes only the leads that import created.',
              tone: AppInlineNoticeTone.warning,
            ),
            const SizedBox(height: AppSpacing.lg),
            _registryControls(),
            const SizedBox(height: AppSpacing.xl),
            EmptyState(
              embedded: true,
              title: 'No matching imports',
              message: 'Try another file search or filter.',
              actionLabel: 'Clear filters',
              onAction: _clearFiltersAndSearch,
            ),
          ],
        ),
      );
    }
    return InMemoryWindowedListView<ImportRunSummary>(
      controller: _compactController,
      refreshKey: _registryRefreshKey,
      items: visibleItems,
      onRefresh: _load,
      // The gutter comes from the page contract above this scroll view.
      padding: const EdgeInsets.only(bottom: _fabClearance),
      header: _registryControls(),
      itemBuilder: (context, item, _) => _runCard(item),
    );
  }

  Widget _desktopTable() {
    final items = _filteredItems;
    final filters = {for (final filter in _filterSpecs) filter.label: filter};
    return LayoutBuilder(
      builder: (context, constraints) {
        final currentPageRows = items.length > 50 ? 50 : items.length;
        // 74px canonical rows + header/control-band/footer chrome. A
        // filtered-zero result keeps enough natural height for the animated
        // no-data state, its message and the Clear-filters action.
        final desiredHeight = currentPageRows == 0
            ? 560.0
            : 220.0 + (currentPageRows * 74.0);
        final height =
            constraints.maxHeight.isFinite &&
                desiredHeight > constraints.maxHeight
            ? constraints.maxHeight
            : desiredHeight;
        return Align(
          alignment: Alignment.topCenter,
          child: SizedBox(
            height: height,
            child: AppPagedDataTable<ImportRunSummary>(
              controller: _tableController,
              refreshKey: _registryRefreshKey,
              fetch: (page, limit) async {
                final start = (page - 1) * limit;
                final rows = start >= items.length
                    ? const <ImportRunSummary>[]
                    : items.skip(start).take(limit).toList(growable: false);
                return PagedResult(rows, items.length);
              },
              minTableWidth: 1320,
              controlBand: _registryControls(),
              columnFilters: {
                1: filters['Status']!,
                5: filters['Errors']!,
                6: filters['Created']!,
                7: filters['Undo']!,
              },
              columns: const [
                DataColumn(label: Text('FILE')),
                DataColumn(label: Text('STATUS')),
                DataColumn(label: Text('TOTAL ROWS'), numeric: true),
                DataColumn(label: Text('ADDED'), numeric: true),
                DataColumn(label: Text('UPDATED'), numeric: true),
                DataColumn(label: Text('ERRORS'), numeric: true),
                DataColumn(label: Text('CREATED')),
                DataColumn(label: Text('UNDO')),
                DataColumn(label: Text('ACTION')),
              ],
              cellsBuilder: (context, run, _) => [
                DataCell(
                  Text(
                    run.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DataCell(_statusBadge(run.status)),
                DataCell(Text('${run.total}')),
                DataCell(Text('${run.imported}')),
                DataCell(Text('${run.updated}')),
                DataCell(Text('${run.errored}')),
                DataCell(
                  Text(
                    run.createdAt == null ? '—' : formatDateTime(run.createdAt),
                    maxLines: 1,
                  ),
                ),
                DataCell(
                  run.undoable
                      ? const AppChip(
                          label: 'Available',
                          icon: Icons.undo_rounded,
                          variant: AppChipVariant.success,
                          dense: true,
                        )
                      : const Text('—'),
                ),
                DataCell(
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (run.undoable)
                        IconButton(
                          tooltip: 'Undo import',
                          visualDensity: VisualDensity.compact,
                          onPressed: () => _undo(run),
                          icon: const Icon(Icons.undo_rounded, size: 18),
                        ),
                      IconButton(
                        tooltip: 'Delete import',
                        visualDensity: VisualDensity.compact,
                        onPressed: () => _delete(run),
                        icon: const Icon(Icons.delete_outline, size: 18),
                      ),
                    ],
                  ),
                ),
              ],
              emptyBuilder: (_) => EmptyState(
                embedded: true,
                title: _hasConstraints
                    ? 'No matching imports'
                    : 'No imports yet',
                message: _hasConstraints
                    ? 'Try another file search or filter.'
                    : 'Import leads to create the first history entry.',
                actionLabel: _hasConstraints ? 'Clear filters' : null,
                onAction: _hasConstraints ? _clearFiltersAndSearch : null,
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _runCard(ImportRunSummary r) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.border),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                ),
                child: const Icon(
                  Icons.description_outlined,
                  color: AppColors.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      r.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontWeight: FontWeight.w700,
                        color: colors.textPrimary,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      r.createdAt == null ? '' : _ago(r.createdAt!),
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              _statusBadge(r.status),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: 6,
            children: [
              AppChip(
                label: '${r.imported} added',
                variant: AppChipVariant.success,
                dense: true,
              ),
              if (r.updated > 0)
                AppChip(
                  label: '${r.updated} updated',
                  variant: AppChipVariant.info,
                  dense: true,
                ),
              if (r.errored > 0)
                AppChip(
                  label: '${r.errored} errors',
                  variant: AppChipVariant.danger,
                  dense: true,
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (r.undoable)
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'Undo',
                    icon: Icons.undo_rounded,
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    fullWidth: true,
                    onPressed: () => _undo(r),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: AppButton(
                    label: 'Delete',
                    icon: Icons.delete_outline,
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    fullWidth: true,
                    onPressed: () => _delete(r),
                  ),
                ),
              ],
            )
          else
            Align(
              alignment: Alignment.centerRight,
              child: AppButton(
                label: 'Delete',
                icon: Icons.delete_outline,
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: () => _delete(r),
              ),
            ),
        ],
      ),
    );
  }

  Widget _statusBadge(String status) {
    final (variant, icon) = switch (status) {
      'done' => (AppChipVariant.success, Icons.check_circle_outline_rounded),
      'undone' => (AppChipVariant.neutral, Icons.undo_rounded),
      'failed' => (AppChipVariant.danger, Icons.error_outline_rounded),
      _ => (AppChipVariant.warning, Icons.hourglass_empty_rounded),
    };
    return AppChip(label: _statusLabel(status), variant: variant, icon: icon);
  }

  String _statusLabel(String status) => switch (status) {
    'done' => 'Done',
    'undone' => 'Undone',
    'failed' => 'Failed',
    _ => 'In progress',
  };

  String _ago(DateTime d) {
    final diff = DateTime.now().difference(d);
    if (diff.inMinutes < 1) return 'just now';
    if (diff.inHours < 1) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 30) return '${diff.inDays}d ago';
    return '${(diff.inDays / 30).floor()}mo ago';
  }
}

enum _ImportDeleteChoice { entryOnly, entryAndLeads }

class _ImportDeleteDialog extends StatelessWidget {
  const _ImportDeleteDialog({required this.imported, required this.hasLeads});

  final int imported;
  final bool hasLeads;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Flexible(
            fit: FlexFit.loose,
            child: SingleChildScrollView(
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Delete this import?',
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontSize: context.sectionTitleSize,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.md),
                  Text(
                    hasLeads
                        ? 'Remove just the history entry (the $imported leads stay in your CRM), '
                              'or also delete those $imported leads?'
                        : 'Remove this import from your history?',
                    style: TextStyle(
                      color: context.colors.textSecondary,
                      fontSize: 13.5,
                      height: 1.4,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
          LayoutBuilder(
            builder: (context, constraints) {
              final buttons = <Widget>[
                AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  fullWidth: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
                AppButton(
                  label: hasLeads ? 'Entry only' : 'Remove',
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  fullWidth: true,
                  onPressed: () =>
                      Navigator.of(context).pop(_ImportDeleteChoice.entryOnly),
                ),
                if (hasLeads)
                  AppButton(
                    label: 'Delete + leads',
                    icon: Icons.delete_outline_rounded,
                    variant: AppButtonVariant.danger,
                    keepLabelOnMobile: true,
                    fullWidth: true,
                    onPressed: () => Navigator.of(
                      context,
                    ).pop(_ImportDeleteChoice.entryAndLeads),
                  ),
              ];
              if (constraints.maxWidth < 400) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var index = 0; index < buttons.length; index++) ...[
                      buttons[index],
                      if (index != buttons.length - 1)
                        const SizedBox(height: AppSpacing.sm),
                    ],
                  ],
                );
              }
              return Row(
                children: [
                  for (var index = 0; index < buttons.length; index++) ...[
                    Expanded(child: buttons[index]),
                    if (index != buttons.length - 1)
                      const SizedBox(width: AppSpacing.sm),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
