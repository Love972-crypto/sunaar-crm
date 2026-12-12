import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/dpdp_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The non-scrolling header block that carries the page-level body-contract
/// gutter (`context.workforceHeaderPadding`). Tests read the inset through this
/// key.
const Key dpdpDsrHeaderKey = ValueKey<String>('dpdp-dsr-header');

/// DPDP Data Subject Request portal (Day 141 · Sprint 29). Admin-only page that lists
/// all DSRs (access / correction / erasure), filters on type, status and request
/// date, plus tap-to-details with inline status updates. Desktop uses exact
/// server paging; compact cards retain cursor loading.
///
/// Page gutter: the shared body contract (`D-401`) —
/// `context.workforceHeaderPadding` for the header block and
/// `context.workforceBodyPadding` for the list/table under it, so both start at
/// the same x on every band. Banded by `anvBandFor` (320–599 / 600–1023 /
/// 1024+), NOT by `Responsive` (900), which is why 700 and 1000 both land on
/// the wide band's 28. Figma Data-subject requests (DPDP) Desktop `3906:12455`
/// (DARK `103:2550`), Tablet `101:1727`, Mobile `102:2133` (DARK `103:3489`).
class DpdpDsrPage extends StatefulWidget {
  const DpdpDsrPage({super.key});

  @override
  State<DpdpDsrPage> createState() => _DpdpDsrPageState();
}

class _DpdpDsrPageState extends State<DpdpDsrPage> {
  static const _typeOptions = ['any', 'access', 'correction', 'erasure'];
  static const _statusOptions = [
    'any',
    'pending',
    'in_progress',
    'completed',
    'rejected',
  ];

  bool _loading = true;
  bool _loadingMore = false;
  List<DsrEntry> _items = const [];
  String? _nextCursor;
  Object? _error;
  // Exact filtered total from the desktop server-paged table (header pill).
  int _total = 0;

  String _typeFilter = 'any';
  String _statusFilter = 'any';
  DateTimeRange? _dateRange;
  final TextEditingController _searchController = TextEditingController();
  final PagedListController _tableController = PagedListController();
  Timer? _searchDebounce;
  String _desktopQuery = '';
  bool? _lastDataTableMode;
  int _compactRequestGeneration = 0;

  @override
  void initState() {
    super.initState();
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tableMode = context.useDataTable;
    if (_lastDataTableMode == tableMode) return;
    _lastDataTableMode = tableMode;
    if (tableMode) {
      _desktopQuery = _searchController.text.trim();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !context.useDataTable) _fetch();
      });
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _tableController.dispose();
    _searchController
      ..removeListener(_onSearchChanged)
      ..dispose();
    super.dispose();
  }

  void _onSearchChanged() {
    if (!mounted) return;
    final next = _searchController.text.trim();
    if (!context.useDataTable) setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted || next == _desktopQuery) return;
      _mutateFilters(() => _desktopQuery = next);
    });
  }

  Future<void> _fetch() async {
    final generation = ++_compactRequestGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    try {
      final r = await context.read<DpdpApi>().listDsr(
        requestType: _typeFilter == 'any' ? null : _typeFilter,
        status: _statusFilter == 'any' ? null : _statusFilter,
        query: _searchController.text.trim(),
        from: _pageFrom,
        to: _pageTo,
      );
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() {
        _items = r.items;
        _nextCursor = r.nextCursor;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_loadingMore || _nextCursor == null) return;
    final generation = _compactRequestGeneration;
    final requestedCursor = _nextCursor;
    setState(() => _loadingMore = true);
    try {
      final r = await context.read<DpdpApi>().listDsr(
        requestType: _typeFilter == 'any' ? null : _typeFilter,
        status: _statusFilter == 'any' ? null : _statusFilter,
        query: _searchController.text.trim(),
        from: _pageFrom,
        to: _pageTo,
        cursor: requestedCursor,
      );
      if (!mounted ||
          generation != _compactRequestGeneration ||
          requestedCursor != _nextCursor) {
        return;
      }
      setState(() {
        _items = [..._items, ...r.items];
        _nextCursor = r.nextCursor;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() => _loadingMore = false);
      AppSnack.error(context, 'Could not load more requests.');
    }
  }

  void _applyTypeFilter(String? v) {
    final val = v ?? 'any';
    if (val == _typeFilter) return;
    _mutateFilters(() => _typeFilter = val);
  }

  void _applyStatusFilter(String? v) {
    final val = v ?? 'any';
    if (val == _statusFilter) return;
    _mutateFilters(() => _statusFilter = val);
  }

  void _refreshCompact() {
    if (!context.useDataTable) _fetch();
  }

  /// Applies a filter mutation and invalidates the last server total in the
  /// same frame — the header count pill hides until the freshly filtered
  /// desktop page reports its own total, so a failed refetch can never leave
  /// a stale number standing next to an error state.
  void _mutateFilters(VoidCallback apply) {
    setState(() {
      apply();
      _total = 0;
    });
    _refreshCompact();
  }

  void _clearFilters() {
    if (_typeFilter == 'any' && _statusFilter == 'any' && _dateRange == null) {
      return;
    }
    _mutateFilters(() {
      _typeFilter = 'any';
      _statusFilter = 'any';
      _dateRange = null;
    });
  }

  /// The filtered-empty "Clear filters" action — clears the search box too
  /// (the empty state may be caused by the query alone).
  void _clearFiltersAndSearch() {
    _searchDebounce?.cancel();
    _searchController.clear();
    _mutateFilters(() {
      _typeFilter = 'any';
      _statusFilter = 'any';
      _dateRange = null;
      _desktopQuery = '';
    });
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showBrandDateRange(
      context,
      initial: _dateRange,
      firstDate: DateTime(today.year - 5),
      lastDate: today,
      title: 'Request date range',
    );
    if (picked == null || !mounted) return;
    _mutateFilters(() => _dateRange = picked);
  }

  void _clearDateRange() {
    if (_dateRange == null) return;
    _mutateFilters(() => _dateRange = null);
  }

  void _applyDateFilter(String? value) {
    if (value == null) {
      _clearDateRange();
      return;
    }
    if (value == 'choose') {
      _pickDateRange();
      return;
    }
    if (value == 'custom') return;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final start = switch (value) {
      'last_7' => today.subtract(const Duration(days: 6)),
      'last_30' => today.subtract(const Duration(days: 29)),
      'this_month' => DateTime(today.year, today.month),
      _ => null,
    };
    if (start == null) return;
    _mutateFilters(() => _dateRange = DateTimeRange(start: start, end: today));
  }

  List<FilterSpec> get _filterSpecs {
    final dateValue = _dateFilterValue;
    final range = _dateRange;
    return [
      FilterSpec(
        label: 'Request type',
        allLabel: 'Any type',
        value: _typeFilter == 'any' ? null : _typeFilter,
        icon: Icons.privacy_tip_outlined,
        options: [
          for (final type in _typeOptions.skip(1))
            AppSearchableItem(type, _filterLabel(type)),
        ],
        onChanged: _applyTypeFilter,
      ),
      FilterSpec(
        label: 'Status',
        allLabel: 'Any status',
        value: _statusFilter == 'any' ? null : _statusFilter,
        icon: Icons.fact_check_outlined,
        options: [
          for (final status in _statusOptions.skip(1))
            AppSearchableItem(status, _filterLabel(status)),
        ],
        onChanged: _applyStatusFilter,
      ),
      FilterSpec(
        label: 'Request date',
        allLabel: 'All dates',
        value: dateValue,
        icon: Icons.date_range_rounded,
        options: [
          const AppSearchableItem('last_7', 'Last 7 days'),
          const AppSearchableItem('last_30', 'Last 30 days'),
          const AppSearchableItem('this_month', 'This month'),
          if (dateValue == 'custom' && range != null)
            AppSearchableItem(
              'custom',
              '${formatDate(range.start)} – ${formatDate(range.end)}',
            ),
          const AppSearchableItem('choose', 'Choose date range...'),
        ],
        onChanged: _applyDateFilter,
      ),
    ];
  }

  String? get _dateFilterValue {
    final range = _dateRange;
    if (range == null) return null;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (_sameDay(range.end, today) &&
        _sameDay(range.start, today.subtract(const Duration(days: 6)))) {
      return 'last_7';
    }
    if (_sameDay(range.end, today) &&
        _sameDay(range.start, today.subtract(const Duration(days: 29)))) {
      return 'last_30';
    }
    if (_sameDay(range.end, today) &&
        _sameDay(range.start, DateTime(today.year, today.month))) {
      return 'this_month';
    }
    return 'custom';
  }

  Map<int, FilterSpec> get _tableColumnFilters {
    final filtersByLabel = {
      for (final filter in _filterSpecs) filter.label: filter,
    };
    return {
      3: ?filtersByLabel['Request type'],
      4: ?filtersByLabel['Status'],
      6: ?filtersByLabel['Request date'],
    };
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  List<DsrEntry> get _visibleItems {
    final query = _searchController.text.trim().toLowerCase();
    final range = _dateRange;
    return _items
        .where((entry) {
          if (query.isNotEmpty) {
            final haystack = [
              entry.subjectName,
              entry.subjectEmail,
              entry.subjectPhone,
              entry.requestedBy,
              entry.id,
            ].whereType<String>().join(' ').toLowerCase();
            if (!haystack.contains(query)) return false;
          }
          final created = entry.createdAt?.toLocal();
          if (range != null && created != null) {
            final day = DateTime(created.year, created.month, created.day);
            final start = DateTime(
              range.start.year,
              range.start.month,
              range.start.day,
            );
            final end = DateTime(
              range.end.year,
              range.end.month,
              range.end.day,
            );
            if (day.isBefore(start) || day.isAfter(end)) return false;
          }
          return range == null || created != null;
        })
        .toList(growable: false);
  }

  String _filterLabel(String value) {
    final words = value.replaceAll('_', ' ');
    return '${words[0].toUpperCase()}${words.substring(1)}';
  }

  String? get _pageFrom {
    final range = _dateRange;
    if (range == null) return null;
    final start = DateTime(
      range.start.year,
      range.start.month,
      range.start.day,
    );
    return start.toUtc().toIso8601String();
  }

  String? get _pageTo {
    final range = _dateRange;
    if (range == null) return null;
    final end = DateTime(
      range.end.year,
      range.end.month,
      range.end.day,
      23,
      59,
      59,
      999,
      999,
    );
    return end.toUtc().toIso8601String();
  }

  Future<PagedResult<DsrEntry>> _fetchPage(int page, int limit) =>
      context.read<DpdpApi>().listDsrPage(
        requestType: _typeFilter == 'any' ? null : _typeFilter,
        status: _statusFilter == 'any' ? null : _statusFilter,
        query: _desktopQuery,
        from: _pageFrom,
        to: _pageTo,
        page: page,
        limit: limit,
      );

  Future<void> _refreshDesktop() async {
    _tableController.refresh();
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _openCreate() async {
    final created = await showAppSideSheet<DsrEntry>(
      context,
      dismissible: false,
      child: const _CreateDsrDialog(),
    );
    if (created == null || !mounted) return;
    if (context.useDataTable) {
      _tableController.refresh();
    } else {
      await _fetch();
    }
    if (!mounted) return;
    AppSnack.success(context, 'Privacy request recorded.');
  }

  Future<void> _openDetail(DsrEntry entry) async {
    final updated = await showAppSideSheet<DsrEntry>(
      context,
      child: _DetailDialog(entry: entry),
    );
    if (updated == null || !mounted) return;
    if (context.useDataTable) {
      _tableController.refresh();
      return;
    }
    await _fetch();
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'dpdp',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs,
              onClearAll: _clearFilters,
              heroTag: 'dpdp-dsr-filters',
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Approved W5 banner, verified true against the repository.
          const AppInlineNotice(
            title:
                'Erasure cannot be undone. Refusing a request is your call — you can reject '
                'it and record why; nothing in the system blocks an approved one.',
            message:
                'Payroll and statutory attendance are untouched — an erasure only reaches the '
                'customer record and its messages.',
            tone: AppInlineNoticeTone.danger,
          ),
          const SizedBox(height: AppSpacing.lg),
          Padding(
            key: dpdpDsrHeaderKey,
            padding: context.workforceHeaderPadding,
            child: PageHeaderRow(
              title: _titleBlock(),
              actions: [
                AppButton(
                  label: 'New request',
                  icon: Icons.add_rounded,
                  forceIconOnly: context.isCompact,
                  onPressed: _openCreate,
                ),
              ],
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  // Canonical registry title block — title + live count pill (desktop server
  // paging knows the exact filtered total; the compact cursor list doesn't, so
  // the pill stays desktop-only and never shows a stale number).
  Widget _titleBlock() => Row(
    children: [
      Flexible(
        child: Text(
          'Data subject requests',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            fontSize: context.pageTitleSize,
            fontWeight: FontWeight.w800,
            color: context.colors.textPrimary,
          ),
        ),
      ),
      if (context.useDataTable && _total > 0) ...[
        const SizedBox(width: AppSpacing.md),
        AppChip(
          label: '$_total ${_total == 1 ? 'request' : 'requests'}',
          variant: AppChipVariant.info,
          dense: true,
        ),
      ],
    ],
  );

  Widget _body() {
    if (context.useDataTable) return _desktopBody();
    if (_loading) {
      return const Center(
        child: BrandLoadingView(message: 'Loading privacy requests...'),
      );
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load requests',
        message: 'Please check your connection and try again.',
        actionLabel: 'Retry',
        onAction: _fetch,
      );
    }
    if (_items.isEmpty) {
      // The compact fetch is server-filtered (type/status/date/search), so an
      // active filter must show the honest no-match copy — never "no privacy
      // requests" on a tenant that has them (§6.9).
      final compactConstrained =
          _typeFilter != 'any' ||
          _statusFilter != 'any' ||
          _dateRange != null ||
          _searchController.text.trim().isNotEmpty;
      return compactConstrained
          ? EmptyState(
              title: 'No privacy requests match',
              message: 'Try a different search or filter.',
              actionLabel: 'Clear filters',
              onAction: _clearFiltersAndSearch,
            )
          : EmptyState(
              title: 'No privacy requests',
              message:
                  'Data subject requests (access, correction, erasure) recorded under DPDP will appear here.',
              actionLabel: 'Record a request',
              onAction: _openCreate,
            );
    }
    final visible = _visibleItems;
    final emptyExtra = visible.isEmpty ? 1 : 0;
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView.builder(
        // The card list sits at the contract's body gutter — the header block
        // above already spent the top pad and the gap below it. The 96 bottom
        // is the compact filter FAB's clearance (component geometry, not a page
        // inset), so the last card and "Load more" stay reachable.
        padding: context.workforceBodyPadding.copyWith(bottom: 96),
        itemCount:
            1 + visible.length + emptyExtra + (_nextCursor != null ? 1 : 0),
        itemBuilder: (ctx, i) {
          if (i == 0) {
            return Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.lg),
              child: FilterToolbar(
                searchController: _searchController,
                searchHint: 'Search privacy requests',
                externalCompactFilterTrigger: true,
              ),
            );
          }
          if (visible.isEmpty && i == 1) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
              child: EmptyState(
                embedded: true,
                title: 'No privacy requests match',
                message: 'Try a different search or date filter.',
              ),
            );
          }
          final itemIndex = i - 1 - emptyExtra;
          if (itemIndex >= visible.length) {
            return Padding(
              padding: const EdgeInsets.only(top: AppSpacing.md),
              child: AppButton(
                label: _loadingMore ? 'Loading…' : 'Load more',
                icon: Icons.expand_more_rounded,
                variant: AppButtonVariant.secondary,
                loading: _loadingMore,
                onPressed: _loadMore,
              ),
            );
          }
          return Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: _DsrCard(
                  entry: visible[itemIndex],
                  onTap: () => _openDetail(visible[itemIndex]),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _desktopBody() {
    final constrained =
        _desktopQuery.isNotEmpty ||
        _typeFilter != 'any' ||
        _statusFilter != 'any' ||
        _dateRange != null;
    final refreshKey = (
      _desktopQuery,
      _typeFilter,
      _statusFilter,
      _pageFrom,
      _pageTo,
    );
    return RefreshIndicator(
      onRefresh: _refreshDesktop,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        // The table shell is a child of the body at the SAME inset as the
        // header, not flush to the window edge as it was before.
        padding: context.workforceBodyPadding,
        children: [
          AppPagedDataTable<DsrEntry>(
            controller: _tableController,
            refreshKey: refreshKey,
            pageSize: 50,
            fetch: _fetchPage,
            naturalHeight: true,
            minTableWidth: 1280,
            onTotalChanged: (total) {
              if (mounted && total != _total) setState(() => _total = total);
            },
            columnFilters: _tableColumnFilters,
            controlBand: _desktopControls(),
            loadErrorMessage:
                'Could not load privacy requests. Please check your connection and retry.',
            emptyBuilder: (_) => Padding(
              padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
              child: EmptyState(
                embedded: true,
                title: constrained
                    ? 'No privacy requests match'
                    : 'No privacy requests',
                message: constrained
                    ? 'Try a different search or filter.'
                    : 'Recorded data subject requests will appear here.',
                actionLabel: constrained ? 'Clear filters' : 'Record a request',
                onAction: constrained ? _clearFiltersAndSearch : _openCreate,
              ),
            ),
            columns: const [
              DataColumn(label: Text('SUBJECT')),
              DataColumn(label: Text('EMAIL')),
              DataColumn(label: Text('PHONE')),
              DataColumn(label: Text('CATEGORY')),
              DataColumn(label: Text('STATUS')),
              DataColumn(label: Text('REQUESTED BY')),
              DataColumn(label: Text('CREATED')),
              DataColumn(label: Text('RESOLVED')),
              DataColumn(label: Text('ACTION')),
            ],
            cellsBuilder: (context, entry, _) => [
              DataCell(_tableText(entry.subjectName ?? '—', 180)),
              DataCell(_tableText(entry.subjectEmail ?? '—', 210)),
              DataCell(_tableText(entry.subjectPhone ?? '—', 150)),
              DataCell(_TypeCell(type: entry.requestType)),
              DataCell(_StatusChip(status: entry.status)),
              DataCell(_tableText(entry.requestedBy, 180)),
              DataCell(Text(formatDate(entry.createdAt))),
              // Unresolved requests (pending / in progress) have no resolvedAt
              // — show the shared '—' placeholder, never a blank cell.
              DataCell(
                Text(
                  entry.resolvedAt == null ? '—' : formatDate(entry.resolvedAt),
                ),
              ),
              DataCell(
                IconButton(
                  tooltip: 'View privacy request',
                  icon: const Icon(Icons.visibility_outlined, size: 19),
                  onPressed: () => _openDetail(entry),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _desktopControls() {
    return FilterToolbar(
      searchController: _searchController,
      searchHint: 'Search privacy requests',
      filters: _filterSpecs,
    );
  }

  Widget _tableText(String value, double width) => ConstrainedBox(
    constraints: BoxConstraints(maxWidth: width),
    child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
  );
}

class _TypeCell extends StatelessWidget {
  const _TypeCell({required this.type});

  final String type;

  @override
  Widget build(BuildContext context) {
    final safeType = type.trim();
    return AppChip(
      label: safeType.isEmpty
          ? 'Unknown'
          : '${safeType[0].toUpperCase()}${safeType.substring(1)}',
      variant: AppChipVariant.info,
      icon: Icons.privacy_tip_outlined,
      dense: true,
    );
  }
}

// ---------------------------------------------------------------------------
// DSR card
// ---------------------------------------------------------------------------

class _DsrCard extends StatelessWidget {
  const _DsrCard({required this.entry, required this.onTap});

  final DsrEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return HrmsClaySurface(
      radius: AppRadius.md,
      clip: Clip.antiAlias,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _TypeBadge(type: entry.requestType),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              entry.subjectName?.isNotEmpty == true
                                  ? entry.subjectName!
                                  : entry.subjectEmail ?? '(unnamed subject)',
                              style: TextStyle(
                                color: colors.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 13.5,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: AppSpacing.sm),
                          _StatusChip(status: entry.status),
                        ],
                      ),
                      if (entry.subjectEmail != null &&
                          entry.subjectName?.isNotEmpty == true) ...[
                        const SizedBox(height: 2),
                        Text(
                          entry.subjectEmail!,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                      const SizedBox(height: 4),
                      Text(
                        _relativeDate(entry.createdAt),
                        style: TextStyle(
                          color: colors.textTertiary,
                          fontSize: 11.5,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Icon(
                  Icons.chevron_right_rounded,
                  color: colors.textTertiary,
                  size: 18,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _relativeDate(DateTime? dt) {
    if (dt == null) return '';
    final diff = DateTime.now().difference(dt);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return formatDate(dt); // dd-MMM-yyyy (§4.7)
  }
}

// ---------------------------------------------------------------------------
// Type badge
// ---------------------------------------------------------------------------

class _TypeBadge extends StatelessWidget {
  const _TypeBadge({required this.type});

  final String type;

  @override
  Widget build(BuildContext context) {
    final (accent, icon) = _style();
    final bg = context.isHrmsClay
        ? context.hrmsClay.semanticSurface(accent, strong: true)
        : Color.alphaBlend(
            accent.withValues(alpha: 0.12),
            context.colors.surface,
          );
    final fg = context.hrmsClay.semanticInk(
      accent,
      background: bg,
      minimumContrast: 3,
    );
    return Container(
      width: 38,
      height: 38,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.md),
      ),
      child: Icon(icon, size: 18, color: fg),
    );
  }

  // Theme-token accents only (§0.3) — no raw hex colors.
  (Color accent, IconData icon) _style() {
    switch (type) {
      case 'access':
        return (AppColors.primary, Icons.download_outlined);
      case 'correction':
        return (AppColors.tertiary, Icons.edit_note_rounded);
      case 'erasure':
        return (AppColors.error, Icons.delete_outline_rounded);
      default:
        return (AppColors.primary, Icons.shield_outlined);
    }
  }
}

// ---------------------------------------------------------------------------
// Status chip
// ---------------------------------------------------------------------------

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final (AppChipVariant variant, IconData icon) = switch (status) {
      'pending' => (AppChipVariant.warning, Icons.hourglass_empty_rounded),
      'in_progress' => (AppChipVariant.info, Icons.sync_rounded),
      'completed' => (
        AppChipVariant.success,
        Icons.check_circle_outline_rounded,
      ),
      'rejected' => (AppChipVariant.danger, Icons.cancel_outlined),
      _ => (AppChipVariant.neutral, Icons.help_outline_rounded),
    };
    final label = status.replaceAll('_', ' ');
    return AppChip(
      label: '${label[0].toUpperCase()}${label.substring(1)}',
      variant: variant,
      icon: icon,
    );
  }
}

// ---------------------------------------------------------------------------
// Create DSR dialog
// ---------------------------------------------------------------------------

class _CreateDsrDialog extends StatefulWidget {
  const _CreateDsrDialog();

  @override
  State<_CreateDsrDialog> createState() => _CreateDsrDialogState();
}

class _CreateDsrDialogState extends State<_CreateDsrDialog> {
  static const _typeItems = ['access', 'correction', 'erasure'];

  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _emailCtrl = TextEditingController();
  final _phoneCtrl = TextEditingController();
  final _detailsCtrl = TextEditingController();

  String _requestType = 'access';
  bool _submitting = false;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _emailCtrl.dispose();
    _phoneCtrl.dispose();
    _detailsCtrl.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_submitting) return;
    setState(() => _submitting = true);
    try {
      final entry = await context.read<DpdpApi>().createDsr(
        requestType: _requestType,
        subjectName: _nameCtrl.text.trim().isEmpty
            ? null
            : _nameCtrl.text.trim(),
        subjectEmail: _emailCtrl.text.trim().isEmpty
            ? null
            : _emailCtrl.text.trim(),
        subjectPhone: _phoneCtrl.text.trim().isEmpty
            ? null
            : _phoneCtrl.text.trim(),
        details: _detailsCtrl.text.trim().isEmpty
            ? null
            : _detailsCtrl.text.trim(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(entry);
    } catch (e) {
      if (!mounted) return;
      setState(() => _submitting = false);
      AppSnack.error(context, 'Could not record request. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AppSideSheetScaffold(
      title: 'Record privacy request',
      onClose: () {
        if (!_submitting) Navigator.of(context).pop();
      },
      body: Form(
        key: _formKey,
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(AppSpacing.xl),
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              FormSection(
                title: 'Request type',
                icon: Icons.category_outlined,
                children: [
                  AppSearchableSelect<String>(
                    value: _requestType,
                    label: 'Request type',
                    showLabel: false,
                    searchHint: 'Select type...',
                    items: [
                      for (final type in _typeItems)
                        AppSearchableItem<String>(
                          type,
                          '${type[0].toUpperCase()}${type.substring(1)}',
                        ),
                    ],
                    onChanged: (value) {
                      if (value != null) {
                        setState(() => _requestType = value);
                      }
                    },
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Subject details (optional)',
                icon: Icons.person_outline,
                children: [
                  AppTextField(
                    controller: _nameCtrl,
                    label: 'Subject name',
                    hint: 'Full name',
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppTextField(
                    controller: _emailCtrl,
                    label: 'Subject email',
                    hint: 'email@example.com',
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppTextField(
                    controller: _phoneCtrl,
                    label: 'Subject phone',
                    hint: '+91 98000 00000',
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                  ),
                ],
              ),
              const SizedBox(height: AppSpacing.lg),
              FormSection(
                title: 'Details (optional)',
                icon: Icons.notes_outlined,
                children: [
                  AppTextField(
                    controller: _detailsCtrl,
                    label: 'Details',
                    hint:
                        'Nature of the request, context, relevant data categories...',
                    maxLines: 4,
                    textInputAction: TextInputAction.done,
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
      bottomNavigationBar: HrmsClayControlBar(
        padding: const EdgeInsets.all(AppSpacing.lg),
        safeBottom: true,
        fallbackBorderColor: colors.softBorder,
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.secondary,
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: 'Record request',
                loading: _submitting,
                onPressed: _submit,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Detail / status-update dialog
// ---------------------------------------------------------------------------

class _DetailDialog extends StatefulWidget {
  const _DetailDialog({required this.entry});

  final DsrEntry entry;

  @override
  State<_DetailDialog> createState() => _DetailDialogState();
}

class _DetailDialogState extends State<_DetailDialog> {
  static const _statusOptions = [
    'pending',
    'in_progress',
    'completed',
    'rejected',
  ];

  late String _status;
  final _noteCtrl = TextEditingController();
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _status = widget.entry.status;
    _noteCtrl.text = widget.entry.resolutionNote ?? '';
  }

  @override
  void dispose() {
    _noteCtrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      final updated = await context.read<DpdpApi>().updateDsrStatus(
        id: widget.entry.id,
        status: _status,
        resolutionNote: _noteCtrl.text.trim().isEmpty
            ? null
            : _noteCtrl.text.trim(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(updated);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not update status. Please try again.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final entry = widget.entry;
    final title =
        '${entry.requestType[0].toUpperCase()}${entry.requestType.substring(1)} request';

    return AppSideSheetScaffold(
      title: title,
      onClose: () {
        if (!_saving) Navigator.of(context).pop();
      },
      actions: [
        Center(child: _StatusChip(status: entry.status)),
        const SizedBox(width: AppSpacing.sm),
      ],
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.xl),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: _TypeBadge(type: entry.requestType),
            ),
            const SizedBox(height: AppSpacing.lg),
            _divider(colors),
            const SizedBox(height: AppSpacing.lg),
            _infoRow(colors, 'ID', entry.id),
            if (entry.subjectName?.isNotEmpty == true)
              _infoRow(colors, 'Subject name', entry.subjectName!),
            if (entry.subjectEmail?.isNotEmpty == true)
              _infoRow(colors, 'Email', entry.subjectEmail!),
            if (entry.subjectPhone?.isNotEmpty == true)
              _infoRow(colors, 'Phone', entry.subjectPhone!),
            if (entry.details?.isNotEmpty == true)
              _infoRow(colors, 'Details', entry.details!),
            _infoRow(
              colors,
              'Received',
              entry.createdAt != null ? formatDateTime(entry.createdAt) : '—',
            ),
            const SizedBox(height: AppSpacing.lg),
            _divider(colors),
            const SizedBox(height: AppSpacing.lg),
            Text(
              'Update status',
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w700,
                fontSize: 13.5,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            AppSearchableSelect<String>(
              value: _status,
              label: 'Status',
              showLabel: false,
              searchHint: 'Select status...',
              items: [
                for (final status in _statusOptions)
                  AppSearchableItem<String>(
                    status,
                    '${status[0].toUpperCase()}${status.replaceAll('_', ' ').substring(1)}',
                  ),
              ],
              onChanged: (value) {
                if (value != null) setState(() => _status = value);
              },
            ),
            const SizedBox(height: AppSpacing.sm),
            AppTextField(
              controller: _noteCtrl,
              label: 'Resolution note',
              hint: 'Describe the action taken or reason for rejection...',
              maxLines: 3,
              textInputAction: TextInputAction.done,
            ),
          ],
        ),
      ),
      bottomNavigationBar: HrmsClayControlBar(
        padding: const EdgeInsets.all(AppSpacing.lg),
        safeBottom: true,
        fallbackBorderColor: colors.softBorder,
        child: AppButton(
          label: 'Save changes',
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: _saving,
          onPressed: _save,
        ),
      ),
    );
  }

  Widget _divider(AppPalette colors) =>
      Divider(color: colors.softBorder, height: 1);

  Widget _infoRow(AppPalette colors, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 110,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(color: colors.textPrimary, fontSize: 13),
            ),
          ),
        ],
      ),
    );
  }
}
