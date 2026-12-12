import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/automation_runs_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

/// Test handle for this route's FIRST page-level block — the inline notice that
/// explains what "Blocked" means. It carries `context.workforceHeaderPadding`,
/// the shared W5 body contract (`D-401`).
///
/// Automation activity `519:4380` (DARK twin `519:4503`) insets every block
/// inside `Content` by 28 across and opens 24 down, with a 16 gap to the block
/// under it. This screen has a desktop frame and its dark twin and NO tablet or
/// mobile frame, so the 600-1023 band reuses the desktop numbers and the
/// 320-599 row (16 / 16 / 12) is the house convention every other adopted body
/// in the wave already draws — not a frame measurement.
///
/// This route owns no in-body page header: its title, Back and the shell
/// actions are drawn by [AppShell]'s shared body context bar. The notice is
/// therefore the page's opening block, so the contract's top pad lands on it.
const Key automationRunsHeaderKey = ValueKey<String>('automation-runs-header');

/// Everything under that notice — the KPI strip plus the desktop runs table or
/// the compact run-card list — at the SAME gutter
/// (`context.workforceBodyPadding`). The notice already spent the top pad, so
/// this opens at 0. Both branches key the same node because only one of them is
/// ever mounted: the table from 1024 up, the cards below it.
const Key automationRunsBodyKey = ValueKey<String>('automation-runs-body');

/// Day 129 — Automation activity (ops dashboard). KPI cards over the last 24h + a keyset-paginated
/// recent-runs list, with Event / visible Outcome / Occurred filters and a per-action drill that surfaces
/// blocked/failed action outcomes (e.g. a WhatsApp send skipped for missing consent / unapproved template).
///
/// Body geometry (`D-401`): [automationRunsHeaderKey] carries
/// [ResponsiveContext.workforceHeaderPadding] and [automationRunsBodyKey]
/// carries [ResponsiveContext.workforceBodyPadding], banded by `anvBandFor` on
/// the contract's 600 / 1024 edges. Only the page gutter is the contract's —
/// the run cards, the side sheet and the table's own cells keep their internal
/// insets.
class AutomationRunsPage extends StatefulWidget {
  const AutomationRunsPage({super.key});
  @override
  State<AutomationRunsPage> createState() => _AutomationRunsPageState();
}

class _AutomationRunsPageState extends State<AutomationRunsPage> {
  bool _loading = true;
  String? _error;
  bool _summaryLoading = true;
  String? _summaryError;
  RunSummary? _summary;
  List<AutomationRun> _runs = const [];
  String? _cursor;
  bool _hasMore = false;
  bool _loadingMore = false;
  List<String> _eventTypes = const [];
  String? _eventType;
  String? _outcomeState;
  DateTimeRange? _occurredRange;
  bool? _lastDataTableMode;
  final PagedListController _tableController = PagedListController();
  int _compactRequestGeneration = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final tableMode = context.useDataTable;
    if (_lastDataTableMode == tableMode) return;
    _lastDataTableMode = tableMode;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || context.useDataTable != tableMode) return;
      if (tableMode) {
        _loadSummary();
      } else {
        _load();
      }
    });
  }

  @override
  void dispose() {
    _tableController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final generation = ++_compactRequestGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    try {
      final api = context.read<AutomationRunsApi>();
      // KPIs + first page are independent → fetch concurrently (Dart-3 record `.wait` preserves types).
      final (s, eventTypes, p) = await (
        api.summary(hours: 24),
        api.eventTypes(),
        api.list(
          eventType: _eventType,
          outcomeState: _outcomeState,
          from: _filterFrom,
          to: _filterTo,
          limit: 50,
        ),
      ).wait;
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() {
        _summary = s;
        _summaryLoading = false;
        _summaryError = null;
        _eventTypes = eventTypes;
        _runs = p.runs;
        _cursor = p.nextCursor;
        _hasMore = p.nextCursor != null;
        _loading = false;
      });
    } catch (_) {
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() {
        _error =
            'Could not load automation activity. Check your connection and retry.';
        _loading = false;
      });
    }
  }

  Future<void> _loadSummary() async {
    setState(() {
      _summaryLoading = true;
      _summaryError = null;
    });
    try {
      final api = context.read<AutomationRunsApi>();
      final (summary, eventTypes) = await (
        api.summary(hours: 24),
        api.eventTypes(),
      ).wait;
      if (!mounted) return;
      setState(() {
        _summary = summary;
        _eventTypes = eventTypes;
        _summaryLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _summaryLoading = false;
        _summaryError =
            'Could not load the automation summary or filter catalogue. Please retry.';
      });
    }
  }

  Future<PagedResult<AutomationRun>> _fetchRunPage(int page, int limit) =>
      context.read<AutomationRunsApi>().listPage(
        eventType: _eventType,
        outcomeState: _outcomeState,
        from: _filterFrom,
        to: _filterTo,
        page: page,
        limit: limit,
      );

  Future<void> _refreshDesktop() async {
    _tableController.refresh();
    await _loadSummary();
  }

  Future<void> _loadMore() async {
    if (!_hasMore || _loadingMore || _cursor == null) return;
    final generation = _compactRequestGeneration;
    final requestedCursor = _cursor;
    setState(() => _loadingMore = true);
    try {
      final p = await context.read<AutomationRunsApi>().list(
        eventType: _eventType,
        outcomeState: _outcomeState,
        from: _filterFrom,
        to: _filterTo,
        cursor: requestedCursor,
        limit: 50,
      );
      if (!mounted ||
          generation != _compactRequestGeneration ||
          requestedCursor != _cursor) {
        return;
      }
      setState(() {
        _runs = [..._runs, ...p.runs];
        _cursor = p.nextCursor;
        _hasMore = p.nextCursor != null;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() => _loadingMore = false);
      AppSnack.error(context, 'Could not load more.');
    }
  }

  void _reloadCompactIfNeeded() {
    if (!context.useDataTable) _load();
  }

  void _setEventType(String? value) {
    if (value == _eventType) return;
    setState(() => _eventType = value);
    _reloadCompactIfNeeded();
  }

  void _setOutcomeState(String? value) {
    if (value == _outcomeState) return;
    setState(() => _outcomeState = value);
    _reloadCompactIfNeeded();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  DateTimeRange _presetRange(String value) {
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

  static String _ymd(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  bool _sameRange(DateTimeRange left, DateTimeRange right) =>
      _ymd(left.start) == _ymd(right.start) &&
      _ymd(left.end) == _ymd(right.end);

  String? get _dateFilterValue {
    final range = _occurredRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameRange(range, _presetRange(preset))) return preset;
    }
    return 'selected:${_ymd(range.start)}:${_ymd(range.end)}';
  }

  DateTime? get _filterFrom {
    final start = _occurredRange?.start;
    if (start == null) return null;
    return DateTime(start.year, start.month, start.day);
  }

  DateTime? get _filterTo {
    final end = _occurredRange?.end;
    if (end == null) return null;
    return DateTime(end.year, end.month, end.day, 23, 59, 59, 999);
  }

  Future<void> _pickOccurredRange() async {
    final today = _today;
    final picked = await showBrandDateRange(
      context,
      initial: _occurredRange,
      firstDate: DateTime(today.year - 5),
      lastDate: today,
      title: 'Automation activity date range',
    );
    if (picked == null || !mounted) return;
    if (_occurredRange != null && _sameRange(_occurredRange!, picked)) return;
    setState(() => _occurredRange = picked);
    _reloadCompactIfNeeded();
  }

  void _setOccurredFilter(String? value) {
    if (value == null) {
      if (_occurredRange == null) return;
      setState(() => _occurredRange = null);
      _reloadCompactIfNeeded();
      return;
    }
    if (value == 'choose') {
      _pickOccurredRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _presetRange(value);
    if (_occurredRange != null && _sameRange(_occurredRange!, next)) return;
    setState(() => _occurredRange = next);
    _reloadCompactIfNeeded();
  }

  bool get _hasActiveFilters =>
      _eventType != null || _outcomeState != null || _occurredRange != null;

  void _clearFilters() {
    if (!_hasActiveFilters) return;
    setState(() {
      _eventType = null;
      _outcomeState = null;
      _occurredRange = null;
    });
    _reloadCompactIfNeeded();
  }

  String get _emptyTitle => _hasActiveFilters
      ? 'No matching automation activity'
      : 'No automation activity yet';

  String get _emptyMessage => _hasActiveFilters
      ? 'No runs match the selected Event, Outcome, and Occurred filters.'
      : 'When your automations run, each execution shows here with its outcome and timing.';

  List<FilterSpec> get _filterSpecs {
    final dateValue = _dateFilterValue;
    final range = _occurredRange;
    return [
      FilterSpec(
        label: 'Event',
        allLabel: 'All events',
        value: _eventType,
        icon: Icons.bolt_outlined,
        options: [
          for (final eventType in _eventTypes)
            AppSearchableItem(eventType, eventType),
        ],
        onChanged: _setEventType,
      ),
      FilterSpec(
        label: 'Outcome',
        allLabel: 'All outcomes',
        value: _outcomeState,
        icon: Icons.rule_rounded,
        options: const [
          AppSearchableItem('processed', 'Processed'),
          AppSearchableItem('blocked', 'Blocked'),
          AppSearchableItem('failed', 'Failed'),
          AppSearchableItem('guard_stopped', 'Guard stopped'),
        ],
        onChanged: _setOutcomeState,
      ),
      FilterSpec(
        label: 'Occurred',
        allLabel: 'All dates',
        value: dateValue,
        icon: Icons.date_range_rounded,
        options: [
          const AppSearchableItem('today', 'Today'),
          const AppSearchableItem('last_7_days', 'Last 7 days'),
          const AppSearchableItem('last_30_days', 'Last 30 days'),
          const AppSearchableItem('this_month', 'This month'),
          if (range != null && dateValue?.startsWith('selected:') == true)
            AppSearchableItem(
              dateValue,
              '${formatDate(range.start)} - ${formatDate(range.end)}',
            ),
          const AppSearchableItem('choose', 'Choose date range...'),
        ],
        onChanged: _setOccurredFilter,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'crm-settings',
      pageVisualId: 'crm-automations',
      title: 'Automation activity',
      showBack: true,
      backFallback: '/app/settings/automations',
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: _filterSpecs,
              onClearAll: _hasActiveFilters ? _clearFilters : null,
              heroTag: 'automation-runs-filters',
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Approved W5 banner. Placed in build, above the table/compact branch,
          // so BOTH paths show it — first attempt landed inside _actionRow and
          // would have repeated it on every row.
          Padding(
            key: automationRunsHeaderKey,
            // The page-level gutter (`D-401`), banded by `anvBandFor`: 28 / 28
            // / 16 across, 24 / 24 / 16 down, 16 / 12 below. The notice used to
            // be an unwrapped child of this stretched Column, so it ran flush
            // into both window edges while everything under it was inset.
            padding: context.workforceHeaderPadding,
            child: const AppInlineNotice(
              title:
                  'Blocked means a rule matched but a guard stopped it — a consent '
                  'block, a quiet-hour window or a missing template. It is not a '
                  'failure.',
            ),
          ),
          Expanded(child: _body()),
        ],
      ),
    );
  }

  Widget _body() {
    if (context.useDataTable) return _desktopBody();
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      // Shared branded error state — never a hand-rolled column.
      return EmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Couldn’t load',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _load,
      );
    }
    return _compactBody();
  }

  Widget _compactBody() {
    return RefreshIndicator(
      onRefresh: _load,
      // The gutter sits OUTSIDE the reading-width cap, so the cap narrows the
      // content further on a roomy tablet but never competes with the page
      // inset on a phone — and the keyed block still spans the window, which is
      // what makes an ancestor gutter detectable.
      child: Padding(
        key: automationRunsBodyKey,
        padding: context.workforceBodyPadding,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ListView(
              // Scroll tail only — the Filters FAB floats over this list, so the
              // last card needs room under it. Component geometry, not the page
              // gutter: the block above owns every horizontal inset now.
              padding: const EdgeInsets.only(bottom: 16),
              children: [
                if (_summary != null) _kpis(_summary!),
                const SizedBox(height: 16),
                if (_runs.isEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 24),
                    child: EmptyState(
                      title: _emptyTitle,
                      message: _emptyMessage,
                      actionLabel: _hasActiveFilters ? 'Clear filters' : null,
                      onAction: _hasActiveFilters ? _clearFilters : null,
                    ),
                  )
                else ...[
                  for (final r in _runs) _runCard(r),
                  if (_hasMore)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Center(
                        child: _loadingMore
                            ? const Padding(
                                padding: EdgeInsets.all(12),
                                child: SizedBox(
                                  width: 22,
                                  height: 22,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.4,
                                  ),
                                ),
                              )
                            : AppButton(
                                label: 'Load more',
                                icon: Icons.expand_more_rounded,
                                keepLabelOnMobile: true,
                                onPressed: _loadMore,
                              ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _desktopBody() {
    final filters = _filterSpecs;
    return RefreshIndicator(
      onRefresh: _refreshDesktop,
      child: Padding(
        key: automationRunsBodyKey,
        padding: context.workforceBodyPadding,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          children: [
            if (_summary != null)
              Padding(
                // Section gap only. The KPI strip's own horizontal inset is
                // gone: the block above owns the gutter, so the strip and the
                // table's first column now start at the same x instead of the
                // strip sitting a further 24 in.
                padding: EdgeInsets.only(bottom: context.workforceGap),
                child: _kpis(_summary!),
              )
            else if (_summaryLoading)
              const SizedBox(height: 180, child: BrandLoadingView())
            else if (_summaryError != null)
              Padding(
                padding: EdgeInsets.only(bottom: context.workforceGap),
                child: AppErrorState(
                  title: 'Automation overview unavailable',
                  message: _summaryError!,
                  // This block is one child of a ListView, so it must not be a
                  // second unbounded viewport of its own.
                  scrollable: false,
                  onRetry: _loadSummary,
                ),
              ),
            AppPagedDataTable<AutomationRun>(
              controller: _tableController,
              refreshKey: (_eventType, _outcomeState, _dateFilterValue),
              pageSize: 50,
              fetch: _fetchRunPage,
              naturalHeight: true,
              minTableWidth: 1110,
              // The table shell defaults to a 24px gutter of its own. The block
              // above now owns the page inset, so leaving that default on would
              // stand the table 24px further in than the KPI strip beside it —
              // the second-gutter trap, invisible to any `.padding` read on the
              // block. The shell's own bottom pad goes with it; the body's
              // closing pad covers the tail.
              padding: EdgeInsets.zero,
              columnFilters: {0: filters[0], 1: filters[1], 7: filters[2]},
              loadErrorMessage:
                  'Could not load automation activity. Please retry.',
              emptyBuilder: (_) => Padding(
                padding: const EdgeInsets.symmetric(vertical: 28),
                child: EmptyState(
                  embedded: true,
                  title: _emptyTitle,
                  message: _emptyMessage,
                  actionLabel: _hasActiveFilters ? 'Clear filters' : null,
                  onAction: _hasActiveFilters ? _clearFilters : null,
                ),
              ),
              columns: const [
                DataColumn(label: Text('EVENT')),
                DataColumn(label: Text('OUTCOME')),
                DataColumn(label: Text('RULES'), numeric: true),
                DataColumn(label: Text('DONE'), numeric: true),
                DataColumn(label: Text('BLOCKED'), numeric: true),
                DataColumn(label: Text('FAILED'), numeric: true),
                DataColumn(label: Text('SKIPPED'), numeric: true),
                DataColumn(label: Text('OCCURRED')),
                DataColumn(label: Text('ACTION')),
              ],
              cellsBuilder: (context, run, index) => [
                DataCell(
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 220),
                    child: Text(
                      run.eventType,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                DataCell(_outcomeChip(run)),
                DataCell(_numericCell(run.matchedRuleCount)),
                DataCell(_numericCell(run.actionsDone)),
                DataCell(_numericCell(run.actionsBlocked)),
                DataCell(_numericCell(run.actionsFailed)),
                DataCell(_numericCell(run.actionsSkipped)),
                DataCell(Text(_fmtTime(run.occurredAt))),
                DataCell(
                  IconButton(
                    tooltip: 'View run details',
                    icon: const Icon(Icons.visibility_outlined, size: 19),
                    onPressed: () => _openDrill(run),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _numericCell(int value) =>
      Align(alignment: Alignment.centerRight, child: Text('$value'));

  Widget _outcomeChip(AutomationRun run) {
    if (run.outcome == 'error' || run.actionsFailed > 0) {
      return const AppChip(
        label: 'Failed',
        variant: AppChipVariant.danger,
        icon: Icons.error_outline_rounded,
        dense: true,
      );
    }
    if (run.actionsBlocked > 0) {
      return const AppChip(
        label: 'Blocked',
        variant: AppChipVariant.warning,
        icon: Icons.block_rounded,
        dense: true,
      );
    }
    if (run.outcome == 'generation_cap') {
      return const AppChip(
        label: 'Guard stopped',
        variant: AppChipVariant.warning,
        icon: Icons.loop_rounded,
        dense: true,
      );
    }
    return const AppChip(
      label: 'Processed',
      variant: AppChipVariant.success,
      icon: Icons.check_circle_outline_rounded,
      dense: true,
    );
  }

  Widget _kpis(RunSummary s) {
    // Shared StatTile (§1.3 component-first) — no page-local KPI card.
    return StatGrid(
      children: [
        StatTile(
          label: 'Runs (24h)',
          value: '${s.total}',
          color: AppColors.primary,
          icon: Icons.bolt_rounded,
        ),
        StatTile(
          label: 'Sent / done',
          value: '${s.actionsDone}',
          color: AppColors.success,
          icon: Icons.check_circle_outline_rounded,
        ),
        StatTile(
          label: 'Blocked',
          value: '${s.actionsBlocked}',
          color: AppColors.warning,
          icon: Icons.block_rounded,
        ),
        StatTile(
          label: 'Errors',
          value: '${s.error + s.actionsFailed}',
          color: AppColors.error,
          icon: Icons.error_outline_rounded,
        ),
      ],
    );
  }

  Widget _runCard(AutomationRun r) {
    return HrmsClaySurface(
      margin: const EdgeInsets.only(bottom: 10),
      radius: AppRadius.md,
      compact: true,
      clip: Clip.antiAlias,
      child: Material(
        type: MaterialType.transparency,
        child: ListTile(
          onTap: () => _openDrill(r),
          leading: _outcomeAvatar(r),
          title: Text(
            r.eventType,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
          subtitle: Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              _subtitle(r),
              style: TextStyle(
                fontSize: 12,
                color: context.colors.textSecondary,
              ),
            ),
          ),
          trailing: Text(
            _fmtTime(r.occurredAt),
            style: TextStyle(fontSize: 11, color: context.colors.textSecondary),
          ),
        ),
      ),
    );
  }

  Widget _outcomeAvatar(AutomationRun r) {
    Color c;
    IconData i;
    if (r.outcome == 'error' || r.actionsFailed > 0) {
      c = AppColors.error;
      i = Icons.error_outline_rounded;
    } else if (r.actionsBlocked > 0) {
      c = AppColors.warning;
      i = Icons.block_rounded;
    } else if (r.outcome == 'generation_cap') {
      c = AppColors.warning;
      i = Icons.loop_rounded;
    } else {
      c = AppColors.success;
      i = Icons.check_circle_outline_rounded;
    }
    return CircleAvatar(
      radius: 18,
      backgroundColor: c.withValues(alpha: 0.12),
      child: Icon(i, size: 18, color: c),
    );
  }

  String _subtitle(AutomationRun r) {
    if (r.outcome == 'generation_cap') return 'Stopped: loop-guard cap reached';
    if (r.outcome == 'error') {
      return 'Failed: ${r.lastError ?? 'execution error'}';
    }
    final parts = <String>[
      '${r.matchedRuleCount} rule${r.matchedRuleCount == 1 ? '' : 's'}',
    ];
    if (r.actionsDone > 0) parts.add('${r.actionsDone} done');
    if (r.actionsBlocked > 0) parts.add('${r.actionsBlocked} blocked');
    if (r.actionsFailed > 0) parts.add('${r.actionsFailed} failed');
    return parts.join(' · ');
  }

  static String _two(int n) => n.toString().padLeft(2, '0');
  static const _months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  // §4.7 — dd-MMM + hh:mm AM/PM (never M/D + 24-hour in visible UI).
  String _fmtTime(DateTime? d) {
    if (d == null) return '';
    final l = d.toLocal();
    final h = l.hour % 12 == 0 ? 12 : l.hour % 12;
    final ap = l.hour < 12 ? 'AM' : 'PM';
    return '${l.day} ${_months[l.month - 1]}, $h:${_two(l.minute)} $ap';
  }

  Future<void> _openDrill(AutomationRun run) async {
    final api = context.read<AutomationRunsApi>();
    await showAppSideSheet<void>(
      context,
      child: _AutomationRunDetailSheet(run: run, api: api),
    );
  }
}

class _AutomationRunDetailSheet extends StatefulWidget {
  const _AutomationRunDetailSheet({required this.run, required this.api});

  final AutomationRun run;
  final AutomationRunsApi api;

  @override
  State<_AutomationRunDetailSheet> createState() =>
      _AutomationRunDetailSheetState();
}

class _AutomationRunDetailSheetState extends State<_AutomationRunDetailSheet> {
  late Future<List<RunActionDetail>> _actions;

  @override
  void initState() {
    super.initState();
    _actions = widget.api.actions(widget.run.eventId);
  }

  void _retry() {
    setState(() {
      _actions = widget.api.actions(widget.run.eventId);
    });
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: widget.run.eventType,
      onClose: () => Navigator.of(context).maybePop(),
      body: FutureBuilder<List<RunActionDetail>>(
        future: _actions,
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.waiting) {
            return const BrandLoadingView();
          }
          if (snapshot.hasError) {
            return AppErrorState(
              title: 'Action details unavailable',
              message:
                  'Could not load the action outcomes for this automation run.',
              onRetry: _retry,
            );
          }
          final actions = snapshot.data ?? const <RunActionDetail>[];
          if (actions.isEmpty) {
            return const EmptyState(
              embedded: true,
              title: 'No action details recorded',
              message: 'This run has no per-action outcome records.',
            );
          }
          return ListView.separated(
            key: const ValueKey('automation-run-action-list'),
            padding: const EdgeInsets.all(AppSpacing.lg),
            itemCount: actions.length,
            separatorBuilder: (_, _) => Divider(
              height: AppSpacing.lg,
              color: context.colors.softBorder,
            ),
            itemBuilder: (context, index) => _actionRow(actions[index]),
          );
        },
      ),
    );
  }

  Widget _actionRow(RunActionDetail a) {
    final (variant, icon) = switch (a.status) {
      'failed' => (AppChipVariant.danger, Icons.error_outline_rounded),
      'blocked' => (AppChipVariant.warning, Icons.block_rounded),
      'skipped' => (AppChipVariant.neutral, Icons.skip_next_rounded),
      _ => (AppChipVariant.success, Icons.check_circle_outline_rounded),
    };
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AppChip(label: a.status, variant: variant, icon: icon, dense: true),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                a.actionType,
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              if (a.lastError != null)
                Padding(
                  padding: const EdgeInsets.only(top: AppSpacing.xs),
                  child: Text(
                    a.lastError!,
                    style: TextStyle(
                      fontSize: 12,
                      color: context.colors.textSecondary,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}
