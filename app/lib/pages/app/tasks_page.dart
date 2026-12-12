import 'dart:async';

import 'package:dio/dio.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/task.dart';
import '../../services/task_api.dart';
import '../../widgets/anv_paged_table.dart';
import '../../widgets/anv_task_item.dart';
import '../../widgets/anv_window_tabs.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// "My tasks" (apptask Day-15 T3): Today, Overdue and Upcoming tabs, fed by
/// `GET /v1/tasks?assigned_to=me&due=...`. Each task can be completed/reopened
/// inline (`PATCH /v1/tasks/:id`).
/// The page body's own box, so a test can read the band gutter it was given
/// rather than its position on screen — which the desktop nav rail shifts.
const Key tasksBodyKey = ValueKey<String>('tasks-body');

class TasksPage extends StatefulWidget {
  const TasksPage({super.key});

  @override
  State<TasksPage> createState() => _TasksPageState();
}

class _TasksPageState extends State<TasksPage>
    with SingleTickerProviderStateMixin {
  static const _tabs = [
    (key: 'today', label: 'Today'),
    (key: 'overdue', label: 'Overdue'),
    (key: 'upcoming', label: 'Upcoming'),
  ];

  late final TabController _tab = TabController(
    length: _tabs.length,
    vsync: this,
  );
  final Set<String> _busy = {};
  final TextEditingController _searchController = TextEditingController();
  final Map<String, TaskLeadOption> _leadOptions = {};
  Timer? _searchDebounce;
  String _query = '';
  String? _taskType;
  String? _customerId;
  DateTimeRange? _dueRange;
  int _activeTabIndex = 0;
  int _revision = 0;

  @override
  void initState() {
    super.initState();
    _tab.addListener(_handleTabChanged);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    _tab.removeListener(_handleTabChanged);
    _tab.dispose();
    super.dispose();
  }

  void _handleTabChanged() {
    if (_tab.index == _activeTabIndex || !mounted) return;
    setState(() {
      _activeTabIndex = _tab.index;
      // A range chosen inside Overdue cannot honestly narrow Upcoming (and
      // vice versa). Reset the secondary Due funnel whenever the broad tab
      // bucket changes so the two controls never contradict each other.
      _dueRange = null;
    });
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      final next = value.trim();
      if (!mounted || next == _query) return;
      setState(() => _query = next);
    });
  }

  void _selectTaskType(String? value) {
    if (value == _taskType) return;
    setState(() => _taskType = value);
  }

  void _selectLead(String? value) {
    if (value == _customerId) return;
    setState(() => _customerId = value);
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  String get _activeTabKey => _tabs[_activeTabIndex].key;

  List<String> get _duePresetKeys => switch (_activeTabKey) {
    'overdue' => const ['last_7_days', 'last_30_days', 'this_month'],
    'upcoming' => const ['next_7_days', 'next_30_days', 'this_month'],
    _ => const ['today'],
  };

  DateTimeRange _duePresetRange(String value) {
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
      'next_7_days' => DateTimeRange(
        start: today,
        end: today.add(const Duration(days: 6)),
      ),
      'next_30_days' => DateTimeRange(
        start: today,
        end: today.add(const Duration(days: 29)),
      ),
      'this_month' =>
        _activeTabKey == 'upcoming'
            ? DateTimeRange(
                start: today,
                end: DateTime(today.year, today.month + 1, 0),
              )
            : DateTimeRange(
                start: DateTime(today.year, today.month),
                end: today,
              ),
      _ => throw ArgumentError.value(value, 'value', 'Unknown date preset'),
    };
  }

  String _duePresetLabel(String value) => switch (value) {
    'today' => 'Today',
    'last_7_days' => 'Last 7 days',
    'last_30_days' => 'Last 30 days',
    'next_7_days' => 'Next 7 days',
    'next_30_days' => 'Next 30 days',
    'this_month' => 'This month',
    _ => value,
  };

  bool _sameDateRange(DateTimeRange left, DateTimeRange right) =>
      _ymd(left.start) == _ymd(right.start) &&
      _ymd(left.end) == _ymd(right.end);

  String? get _dueFilterValue {
    final range = _dueRange;
    if (range == null) return null;
    for (final preset in _duePresetKeys) {
      if (_sameDateRange(range, _duePresetRange(preset))) return preset;
    }
    return 'selected:${_ymd(range.start)}:${_ymd(range.end)}';
  }

  Future<void> _pickDueRange() async {
    final today = _today;
    final picked = await showBrandDateRange(
      context,
      initial: _dueRange,
      firstDate: DateTime(today.year - 5),
      lastDate: DateTime(today.year + 5),
      title: 'Task due date',
    );
    if (picked == null || !mounted) return;
    if (_dueRange != null && _sameDateRange(_dueRange!, picked)) return;
    setState(() => _dueRange = picked);
  }

  void _selectDueFilter(String? value) {
    if (value == null) {
      if (_dueRange == null) return;
      setState(() => _dueRange = null);
      return;
    }
    if (value == 'choose') {
      unawaited(_pickDueRange());
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _duePresetRange(value);
    if (_dueRange != null && _sameDateRange(_dueRange!, next)) return;
    setState(() => _dueRange = next);
  }

  void _absorbLeadOptions(Iterable<TaskLeadOption> options) {
    var changed = false;
    for (final option in options) {
      final current = _leadOptions[option.id];
      if (current?.name == option.name) continue;
      _leadOptions[option.id] = option;
      changed = true;
    }
    if (changed && mounted) setState(() {});
  }

  List<FilterSpec> get _filterSpecs {
    final dueValue = _dueFilterValue;
    final dueRange = _dueRange;
    final leads = _leadOptions.values.toList(growable: false)
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return [
      FilterSpec(
        label: 'Type',
        allLabel: 'All task types',
        value: _taskType,
        icon: Icons.category_outlined,
        options: const [
          AppSearchableItem<String?>('call', 'Call'),
          AppSearchableItem<String?>('meeting', 'Meeting'),
          AppSearchableItem<String?>('whatsapp', 'WhatsApp'),
          AppSearchableItem<String?>('email', 'Email'),
          AppSearchableItem<String?>('sms', 'SMS'),
          AppSearchableItem<String?>('site_visit', 'Site visit'),
          AppSearchableItem<String?>('demo', 'Demo'),
          AppSearchableItem<String?>('other', 'Other'),
        ],
        onChanged: _selectTaskType,
      ),
      FilterSpec(
        label: 'Due',
        allLabel: 'All due dates in tab',
        value: dueValue,
        icon: Icons.date_range_rounded,
        options: [
          for (final preset in _duePresetKeys)
            AppSearchableItem<String?>(preset, _duePresetLabel(preset)),
          if (dueRange != null && dueValue?.startsWith('selected:') == true)
            AppSearchableItem<String?>(
              dueValue,
              '${formatDate(dueRange.start)} - ${formatDate(dueRange.end)}',
            ),
          const AppSearchableItem<String?>('choose', 'Choose date range...'),
        ],
        onChanged: _selectDueFilter,
      ),
      FilterSpec(
        label: 'Lead',
        allLabel: 'All leads',
        value: _customerId,
        icon: Icons.person_search_rounded,
        options: [
          for (final lead in leads)
            AppSearchableItem<String?>(lead.id, lead.name),
        ],
        onChanged: _selectLead,
      ),
    ];
  }

  bool get _hasActiveFilters =>
      _taskType != null || _dueRange != null || _customerId != null;

  bool get _hasActiveConstraints =>
      _hasActiveFilters || _query.trim().isNotEmpty;

  void _clearFilters() {
    if (!_hasActiveFilters) return;
    setState(() {
      _taskType = null;
      _dueRange = null;
      _customerId = null;
    });
  }

  void _clearSearchAndFilters() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _query = '';
      _taskType = null;
      _dueRange = null;
      _customerId = null;
    });
  }

  Future<void> _toggle(Task task) async {
    if (_busy.contains(task.id)) return;
    final next = task.isDone ? 'pending' : 'completed';
    setState(() => _busy.add(task.id));
    try {
      await context.read<TaskApi>().setStatus(task.id, next);
      if (!mounted) return;
      setState(() {
        _busy.remove(task.id);
        // All three server windows exclude completed/cancelled tasks. Refresh
        // every mounted tab so a completed task leaves immediately and no
        // destination window can retain a stale copy.
        _revision += 1;
      });
      AppSnack.success(
        context,
        next == 'completed' ? 'Task completed.' : 'Task reopened.',
        title: next == 'completed' ? 'Done' : 'Reopened',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy.remove(task.id));
      AppSnack.error(context, 'Could not update the task.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final filters = _filterSpecs;
    final bool compact =
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';
    final bool table = context.useDataTable;
    return AppShell(
      activeNav: 'tasks',
      // 65:1060's Top bar carries "My tasks" at 16/Semi Bold and its body draws
      // no title; 55:232 and 66:1181 put it in the BODY at 24/Bold. One title
      // per band, never two (`D-386`).
      title: compact ? 'My tasks' : null,
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              filters: filters,
              onClearAll: _hasActiveFilters ? _clearFilters : null,
              heroTag: 'tasks-filter-fab',
            )
          : null,
      child: Padding(
        key: tasksBodyKey,
        // Three bands, three gutters: 24/28, 24/20, 14/16 (`D-388`).
        padding: EdgeInsets.fromLTRB(
          compact
              ? AnvComponentGeometry.taskBodyPadXMobile
              : (table
                    ? AnvComponentGeometry.taskBodyPadXDesktop
                    : AnvComponentGeometry.taskBodyPadXTablet),
          compact
              ? AnvComponentGeometry.taskBodyPadYMobile
              : AnvComponentGeometry.taskBodyPadYDesktop,
          compact
              ? AnvComponentGeometry.taskBodyPadXMobile
              : (table
                    ? AnvComponentGeometry.taskBodyPadXDesktop
                    : AnvComponentGeometry.taskBodyPadXTablet),
          compact
              ? AnvComponentGeometry.taskBodyPadYMobile
              : AnvComponentGeometry.taskBodyPadYDesktop,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact) ...[
              _pageTitle(context),
              SizedBox(height: AnvComponentGeometry.taskBodyGap),
            ],
            // 288:14456 — the same 42-tall strip in every band.
            Align(
              alignment: Alignment.centerLeft,
              child: AnvWindowTabs(
                tabs: [for (final tab in _tabs) tab.label],
                selected: _tab.index,
                onSelected: (int i) => setState(() => _tab.index = i),
              ),
            ),
            SizedBox(
              height: compact
                  ? AnvComponentGeometry.taskBodyGapMobile
                  : AnvComponentGeometry.taskBodyGap,
            ),
            // Below the table band the search leaves the card and becomes its
            // own row (289:13588 / 289:14829); at 1024+ it lives in the shell's
            // control band instead.
            if (!table) ...[
              _controls(filters),
              SizedBox(
                height: compact
                    ? AnvComponentGeometry.taskBodyGapMobile
                    : AnvComponentGeometry.taskBodyGap,
              ),
            ],
            Expanded(
              child: TabBarView(
                controller: _tab,
                children: [for (final tab in _tabs) _tabBody(tab.key, filters)],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _controls(List<FilterSpec> filters) => FilterToolbar(
    searchController: _searchController,
    searchHint: 'Search tasks or leads',
    onSearchChanged: _onSearchChanged,
    filters: filters,
    onClearAll: _hasActiveFilters ? _clearFilters : null,
    externalCompactFilterTrigger: true,
  );

  /// `55:232` — "My tasks", 24/Bold. Drawn only where the frame puts it in the
  /// body; at 390 the Top bar carries it instead.
  Widget _pageTitle(BuildContext context) => Text(
    'My tasks',
    style: AnvType.headingLg.copyWith(color: context.anv.colors.textPrimary),
  );

  Widget _tabBody(String key, List<FilterSpec> filters) {
    Future<PagedResult<Task>> fetch(int page, int limit) async {
      final result = await context.read<TaskApi>().list(
        assignedTo: 'me',
        due: key,
        query: _query,
        type: _taskType,
        dueFrom: _dueRange?.start,
        dueTo: _dueRange?.end,
        customerId: _customerId,
        page: page,
        limit: limit,
      );
      if (mounted) _absorbLeadOptions(result.leadOptions);
      return PagedResult<Task>(result.items, result.total);
    }

    final refreshKey = (
      key,
      _revision,
      _query,
      _taskType,
      _dueRange?.start.millisecondsSinceEpoch,
      _dueRange?.end.millisecondsSinceEpoch,
      _customerId,
    );

    if (context.useDataTable) {
      final byLabel = {for (final filter in filters) filter.label: filter};
      return AnvPagedTable<Task>(
        fetch: fetch,
        refreshKey: refreshKey,
        pageSize: 50,
        // 288:14470's tracks. CREATED is the one column the frame declines to
        // DRAW — its own note says it "is reached by scrolling right" — so it
        // keeps its place in the table and takes DUE's width, both holding the
        // same kind of formatted date-time. That width is derived, not measured.
        minTableWidth: 1224,
        countNoun: 'task',
        countNounPlural: 'tasks',
        controlBand: _controls(filters),
        loadErrorMessage: 'Could not load tasks. Please try again.',
        emptyBuilder: (_) => _emptyState(key, embedded: true),
        columns: [
          const AnvColumn('TASK', flex: 1),
          AnvColumn('TYPE', width: 60, filter: _filterOf(byLabel['Type'])),
          AnvColumn('LEAD', width: 169, filter: _filterOf(byLabel['Lead'])),
          AnvColumn('DUE', width: 167, filter: _filterOf(byLabel['Due'])),
          const AnvColumn('CREATED', width: 167),
          const AnvColumn('STATUS', width: 91),
          const AnvColumn('ACTION', width: 55),
        ],
        cellsBuilder: (context, task, _) => _taskCells(task, key),
      );
    }

    final bool compact =
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';
    final Widget list = PagedListView<Task>(
      fetch: fetch,
      refreshKey: refreshKey,
      pageSize: 50,
      padding: EdgeInsets.zero,
      emptyBuilder: (_) => _emptyState(key),
      errorBuilder: (context, error, retry) => EmptyState(
        icon: Icons.cloud_off_rounded,
        title: 'Could not load tasks',
        message: _taskErrorMessage(error),
        actionLabel: 'Retry',
        onAction: retry,
      ),
      // 65:1064 stacks its own cards at gap 8; 66:1186 spaces bare rows 12
      // apart inside one shell, each ruled along its bottom.
      separatorHeight: compact
          ? AnvComponentGeometry.taskItemGap
          : AnvComponentGeometry.taskShellGap,
      itemBuilder: (context, task, index) =>
          _taskItem(task, key, compact: compact),
    );
    // The tablet band's card is the SHELL, not the row (66:1186).
    return compact
        ? list
        : AnvTaskShell(children: <Widget>[Flexible(child: list)]);
  }

  /// A `FilterSpec` maps onto the table's own column filter one field at a time
  /// — the two were written from the same shape. Null when the screen offers no
  /// filter for that column, which is how TASK, CREATED, STATUS and ACTION stay
  /// plain (`288:14470` draws the funnel on TYPE, LEAD and DUE only).
  AnvColumnFilter? _filterOf(FilterSpec? spec) {
    if (spec == null) return null;
    return AnvColumnFilter(
      label: spec.label,
      allLabel: spec.allLabel,
      value: spec.value,
      options: <AnvFilterOption>[
        for (final o in spec.options) AnvFilterOption(o.value, o.label),
      ],
      onChanged: spec.onChanged,
    );
  }

  Widget _taskItem(Task task, String tabKey, {required bool compact}) {
    final done = task.isDone;
    final overdue =
        !done &&
        (tabKey == 'overdue' ||
            (task.dueAt != null &&
                task.dueAt!.toLocal().isBefore(DateTime.now())));
    final meta = <String>[
      if (task.type != null) _cap(task.type!.replaceAll('_', ' ')),
      if (task.dueAt != null) formatDateTime(task.dueAt!),
      if (task.createdAt != null) 'Created ${formatDateTime(task.createdAt!)}',
    ].join(' · ');

    return AnvTaskItem(
      title: task.title,
      subtitle: task.customerName == null
          ? null
          : 'Lead: ${task.customerName}',
      meta: meta,
      done: done,
      overdue: overdue,
      busy: _busy.contains(task.id),
      onToggle: () => _toggle(task),
      boxed: compact,
      ruled: !compact,
    );
  }

  /// One widget per column, in `288:14470`'s order. `AnvPagedTable` owns the
  /// track widths and the row, so a cell is just its content.
  List<Widget> _taskCells(Task task, String tabKey) {
    final busy = _busy.contains(task.id);
    final overdue =
        !task.isDone &&
        (tabKey == 'overdue' ||
            (task.dueAt != null &&
                task.dueAt!.toLocal().isBefore(DateTime.now())));
    return [
      ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 320),
          child: Text(
            task.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      Text(
          _tableValue(
            task.type == null ? null : _cap(task.type!.replaceAll('_', ' ')),
          ),
        ),
      ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 200),
          child: Text(
            _tableValue(task.customerName),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      Text(
          task.dueAt == null ? '—' : formatDateTime(task.dueAt!),
          style: TextStyle(
            color: overdue ? AppColors.error : context.colors.textPrimary,
            fontWeight: overdue ? FontWeight.w700 : FontWeight.w500,
          ),
        ),
      Text(task.createdAt == null ? '—' : formatDateTime(task.createdAt!)),
      AppChip(
          label: task.isDone
              ? 'Completed'
              : _cap(task.status.replaceAll('_', ' ')),
          variant: task.isDone
              ? AppChipVariant.success
              : overdue
              ? AppChipVariant.danger
              : AppChipVariant.warning,
          icon: task.isDone
              ? Icons.check_circle_outline_rounded
              : overdue
              ? Icons.error_outline_rounded
              : Icons.schedule_rounded,
          dense: true,
        ),
      busy
            ? const SizedBox(
                width: 22,
                height: 22,
                child: CircularProgressIndicator(strokeWidth: 2.2),
              )
            : IconButton(
                tooltip: task.isDone ? 'Reopen task' : 'Complete task',
                icon: Icon(
                  task.isDone
                      ? Icons.replay_rounded
                      : Icons.check_circle_outline_rounded,
                  size: 20,
                ),
                onPressed: () => _toggle(task),
              ),
    ];
  }

  Widget _emptyState(String key, {bool embedded = false}) {
    if (_hasActiveConstraints) {
      return Center(
        child: EmptyState(
          title: 'No tasks match',
          message: 'Clear search and filters to see all tasks in this tab.',
          actionLabel: 'Clear search & filters',
          onAction: _clearSearchAndFilters,
          embedded: embedded,
        ),
      );
    }
    final message = switch (key) {
      'today' => 'Nothing due today.',
      'overdue' => 'No overdue tasks — you\'re on top of it.',
      _ => 'No upcoming tasks scheduled.',
    };
    return Center(
      child: EmptyState(title: message, embedded: embedded),
    );
  }

  String _taskErrorMessage(Object error) {
    if (error is DioException &&
        (error.type == DioExceptionType.connectionError ||
            error.type == DioExceptionType.connectionTimeout)) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load tasks. Please try again.';
  }

  static String _tableValue(String? value) {
    final text = value?.trim() ?? '';
    return text.isEmpty ? '—' : text;
  }

  static String _cap(String value) =>
      value.isEmpty ? value : value[0].toUpperCase() + value.substring(1);

  static String _ymd(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';
}
