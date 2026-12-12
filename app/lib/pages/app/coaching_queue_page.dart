import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../models/call_log_entry.dart';
import '../../services/call_log_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/call_notes_sheet.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page header band — keyed so the banded call gutter (`D-400`) is
/// assertable from a widget test.
const Key coachingQueueHeaderKey = ValueKey<String>('coaching-queue-header');

/// Day 99 (§7.7) — the manager "Coaching review" QUEUE: flagged (important) calls across the
/// reviewer's scope, newest first. Role-gated by the router redirect + the backend route.
/// Tapping a call opens the notes reader WITH a feedback composer so the manager reviews and
/// coaches in one place; the agent is notified and can read the feedback on their Calls tab.
class CoachingQueuePage extends StatefulWidget {
  const CoachingQueuePage({super.key, this.api});

  /// Test seam: an injected [CallLogApi] (else resolved from the provider tree).
  final CallLogApi? api;

  @override
  State<CoachingQueuePage> createState() => _CoachingQueuePageState();
}

class _CoachingQueuePageState extends State<CoachingQueuePage> {
  CallLogApi get _api => widget.api ?? context.read<CallLogApi>();

  final List<CoachingQueueEntry> _entries = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _autoLoadScheduled = false;
  String? _error;
  bool _notMigrated = false;
  bool _hasMore = false;
  ({String before, String beforeId})? _cursor;
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  String? _branchId;
  String? _agentId;
  String? _callTypeFilter;
  String? _flaggedById;
  String? _feedbackState;
  DateTimeRange? _dateRange;
  List<CoachingQueueFilterOption> _branches = const [];
  List<CoachingQueueFilterOption> _agents = const [];
  List<CoachingQueueFilterOption> _flaggers = const [];
  int _requestGeneration = 0;
  int _filterOptionsGeneration = 0;
  bool? _lastDataTableMode;
  Timer? _searchDebounce;
  final PagedListController _tableController = PagedListController();

  @override
  void initState() {
    super.initState();
    _loadFilterOptions();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tableMode = context.useDataTable;
    if (_lastDataTableMode == tableMode) return;
    _lastDataTableMode = tableMode;
    if (!tableMode) {
      _load();
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchDebounce?.cancel();
    _tableController.dispose();
    super.dispose();
  }

  /// Load complete role-scoped option catalogs independently of the current
  /// 50-row page so every header/FAB choice remains reachable.
  Future<void> _loadFilterOptions() async {
    final generation = ++_filterOptionsGeneration;
    try {
      final options = await _api.fetchCoachingQueueFilterOptions();
      if (!mounted || generation != _filterOptionsGeneration) return;
      setState(() {
        _branches = options.branches;
        _agents = options.agents;
        _flaggers = options.flaggers;
      });
    } catch (_) {
      // Best effort only. The queue, search and date filter remain usable when
      // an older deployment cannot provide the option catalog yet.
    }
  }

  Future<void> _load() async {
    final generation = ++_requestGeneration;
    final branchId = _branchId;
    final agentId = _agentId;
    final callType = _callTypeFilter;
    final flaggedById = _flaggedById;
    final feedbackState = _feedbackState;
    final range = _dateRange;
    _autoLoadScheduled =
        false; // a refresh mid-scroll must let the new footer re-arm auto-load
    setState(() {
      _loading = true;
      _error = null;
      _notMigrated = false;
    });
    try {
      final page = await _api.fetchCoachingQueue(
        branchId: branchId,
        agentId: agentId,
        callType: callType,
        flaggedById: flaggedById,
        feedbackState: feedbackState,
        from: range == null ? null : _ymd(range.start),
        to: range == null ? null : _ymd(range.end),
        q: _query,
      );
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _entries
          ..clear()
          ..addAll(page.entries);
        _hasMore = page.hasMore;
        _cursor = page.nextCursor;
        _loading = false;
      });
    } on DioException catch (e) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _loading = false;
        if (e.response?.statusCode == 503 &&
            (e.response?.data is Map) &&
            (e.response?.data as Map)['error'] == 'not_migrated') {
          _notMigrated = true;
        } else {
          _error = 'Could not load the coaching queue. Please try again.';
        }
      });
    } catch (_) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the coaching queue. Please try again.';
      });
    }
  }

  Future<void> _loadMore() async {
    _autoLoadScheduled = false;
    if (_loadingMore || !_hasMore || _cursor == null) return;
    final generation = _requestGeneration;
    final requestedCursor = _cursor!;
    final range = _dateRange;
    setState(() => _loadingMore = true);
    try {
      final page = await _api.fetchCoachingQueue(
        branchId: _branchId,
        agentId: _agentId,
        callType: _callTypeFilter,
        flaggedById: _flaggedById,
        feedbackState: _feedbackState,
        from: range == null ? null : _ymd(range.start),
        to: range == null ? null : _ymd(range.end),
        q: _query,
        before: requestedCursor.before,
        beforeId: requestedCursor.beforeId,
      );
      if (!mounted ||
          generation != _requestGeneration ||
          requestedCursor != _cursor) {
        return;
      }
      setState(() {
        final ids = _entries.map((entry) => entry.id).toSet();
        _entries.addAll(page.entries.where((entry) => ids.add(entry.id)));
        _hasMore = page.hasMore;
        _cursor = page.nextCursor;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _requestGeneration) return;
      setState(() => _loadingMore = false);
    }
  }

  void _reloadCompactIfNeeded() {
    if (!context.useDataTable) _load();
  }

  void _selectBranch(String? value) {
    if (value == _branchId) return;
    setState(() => _branchId = value);
    _reloadCompactIfNeeded();
  }

  void _selectAgent(String? value) {
    if (value == _agentId) return;
    setState(() => _agentId = value);
    _reloadCompactIfNeeded();
  }

  void _selectCallType(String? value) {
    if (value == _callTypeFilter) return;
    setState(() => _callTypeFilter = value);
    _reloadCompactIfNeeded();
  }

  void _selectFlaggedBy(String? value) {
    if (value == _flaggedById) return;
    setState(() => _flaggedById = value);
    _reloadCompactIfNeeded();
  }

  void _selectFeedbackState(String? value) {
    if (value == _feedbackState) return;
    setState(() => _feedbackState = value);
    _reloadCompactIfNeeded();
  }

  Future<void> _pickDateRange() async {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final picked = await showBrandDateRange(
      context,
      initial: _dateRange,
      firstDate: DateTime(today.year - 5),
      lastDate: today,
      title: 'Coaching date range',
    );
    if (picked == null || !mounted || picked == _dateRange) return;
    setState(() => _dateRange = picked);
    _reloadCompactIfNeeded();
  }

  void _clearDateRange() {
    if (_dateRange == null) return;
    setState(() => _dateRange = null);
    _reloadCompactIfNeeded();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  DateTimeRange _presetDateRange(String value) {
    final today = _today;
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
      'this_month' => DateTimeRange(
        start: DateTime(today.year, today.month),
        end: today,
      ),
      _ => throw ArgumentError.value(value, 'value', 'Unknown date preset'),
    };
  }

  bool _sameDateRange(DateTimeRange left, DateTimeRange right) =>
      _ymd(left.start) == _ymd(right.start) &&
      _ymd(left.end) == _ymd(right.end);

  String? get _dateFilterValue {
    final range = _dateRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameDateRange(range, _presetDateRange(preset))) return preset;
    }
    return 'selected:${_ymd(range.start)}:${_ymd(range.end)}';
  }

  void _selectDateFilter(String? value) {
    if (value == null) {
      _clearDateRange();
      return;
    }
    if (value == 'choose') {
      _pickDateRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _presetDateRange(value);
    if (_dateRange != null && _sameDateRange(_dateRange!, next)) return;
    setState(() => _dateRange = next);
    _reloadCompactIfNeeded();
  }

  List<FilterSpec> get _filterSpecs {
    final dateValue = _dateFilterValue;
    final range = _dateRange;
    return [
      if (_agents.isNotEmpty)
        FilterSpec(
          label: 'Agent',
          allLabel: 'All agents',
          value: _agentId,
          icon: Icons.person_outline_rounded,
          options: [
            for (final agent in _agents)
              AppSearchableItem<String?>(agent.id, agent.identityLabel),
          ],
          onChanged: _selectAgent,
        ),
      if (_branches.isNotEmpty)
        FilterSpec(
          label: 'Branch',
          allLabel: 'All branches',
          value: _branchId,
          icon: Icons.apartment_rounded,
          options: [
            for (final branch in _branches)
              AppSearchableItem<String?>(branch.id, branch.name),
          ],
          onChanged: _selectBranch,
        ),
      FilterSpec(
        label: 'Call type',
        allLabel: 'All call types',
        value: _callTypeFilter,
        icon: Icons.phone_in_talk_outlined,
        options: const [
          AppSearchableItem<String?>('incoming', 'Incoming'),
          AppSearchableItem<String?>('outgoing', 'Outgoing'),
          AppSearchableItem<String?>('missed', 'Missed'),
          AppSearchableItem<String?>('rejected', 'Rejected'),
          AppSearchableItem<String?>('blocked', 'Blocked'),
          AppSearchableItem<String?>('voicemail', 'Voicemail'),
          AppSearchableItem<String?>('unknown', 'Unknown'),
        ],
        onChanged: _selectCallType,
      ),
      FilterSpec(
        label: 'Occurred',
        allLabel: 'All dates',
        value: dateValue,
        icon: Icons.date_range_rounded,
        options: [
          const AppSearchableItem<String?>('today', 'Today'),
          const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
          const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
          const AppSearchableItem<String?>('this_month', 'This month'),
          if (range != null && dateValue?.startsWith('selected:') == true)
            AppSearchableItem<String?>(
              dateValue,
              '${formatDate(range.start)} - ${formatDate(range.end)}',
            ),
          const AppSearchableItem<String?>('choose', 'Choose date range...'),
        ],
        onChanged: _selectDateFilter,
      ),
      if (_flaggers.isNotEmpty)
        FilterSpec(
          label: 'Flagged by',
          allLabel: 'All flaggers',
          value: _flaggedById,
          icon: Icons.flag_outlined,
          options: [
            for (final flagger in _flaggers)
              AppSearchableItem<String?>(flagger.id, flagger.identityLabel),
          ],
          onChanged: _selectFlaggedBy,
        ),
      FilterSpec(
        label: 'Feedback',
        allLabel: 'All feedback',
        value: _feedbackState,
        icon: Icons.rate_review_outlined,
        options: const [
          AppSearchableItem<String?>('has_feedback', 'Has feedback'),
          AppSearchableItem<String?>('awaiting_feedback', 'Awaiting feedback'),
        ],
        onChanged: _selectFeedbackState,
      ),
    ];
  }

  bool get _hasActiveFilters =>
      _branchId != null ||
      _agentId != null ||
      _callTypeFilter != null ||
      _flaggedById != null ||
      _feedbackState != null ||
      _dateRange != null ||
      _query.trim().isNotEmpty;

  void _clearAllFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _query = '';
      _branchId = null;
      _agentId = null;
      _callTypeFilter = null;
      _flaggedById = null;
      _feedbackState = null;
      _dateRange = null;
    });
    _reloadCompactIfNeeded();
  }

  Future<void> _openReview(CoachingQueueEntry e) async {
    await showAppSideSheet<bool>(
      context,
      child: CallNotesSheet(api: _api, callId: e.id, canAddFeedback: true),
    );
    // Always refresh on return: a scrim/back-gesture dismiss returns null even when feedback was
    // written, so the pop value can't be trusted — the queue's feedback_count must reflect it.
    if (!mounted) return;
    if (context.useDataTable) {
      _tableController.refresh();
    } else {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final filters = _filterSpecs;
    return AppShell(
      activeNav: 'coaching-queue',
      floatingActionButton:
          context.useCompactDataFilters &&
              !_loading &&
              _error == null &&
              !_notMigrated
          ? FilterFab(
              filters: filters,
              onClearAll: _hasActiveFilters ? _clearAllFilters : null,
              heroTag: 'coaching-queue-filter-fab',
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(),
          if (!context.useDataTable)
            Padding(
              // The control band takes the body's gutter, like the
              // registries' does (`D-390`). Its own 8 below is app structure —
              // the frame has no toolbar — so only the gutter moves (`D-400`).
              padding: EdgeInsets.fromLTRB(
                context.callGutterX,
                0,
                context.callGutterX,
                AppSpacing.sm,
              ),
              child: _searchToolbar(
                filters,
                externalCompactFilterTrigger: true,
              ),
            ),
          Expanded(child: _body(filters)),
        ],
      ),
    );
  }

  Widget _header() {
    final colors = context.colors;
    return Padding(
      key: coachingQueueHeaderKey,
      // `76:344` pads 24/28 and opens its sections 16 apart; `600:21589`
      // does 16 and 12. `pageHeaderPadding` is the app-wide 24 (16 under the
      // mobile-nav switch at 900) and is neither (`D-400`).
      padding: context.callHeaderPadding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Call coaching',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: context.pageTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
        ],
      ),
    );
  }

  Widget _body(List<FilterSpec> filters) {
    if (context.useDataTable) return _tableBody(filters);
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.error_outline_rounded,
        title: 'Couldn’t load the queue',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    if (_notMigrated) {
      return const EmptyState(
        icon: Icons.cloud_sync_outlined,
        title: 'Coaching isn’t set up yet',
        message:
            'This will light up once call coaching is enabled for your workspace.',
      );
    }
    final visibleEntries = _visibleEntries;
    if (visibleEntries.isEmpty) {
      if (_hasActiveFilters) {
        return EmptyState(
          title: 'No coaching calls match',
          message: 'Clear filters and search to see all flagged calls.',
          actionLabel: 'Clear filters & search',
          onAction: _clearAllFilters,
        );
      }
      return const EmptyState(
        title: 'No calls flagged for review',
        message:
            'When you or your agents flag a call as important, it shows up here for coaching.',
      );
    }
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView.separated(
        padding: context.callBodyPadding,
        itemCount: visibleEntries.length + (_hasMore ? 1 : 0),
        separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
        itemBuilder: (context, i) {
          if (i >= visibleEntries.length) return _loadMoreTile();
          return _entryCard(visibleEntries[i]);
        },
      ),
    );
  }

  List<CoachingQueueEntry> get _visibleEntries {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return List<CoachingQueueEntry>.unmodifiable(_entries);
    bool contains(String? value) =>
        value?.toLowerCase().contains(query) == true;
    return _entries
        .where(
          (entry) =>
              contains(entry.agentEmpCode) ||
              contains(entry.agentName) ||
              contains(entry.agentBranchName) ||
              contains(entry.customerName) ||
              contains(entry.flaggedByName),
        )
        .toList(growable: false);
  }

  Widget _tableBody(List<FilterSpec> filters) {
    final hasActiveFilters = _hasActiveFilters;
    final filtersByLabel = {for (final filter in filters) filter.label: filter};

    return ListView(
      padding: EdgeInsets.zero,
      children: [
        AppPagedDataTable<CoachingQueueEntry>(
          controller: _tableController,
          refreshKey: _tableRefreshKey,
          pageSize: 50,
          fetch: _fetchTablePage,
          minTableWidth: 1260,
          naturalHeight: true,
          controlBand: _tableControlBand(filters),
          columnFilters: {
            1: ?filtersByLabel['Agent'],
            2: ?filtersByLabel['Branch'],
            4: filtersByLabel['Call type']!,
            5: filtersByLabel['Occurred']!,
            7: ?filtersByLabel['Flagged by'],
            9: filtersByLabel['Feedback']!,
          },
          loadErrorMessage:
              'Could not load the coaching queue. Please try again.',
          errorBuilder: _tableErrorBuilder,
          emptyBuilder: (_) => EmptyState(
            embedded: true,
            title: hasActiveFilters
                ? 'No coaching calls match'
                : 'No calls flagged for review',
            message: hasActiveFilters
                ? 'Clear filters and search to see all flagged calls.'
                : 'Try a different branch, agent, or date range.',
            actionLabel: hasActiveFilters ? 'Clear filters & search' : null,
            onAction: hasActiveFilters ? _clearAllFilters : null,
          ),
          columns: const [
            DataColumn(label: Text('EMP CODE')),
            DataColumn(label: Text('AGENT')),
            DataColumn(label: Text('BRANCH')),
            DataColumn(label: Text('CUSTOMER')),
            DataColumn(label: Text('CALL TYPE')),
            DataColumn(label: Text('OCCURRED')),
            DataColumn(label: Text('DURATION'), numeric: true),
            DataColumn(label: Text('FLAGGED BY')),
            DataColumn(label: Text('NOTES'), numeric: true),
            DataColumn(label: Text('FEEDBACK'), numeric: true),
            DataColumn(label: Text('ACTION')),
          ],
          cellsBuilder: (context, entry, _) => _entryCells(entry),
        ),
      ],
    );
  }

  String get _tableRefreshKey => [
    _branchId ?? '',
    _agentId ?? '',
    _callTypeFilter ?? '',
    _flaggedById ?? '',
    _feedbackState ?? '',
    _dateRange == null ? '' : _ymd(_dateRange!.start),
    _dateRange == null ? '' : _ymd(_dateRange!.end),
    _query.trim(),
  ].join('|');

  Future<PagedResult<CoachingQueueEntry>> _fetchTablePage(int page, int limit) {
    final range = _dateRange;
    return _api.fetchCoachingQueuePage(
      page: page,
      limit: limit,
      branchId: _branchId,
      agentId: _agentId,
      callType: _callTypeFilter,
      flaggedById: _flaggedById,
      feedbackState: _feedbackState,
      from: range == null ? null : _ymd(range.start),
      to: range == null ? null : _ymd(range.end),
      q: _query,
    );
  }

  Widget _tableErrorBuilder(
    BuildContext context,
    Object error,
    VoidCallback retry,
  ) {
    if (error is DioException &&
        error.response?.statusCode == 503 &&
        error.response?.data is Map &&
        (error.response?.data as Map)['error'] == 'not_migrated') {
      return const EmptyState(
        embedded: true,
        icon: Icons.cloud_sync_outlined,
        title: 'Coaching isn’t set up yet',
        message:
            'This will light up once call coaching is enabled for your workspace.',
      );
    }
    return EmptyState(
      embedded: true,
      icon: Icons.error_outline_rounded,
      title: 'Couldn’t load the queue',
      message: 'Could not load the coaching queue. Please try again.',
      actionLabel: 'Retry',
      onAction: retry,
    );
  }

  Widget _tableControlBand(List<FilterSpec> filters) {
    return _searchToolbar(filters);
  }

  Widget _searchToolbar(
    List<FilterSpec> filters, {
    bool externalCompactFilterTrigger = false,
  }) {
    return FilterToolbar(
      searchController: _searchController,
      searchHint: 'Search coaching calls',
      onSearchChanged: _onSearchChanged,
      filters: filters,
      externalCompactFilterTrigger: externalCompactFilterTrigger,
    );
  }

  void _onSearchChanged(String value) {
    final next = value.trim();
    if (next == _query) return;
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (!mounted || next == _query) return;
      setState(() => _query = next);
      _reloadCompactIfNeeded();
    });
  }

  List<DataCell> _entryCells(CoachingQueueEntry entry) {
    final customer = entry.customerName ?? 'Unmatched number';
    final (callLabel, callVariant, callIcon) = switch (entry.callType) {
      CallType.incoming => (
        'Incoming',
        AppChipVariant.success,
        Icons.call_received_rounded,
      ),
      CallType.outgoing => (
        'Outgoing',
        AppChipVariant.info,
        Icons.call_made_rounded,
      ),
      CallType.missed => (
        'Missed',
        AppChipVariant.danger,
        Icons.call_missed_rounded,
      ),
      CallType.rejected => (
        'Rejected',
        AppChipVariant.warning,
        Icons.phone_disabled_rounded,
      ),
      CallType.blocked => (
        'Blocked',
        AppChipVariant.neutral,
        Icons.block_rounded,
      ),
      CallType.voicemail => (
        'Voicemail',
        AppChipVariant.info,
        Icons.voicemail_rounded,
      ),
      CallType.unknown => (
        'Unknown',
        AppChipVariant.neutral,
        Icons.help_outline_rounded,
      ),
    };
    return [
      DataCell(Text(_tableValue(entry.agentEmpCode))),
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 180),
          child: Text(
            entry.agentName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
      DataCell(Text(_tableValue(entry.agentBranchName))),
      DataCell(
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 190),
          child: Text(customer, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
      ),
      DataCell(
        AppChip(
          label: callLabel,
          variant: callVariant,
          icon: callIcon,
          dense: true,
        ),
      ),
      DataCell(Text(_fmtDateTime(entry.occurredAt))),
      DataCell(Text(_fmtDuration(entry.durationSeconds))),
      DataCell(Text(_tableValue(entry.flaggedByName))),
      DataCell(Text('${entry.noteCount}')),
      DataCell(Text('${entry.feedbackCount}')),
      DataCell(
        IconButton(
          tooltip: 'Open coaching review',
          icon: const Icon(Icons.rate_review_outlined, size: 20),
          onPressed: () => _openReview(entry),
        ),
      ),
    ];
  }

  String _tableValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  Widget _loadMoreTile() {
    if (!_loadingMore && !_autoLoadScheduled && _hasMore && _cursor != null) {
      _autoLoadScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.lg),
      child: Center(
        child: _loadingMore
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : AppButton(
                label: 'Load more',
                icon: Icons.refresh_rounded,
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: _loadMore,
              ),
      ),
    );
  }

  Widget _entryCard(CoachingQueueEntry e) {
    final colors = context.colors;
    final customer = e.customerName ?? 'Unmatched number';
    return InkWell(
      onTap: () => _openReview(e),
      borderRadius: BorderRadius.circular(AppRadius.lg),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.lg),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          border: Border.all(color: colors.softBorder),
          boxShadow: colors.isDark ? null : AppShadow.sm,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  _typeIcon(e.callType),
                  size: 18,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    customer,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w800,
                      fontSize: 15,
                    ),
                  ),
                ),
                if (e.feedbackCount > 0)
                  AppChip(
                    label: '${e.feedbackCount} feedback',
                    variant: AppChipVariant.warning,
                    icon: Icons.rate_review_outlined,
                    dense: true,
                  )
                else if (e.noteCount > 0)
                  AppChip(
                    label: '${e.noteCount} note${e.noteCount == 1 ? '' : 's'}',
                    variant: AppChipVariant.info,
                    icon: Icons.sticky_note_2_outlined,
                    dense: true,
                  ),
              ],
            ),
            const SizedBox(height: 6),
            // §1.1.12 — employee identity: code + name (+ branch) together.
            Row(
              children: [
                EmployeeCodeChip(e.agentEmpCode, dense: true),
                if ((e.agentEmpCode ?? '').trim().isNotEmpty)
                  const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: Text(
                    e.agentBranchName != null &&
                            e.agentBranchName!.trim().isNotEmpty
                        ? 'Agent: ${e.agentName} · ${e.agentBranchName}'
                        : 'Agent: ${e.agentName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 2),
            Text(
              '${_fmtDateTime(e.occurredAt)} · ${_fmtDuration(e.durationSeconds)}',
              style: TextStyle(color: colors.textSecondary, fontSize: 12),
            ),
            if (e.flaggedByName != null) ...[
              const SizedBox(height: 2),
              Text(
                'Flagged by ${e.flaggedByName}',
                style: TextStyle(color: colors.textSecondary, fontSize: 11.5),
              ),
            ],
          ],
        ),
      ),
    );
  }

  IconData _typeIcon(CallType t) => switch (t) {
    CallType.incoming => Icons.call_received_rounded,
    CallType.outgoing => Icons.call_made_rounded,
    CallType.missed => Icons.call_missed_rounded,
    CallType.rejected => Icons.phone_disabled_rounded,
    CallType.blocked => Icons.block_rounded,
    CallType.voicemail => Icons.voicemail_rounded,
    CallType.unknown => Icons.help_outline_rounded,
  };

  String _fmtDuration(int seconds) {
    if (seconds <= 0) return 'Missed';
    final m = seconds ~/ 60;
    final s = seconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  String _fmtDateTime(DateTime d) => formatDateTime(d);

  static String _ymd(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-'
      '${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';
}
