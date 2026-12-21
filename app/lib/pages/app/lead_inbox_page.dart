import 'dart:async';

import 'package:dio/dio.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';
import 'package:showcaseview/showcaseview.dart';

import 'package:flutter_svg/flutter_svg.dart';

import '../../core/auto_refresh.dart';
import '../../core/inbox_tour.dart';
import '../../core/lead_source.dart';
import '../../core/responsive.dart';
import '../../core/theme.dart';
import '../../models/customer.dart';
import '../../services/customer_api.dart';
import '../../state/app_state.dart';
import '../../widgets/anv_lead_card.dart';
import '../../widgets/anv_paged_table.dart';
import '../../widgets/anv_window_tabs.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_search_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/lead_stage_move.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/lead_assign_sheet.dart';
import '../../widgets/lead_distribute_sheet.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stage_chip.dart';
import 'app_shell.dart';
import 'sheets.dart';

/// The Lead Inbox (apptask Day-12) — every lead in the workspace, with search,
/// stage filters, infinite scroll and pull-to-refresh. Data comes from
/// `GET /v1/customers` (RLS-scoped to the signed-in tenant + role).
/// The page body's own box, so a test can read the band gutter it was given
/// rather than its position on screen — which the desktop nav rail shifts.
const Key leadInboxBodyKey = ValueKey<String>('lead-inbox-body');

class LeadInboxPage extends StatefulWidget {
  const LeadInboxPage({
    super.key,
    this.initialCallState,
    this.initialAssignedTo,
  });

  /// `never_called` | `not_connected` (21-Dec-2026): open the inbox on the leads behind a CRM
  /// dashboard's "not connected" numbers — every stage, optionally one person's ([initialAssignedTo]).
  final String? initialCallState;
  final String? initialAssignedTo;

  @override
  State<LeadInboxPage> createState() => _LeadInboxPageState();
}

class _LeadInboxPageState extends State<LeadInboxPage>
    with
        WidgetsBindingObserver,
        AutoRefreshMixin,
        SingleTickerProviderStateMixin {
  static const _limit = 50;

  // ── Stage tabs (27-Aug-2026, owner request) ──────────────────────────────
  // The book used to arrive as one undifferentiated list, so a lead nobody had touched sat between
  // one being worked and one already lost. These are the SAME five lifecycle stages the Pipeline
  // board uses — deliberately the same vocabulary, so a lead reads identically on both screens —
  // plus an All tab so nothing that was visible before is now unreachable.
  //
  // The tabs now OWN stage selection: the Stage column funnel and the FilterFab stage entry are
  // gone, because one filter must not exist in two places.
  static const _stageTabs = [
    (key: null, label: 'All'),
    (key: 'lead', label: 'Lead'),
    (key: 'opportunity', label: 'Opportunity'),
    (key: 'customer', label: 'Customer'),
    (key: 'won', label: 'Won'),
    (key: 'lost', label: 'Lost'),
  ];
  // Opens on Lead, not on All: the whole point of the request is that untouched leads are the first
  // thing a salesperson sees. All stays one tap away.
  static const _defaultStageTab = 1;

  late final TabController _stageTab = TabController(
    length: _stageTabs.length,
    vsync: this,
    initialIndex: _opensOnCallState ? 0 : _defaultStageTab,
  );
  Map<String, int> _stageCounts = const {};
  int _stageCountsSeq = 0;

  // First-run coach-mark tour (Day-43 T4). Gated on a per-USER SharedPreferences
  // flag (see [InboxTour]) — deliberately NOT the per-tenant `tour_completed`,
  // which the Day-40 wizard already sets TRUE before anyone reaches the inbox.
  static const _tourScope = 'anvatrix.inbox_tour';
  final GlobalKey _kSearch = GlobalKey();
  final GlobalKey _kFilters = GlobalKey();
  final GlobalKey _kAddLead = GlobalKey();
  late final ShowcaseView _tour;
  bool _tourRegistered = false;
  bool _tourChecked = false;
  String? _tourUserId;
  Timer? _tourTimer; // cancellable start delay — see _maybeStartTour/dispose

  final _scroll = ScrollController();
  final _tableController = PagedListController();
  final _searchController = TextEditingController();
  Timer? _debounce;

  final List<Customer> _items = [];
  bool _loading = true;
  bool _refreshing = false;
  bool _loadingMore = false;
  bool _loadMoreFailed =
      false; // a page-2+ load failed → bottom retry, keep the list
  String? _error;
  String? _inlineError;
  int _total = 0;
  int _page = 1;
  String? _stage = _stageTabs[_defaultStageTab].key; // null = the All tab
  String? _city;
  String? _source;
  String? _assignedTo;

  /// `never_called` | `not_connected` — set only by a link from a CRM dashboard; cleared with the
  /// banner's ✕ or "Clear filters".
  String? _callState;
  bool get _opensOnCallState =>
      widget.initialCallState == 'never_called' ||
      widget.initialCallState == 'not_connected';
  DateTimeRange? _createdRange;
  // Per-column identity funnels (desktop table headers; contains-match,
  // applied server-side). Compact widths cover the same fields via search.
  String? _fName;
  String? _fPhone;
  String? _fEmail;
  LeadInboxFilterOptions _filterOptions = const LeadInboxFilterOptions();
  int _filterOptionsRequestSeq = 0;
  // Leads always list newest-first; data tables expose no user-facing sort.
  static const String _sort = 'recent';
  String _search = '';
  bool _didInitialFetch = false;
  int _requestSeq = 0;

  // ── Choosing leads to hand over (20-Dec-2026, owner request) ─────────────
  // Admin tier only. "Select" turns every row / card into a tick box; the ticked leads are then
  // given to whichever CRM users the owner names (lead_assign_sheet.dart). Ticks survive paging,
  // tab changes and filters on purpose — "Riya's leads, then two from the Won tab" is one batch.
  bool _selecting = false;
  final Set<String> _selectedIds = {};
  // The rows the desktop table is showing right now, so "Select all shown" has something to tick.
  List<Customer> _tablePage = const [];

  bool get _canAssignLeads => const {
    'super_admin',
    'admin',
  }.contains(context.read<AppState>().currentUser?.role ?? '');

  void _toggleSelecting() => setState(() {
    _selecting = !_selecting;
    if (!_selecting) _selectedIds.clear();
  });

  void _toggleSelected(String id) => setState(() {
    if (!_selectedIds.remove(id)) _selectedIds.add(id);
  });

  List<Customer> get _shownLeads => context.useDataTable ? _tablePage : _items;

  void _selectAllShown() => setState(() {
    _selectedIds.addAll(_shownLeads.map((c) => c.id));
  });

  Future<void> _assignSelected() async {
    if (_selectedIds.isEmpty) return;
    final changed = await showLeadAssignSheet(
      context,
      customerIds: _selectedIds.toList(),
    );
    if (!mounted || !changed) return;
    setState(() {
      _selecting = false;
      _selectedIds.clear();
    });
    await _fetch(reset: true, silent: true);
    await _loadFilterOptions();
    await _loadStageCounts();
    _tableController.refresh();
  }

  @override
  void initState() {
    super.initState();
    if (_opensOnCallState) {
      // These leads sit in Lead AND Opportunity (a first call moves a lead on), so show All.
      _callState = widget.initialCallState;
      _stage = null;
      _assignedTo = widget.initialAssignedTo;
    }
    _scroll.addListener(_onScroll);
    _stageTab.addListener(_onStageTabChanged);
    startAutoRefresh(); // live updates: a new inbound lead shows up without a manual refresh
  }

  @override
  String? get realtimeResource => 'customers'; // instant push on new/edited lead
  @override
  Future<void> onAutoRefresh() async {
    // Don't disrupt an in-progress load / pagination / pull-to-refresh.
    if (_loading || _refreshing || _loadingMore) return;
    await _fetch(reset: true, silent: true);
    await _loadFilterOptions();
    await _loadStageCounts();
    _tableController.refresh();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Registered here, NOT in initState: the Skip action's text colour reads the
    // theme via context.colors, and Theme.of is illegal before initState completes.
    if (!_tourRegistered) {
      _tourRegistered = true;
      _tour = ShowcaseView.register(
        scope: _tourScope,
        disableBarrierInteraction:
            true, // force Skip/Next — no stray-tap dismiss
        disableMovingAnimation: true,
        globalTooltipActionConfig: const TooltipActionConfig(
          position: TooltipActionPosition.inside,
          alignment: MainAxisAlignment.spaceBetween,
          gapBetweenContentAndAction: 12,
        ),
        globalTooltipActions: [_skipAction(), _nextAction('Next')],
        onFinish: _completeTour,
        onDismiss: (_) => _completeTour(),
      );
    }
    if (!_didInitialFetch) {
      _didInitialFetch = true;
      _fetch(reset: true);
      _loadFilterOptions();
      _loadStageCounts();
    }
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _tourTimer?.cancel();
    if (_tourRegistered) _tour.unregister();
    _debounce?.cancel();
    _stageTab.removeListener(_onStageTabChanged);
    _stageTab.dispose();
    _scroll.dispose();
    _searchController.dispose();
    super.dispose();
  }

  bool get _hasMore => _items.length < _total;
  bool get _hasActiveFilters =>
      // NOTE: the stage tab is deliberately NOT counted. It is a view the page always has one of,
      // not something the user applied - counting it made an untouched workspace show
      // "No matching leads / Clear filters" on first run.
      _search.trim().isNotEmpty ||
      _city != null ||
      _source != null ||
      _assignedTo != null ||
      _callState != null ||
      _createdRange != null ||
      _fName != null ||
      _fPhone != null ||
      _fEmail != null;

  FilterSpec get _cityFilter => FilterSpec(
    label: 'City',
    allLabel: 'All cities',
    value: _city,
    icon: Icons.location_city_outlined,
    options: [
      for (final option in _filterOptions.cities)
        AppSearchableItem<String?>(option.value, option.label),
    ],
    onChanged: _setCity,
  );

  FilterSpec get _sourceFilter => FilterSpec(
    label: 'Source',
    allLabel: 'All sources',
    value: _source,
    icon: Icons.campaign_outlined,
    options: [
      for (final option in _filterOptions.sources)
        AppSearchableItem<String?>(option.value, leadSourceLabel(option.value)),
    ],
    onChanged: _setSource,
  );

  FilterSpec get _assignedFilter => FilterSpec(
    label: 'Assigned to',
    allLabel: 'All assignees',
    value: _assignedTo,
    icon: Icons.person_outline_rounded,
    options: [
      if (_filterOptions.hasUnassigned)
        const AppSearchableItem<String?>('unassigned', 'Unassigned'),
      for (final option in _filterOptions.assignees)
        AppSearchableItem<String?>(option.value, option.label),
    ],
    onChanged: _setAssignedTo,
  );

  FilterSpec get _createdFilter {
    final value = _createdFilterValue;
    final range = _createdRange;
    return FilterSpec(
      label: 'Created',
      allLabel: 'Any date',
      value: value,
      icon: Icons.date_range_rounded,
      options: [
        const AppSearchableItem<String?>('today', 'Today'),
        const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
        const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
        const AppSearchableItem<String?>('this_month', 'This month'),
        if (range != null && value?.startsWith('selected:') == true)
          AppSearchableItem<String?>(
            value,
            '${_shortDate(range.start)} - ${_shortDate(range.end)}',
          ),
        const AppSearchableItem<String?>('choose', 'Choose date range...'),
      ],
      onChanged: _setCreatedFilter,
    );
  }

  /// Look a filter up by its label instead of its position in the list.
  ///
  /// Positional access is what broke when the Stage funnel was removed: every later index shifted
  /// by one and the final lookup went out of range. Throwing a named error here would still be a
  /// crash, so a genuinely missing filter is impossible by construction — `_tableFilterControls`
  /// is the single source both this and the FilterFab read.
  FilterSpec _filterNamed(List<FilterSpec> filters, String label) =>
      filters.firstWhere((f) => f.label == label);

  /// The meaningful table filters in their atomic column order. Compact mode
  /// reuses this exact list in the shared FilterFab sheet.
  List<FilterSpec> get _tableFilterControls => [
    _cityFilter,
    _sourceFilter,
    _assignedFilter,
    _createdFilter,
  ];

  Future<void> _fetch({bool reset = false, bool silent = false}) async {
    final requestId = ++_requestSeq;
    if (reset) {
      // A SILENT refresh (the AutoRefreshMixin poll) shows no loader/refresh banner — it just slips
      // the latest page-1 in when it lands; the success branch below replaces the list either way.
      if (!silent) {
        final fullLoader = _items.isEmpty;
        setState(() {
          _loading = fullLoader;
          _refreshing = !fullLoader;
          _error = null;
          _inlineError = null;
          _loadMoreFailed = false;
        });
      }
    } else {
      if (_loadingMore || !_hasMore) return;
      setState(() => _loadingMore = true);
    }

    final nextPage = reset ? 1 : _page + 1;
    try {
      final api = context.read<CustomerApi>();
      final res = await api.listInbox(
        stage: _stage,
        assignedTo: _assignedTo,
        search: _search,
        city: _city,
        createdFrom: _createdRange?.start,
        createdTo: _createdRange?.end,
        source: _source,
        name: _fName,
        phone: _fPhone,
        email: _fEmail,
        callState: _callState,
        sort: _sort,
        page: nextPage,
        limit: _limit,
      );
      if (!mounted || requestId != _requestSeq) return;
      setState(() {
        if (reset) {
          _items
            ..clear()
            ..addAll(res.items);
        } else {
          _items.addAll(res.items);
        }
        _page = res.page;
        _total = res.total;
        _loading = false;
        _refreshing = false;
        _loadingMore = false;
        _loadMoreFailed = false;
        _inlineError = null;
      });
      // Ride the first SUCCESSFUL reset-fetch (never the error branch):
      // _tourChecked stays false on an error, so an initial network failure
      // simply DEFERS the tour to the first good load — it is never lost.
      if (reset) _maybeStartTour();
    } on DioException catch (e) {
      if (!mounted || requestId != _requestSeq) return;
      if (silent) {
        return; // a silent refresh that fails keeps the current list, quietly
      }
      final msg = _errMsg(e);
      setState(() {
        _loading = false;
        _refreshing = false;
        _loadingMore = false;
        // A page-2+ failure must NOT replace the populated list with the full error
        // screen — keep the list + surface a bottom "retry". Only a RESET (first load)
        // failure shows the full-screen error.
        if (reset) {
          if (_items.isEmpty) {
            _error = msg;
          } else {
            _inlineError = msg;
          }
        } else {
          _loadMoreFailed = true;
        }
      });
    } catch (_) {
      if (!mounted || requestId != _requestSeq) return;
      if (silent) {
        return; // a silent refresh that fails keeps the current list, quietly
      }
      setState(() {
        _loading = false;
        _refreshing = false;
        _loadingMore = false;
        if (reset) {
          if (_items.isEmpty) {
            _error = 'Could not load leads. Please try again.';
          } else {
            _inlineError = 'Could not refresh leads. Please try again.';
          }
        } else {
          _loadMoreFailed = true;
        }
      });
    }
  }

  Future<PagedResult<Customer>> _fetchTable(int page, int limit) async {
    final result = await context.read<CustomerApi>().listInbox(
      stage: _stage,
      assignedTo: _assignedTo,
      search: _search,
      city: _city,
      createdFrom: _createdRange?.start,
      createdTo: _createdRange?.end,
      source: _source,
      name: _fName,
      phone: _fPhone,
      email: _fEmail,
      callState: _callState,
      sort: _sort,
      page: page,
      limit: limit,
    );
    _tablePage = result.items;
    return PagedResult(result.items, result.total);
  }

  Future<void> _loadFilterOptions() async {
    final requestId = ++_filterOptionsRequestSeq;
    try {
      final options = await context
          .read<CustomerApi>()
          .fetchLeadInboxFilterOptions();
      if (!mounted || requestId != _filterOptionsRequestSeq) return;
      setState(() => _filterOptions = options);
    } catch (_) {
      // The list remains fully usable when this secondary catalog request fails.
      // Keep the last successful options rather than blanking or mislabelling it.
    }
  }

  String _errMsg(DioException e) {
    if (e.response?.statusCode == 429) {
      return 'Too many requests right now. Please wait a moment and try again.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load leads. Please try again.';
  }

  void _onScroll() {
    if (_loading || _loadingMore || _loadMoreFailed || !_hasMore) return;
    if (_scroll.position.pixels >= _scroll.position.maxScrollExtent - 400) {
      _fetch();
    }
  }

  void _onSearchChanged(String v) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted || _search == v) return;
      setState(() => _search = v);
      _reloadCompactData();
    });
  }

  void _reloadCompactData() {
    if (!context.useDataTable) _fetch(reset: true);
  }

  /// The tab bar is the stage selector. Both layouts refetch: the desktop table keys its
  /// `refreshKey` off `_stage`, and the compact list reloads explicitly.
  void _onStageTabChanged() {
    // Wait for the swipe/animation to settle so one gesture cannot fire two fetches.
    if (_stageTab.indexIsChanging) return;
    final next = _stageTabs[_stageTab.index].key;
    if (_stage == next) return;
    setState(() => _stage = next);
    _reloadCompactData();
  }

  /// Counts for the tab pills. Fetched with every narrowing filter EXCEPT stage, so each number
  /// answers "how many rows would this tab show right now" rather than "how many exist".
  /// A failure leaves the previous numbers alone and simply stops showing new ones — a wrong count
  /// on a tab is worse than no count, and this must never turn into a page-level error.
  Future<void> _loadStageCounts() async {
    final seq = ++_stageCountsSeq;
    try {
      final counts = await context.read<CustomerApi>().leadStageCounts(
        assignedTo: _assignedTo,
        search: _search.trim().isEmpty ? null : _search.trim(),
        city: _city,
        createdFrom: _createdRange?.start,
        createdTo: _createdRange?.end,
        source: _source,
        name: _fName,
        phone: _fPhone,
        email: _fEmail,
        callState: _callState,
      );
      if (!mounted || seq != _stageCountsSeq) return;
      setState(() => _stageCounts = counts);
    } catch (_) {
      // Deliberately silent: the tabs still work, they just carry no numbers this round.
    }
  }

  /// The All tab's number is the sum of the buckets, so it can never disagree with them.
  int? _countFor(String? stageKey) {
    if (_stageCounts.isEmpty) return null;
    if (stageKey == null) {
      return _stageCounts.values.fold<int>(0, (sum, n) => sum + n);
    }
    return _stageCounts[stageKey] ?? 0;
  }

  void _setCity(String? value) {
    if (_city == value) return;
    setState(() => _city = value);
    _reloadCompactData();
  }

  void _setSource(String? value) {
    if (_source == value) return;
    setState(() => _source = value);
    _reloadCompactData();
  }

  void _setAssignedTo(String? value) {
    if (_assignedTo == value) return;
    setState(() => _assignedTo = value);
    _reloadCompactData();
  }

  DateTime get _today {
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  DateTimeRange _createdPresetRange(String value) {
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
      ymdString(left.start) == ymdString(right.start) &&
      ymdString(left.end) == ymdString(right.end);

  String? get _createdFilterValue {
    final range = _createdRange;
    if (range == null) return null;
    for (final preset in const [
      'today',
      'last_7_days',
      'last_30_days',
      'this_month',
    ]) {
      if (_sameDateRange(range, _createdPresetRange(preset))) return preset;
    }
    return 'selected:${ymdString(range.start)}:${ymdString(range.end)}';
  }

  void _setCreatedFilter(String? value) {
    if (value == null) {
      if (_createdRange == null) return;
      setState(() => _createdRange = null);
      _reloadCompactData();
      return;
    }
    if (value == 'choose') {
      _pickCreatedRange();
      return;
    }
    if (value.startsWith('selected:')) return;
    final next = _createdPresetRange(value);
    if (_createdRange != null && _sameDateRange(_createdRange!, next)) return;
    setState(() => _createdRange = next);
    _reloadCompactData();
  }

  Future<void> _pickCreatedRange() async {
    final picked = await showBrandDateRange(
      context,
      initial: _createdRange,
      firstDate: DateTime(2000),
      lastDate: _today,
      title: 'Lead created date range',
    );
    if (picked == null || !mounted) return;
    if (_createdRange != null && _sameDateRange(_createdRange!, picked)) return;
    setState(() => _createdRange = picked);
    _reloadCompactData();
  }

  void _clearFilters() {
    _debounce?.cancel();
    _searchController.clear();
    setState(() {
      _search = '';
      _city = null;
      _source = null;
      _assignedTo = null;
      _callState = null;
      _createdRange = null;
      _fName = null;
      _fPhone = null;
      _fEmail = null;
    });
    _reloadCompactData();
  }

  /// Says which slice a CRM-dashboard link opened, with a way out of it.
  Widget _callStateBanner() {
    final never = _callState == 'never_called';
    return Align(
      alignment: Alignment.centerLeft,
      child: AppChip(
        key: const ValueKey('lead-call-state-chip'),
        label: never
            ? 'Never called — open leads with no outgoing call'
            : 'Called, not picked — open leads nobody answered',
        icon: never ? Icons.phone_disabled_rounded : Icons.phone_missed_rounded,
        deleteTooltip: 'Show all leads',
        onDeleted: () {
          setState(() => _callState = null);
          _reloadCompactData();
          _loadStageCounts();
        },
      ),
    );
  }

  Future<void> _openAddLead() async {
    final created = await openAddLeadSheet(context);
    if (created == true && mounted) {
      _fetch(reset: true);
      _loadFilterOptions();
      _loadStageCounts();
      _tableController.refresh();
    }
  }

  Future<void> _openImport() async {
    // Push (not go) so the back arrow returns here. Refresh on return — a future
    // import run will have created leads by then (today the wizard is a no-op here).
    await context.push('/app/import');
    if (mounted) {
      _fetch(reset: true);
      _loadFilterOptions();
      _loadStageCounts();
      _tableController.refresh();
    }
  }

  Future<void> _openHistory() async {
    // Opens as a right side-sheet (like Add lead). Refresh on close — an Undo /
    // "Delete + leads" inside removes leads, so the inbox must re-fetch.
    await openImportHistorySheet(context);
    if (mounted) {
      _fetch(reset: true);
      _loadFilterOptions();
      _loadStageCounts();
      _tableController.refresh();
    }
  }

  Future<void> _openLead(String id) async {
    // Refresh the instant an edit/task succeeds (onChanged) — robust to closing
    // the sheet via scrim / back / ESC, which drop the popped value. The
    // changed==true on close is a belt-and-suspenders fallback. Both guard
    // against snapping the inbox back to page 1 on a plain view+close.
    var refreshed = false;
    void refresh() {
      if (!mounted || refreshed) return;
      refreshed = true;
      _fetch(reset: true);
      _loadFilterOptions();
      _loadStageCounts();
      _tableController.refresh();
    }

    final changed = await openCustomerSheet(context, id, onChanged: refresh);
    if (changed == true) refresh();
  }

  void _openConversation(Customer c) {
    if (c.phone == null || c.phone!.trim().isEmpty) return;
    final name = Uri.encodeComponent(c.name.isEmpty ? 'Conversation' : c.name);
    context.push('/app/leads/${c.id}/conversation?name=$name');
  }

  // ── first-run coach-mark tour (Day-43 T4) ──────────────────────────────────
  /// Fire the one-time tour after the first load — ONCE, and only for a real
  /// signed-in user who hasn't seen it. In widget tests AppState is
  /// unauthenticated (`currentUser == null`), so this returns early and the
  /// tour never mounts an overlay (no timers, no surprises).
  Future<void> _maybeStartTour() async {
    if (_tourChecked || !mounted) return;
    _tourChecked = true;
    final userId = context.read<AppState>().currentUser?.id;
    if (userId == null || userId.isEmpty) return;
    _tourUserId = userId;
    if (await InboxTour.isDone(userId) || !mounted) return;
    // Defer to the next frame so the targets are laid out, then a short settle
    // delay before the spotlight appears. We use our OWN cancellable Timer
    // (cancelled in dispose) rather than startShowCase's `delay:` — the
    // library's internal Future.delayed is neither guarded nor cancellable, so
    // leaving the page within the delay would fire it against an unregistered
    // scope and throw an unhandled exception.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tourTimer = Timer(const Duration(milliseconds: 350), () {
        if (!mounted) return;
        _tour.startShowCase([_kSearch, _kFilters, _kAddLead]);
      });
    });
  }

  /// Persist "seen" on finish OR skip, so the tour never nags this user again.
  void _completeTour() {
    final uid = _tourUserId;
    if (uid != null) InboxTour.markDone(uid);
  }

  /// The tour's Skip button (transparent, secondary text).
  TooltipActionButton _skipAction() => TooltipActionButton(
    type: TooltipDefaultActionType.skip,
    name: 'Skip',
    backgroundColor: Colors.transparent,
    textStyle: TextStyle(
      color: context.colors.textSecondary,
      fontWeight: FontWeight.w600,
    ),
  );

  /// The tour's primary advance button — relabelled per step ('Next' / 'Done').
  /// A `next` tap past the final step finishes the tour (fires onFinish).
  TooltipActionButton _nextAction(String name) => TooltipActionButton(
    type: TooltipDefaultActionType.next,
    name: name,
    backgroundColor: AppColors.primary,
    textStyle: const TextStyle(
      color: Colors.white,
      fontWeight: FontWeight.w700,
    ),
  );

  /// A brand-styled [Showcase] spotlight wrapper. Transparent in layout (its
  /// build returns [child] as-is), so it never shifts the page — the highlight
  /// only appears while the tour is running. Pass [tooltipActions] to override
  /// the global Skip/Next buttons (used to relabel 'Next'→'Done' on the last).
  Showcase _coach({
    required GlobalKey key,
    required String title,
    required String description,
    required Widget child,
    List<TooltipActionButton>? tooltipActions,
  }) {
    return Showcase(
      key: key,
      scope: _tourScope,
      title: title,
      description: description,
      targetPadding: const EdgeInsets.all(8),
      targetBorderRadius: BorderRadius.circular(AppRadius.md),
      tooltipBorderRadius: BorderRadius.circular(AppRadius.lg),
      tooltipBackgroundColor: context.colors.surface,
      titleTextStyle: TextStyle(
        color: context.colors.textPrimary,
        fontWeight: FontWeight.w800,
        fontSize: 15,
      ),
      descTextStyle: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 13,
        height: 1.4,
      ),
      tooltipActions: tooltipActions,
      disableMovingAnimation: true,
      child: child,
    );
  }

  /// The body's own left/right gutter, one value per band.
  ///
  /// `51:69` is `pad 28/24`, `63:2573` is `20/24` and `63:541` is `16` with
  /// `14` on top and `10` below — and in all three the page header, the stage
  /// tabs and the list/table shell all start at that same inset. The screen
  /// used to take the app-wide `pageHeaderPadding` (24/16) for its header and
  /// give the table nothing, so the header and the rows under it did not line
  /// up on any band (`D-389`).
  double get _gutterX {
    switch (anvBandFor(MediaQuery.sizeOf(context).width).name) {
      case 'mobile':
        return AnvComponentGeometry.leadBodyPadXMobile;
      case 'tablet':
        return AnvComponentGeometry.leadBodyPadXTablet;
      default:
        return AnvComponentGeometry.leadBodyPadXDesktop;
    }
  }

  bool get _mobileBand =>
      anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';

  /// The gap BETWEEN the body's sections — header, search, tabs, list. Not the
  /// gap between two cards: `300:13939` and `302:2333` are both named
  /// "ListView.separated · 12px gaps", so the card separator is 12 on both
  /// compact bands and stays `AppSpacing.md`.
  double get _bodyGap => _mobileBand
      ? AnvComponentGeometry.leadBodyGapMobile
      : AnvComponentGeometry.leadBodyGap;

  double get _padTop => _mobileBand
      ? AnvComponentGeometry.leadBodyPadTopMobile
      : AnvComponentGeometry.leadBodyPadYDesktop;

  double get _padBottom => _mobileBand
      ? AnvComponentGeometry.leadBodyPadBottomMobile
      : AnvComponentGeometry.leadBodyPadYDesktop;

  @override
  Widget build(BuildContext context) {
    final tableMode = context.useDataTable;
    return AppShell(
      activeNav: 'leads',
      floatingActionButton: context.useCompactDataFilters
          ? _coach(
              key: _kFilters,
              title: 'Filter leads',
              description:
                  'Narrow leads by city, stage, source, assignee or created date.',
              child: FilterFab(
                filters: _tableFilterControls,
                heroTag: 'lead-inbox-filters',
              ),
            )
          : null,
      child: Column(
        key: leadInboxBodyKey,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(tableMode: tableMode),
          // The table shell is `51:79`, a child of the body at dx=28 — it is
          // inset by the gutter exactly like the header above it, not flush to
          // the window edge. The compact list carries its own copy of the
          // gutter instead, on the ListView, so the cards scroll to the edge.
          Expanded(
            child: tableMode
                ? Padding(
                    padding: EdgeInsets.fromLTRB(
                      _gutterX,
                      0,
                      _gutterX,
                      _padBottom,
                    ),
                    child: _desktopTable(),
                  )
                : _body(),
          ),
        ],
      ),
    );
  }

  // ── header ───────────────────────────────────────────────────────────────
  Widget _header({required bool tableMode}) {
    return Padding(
      padding: EdgeInsets.fromLTRB(_gutterX, _padTop, _gutterX, _bodyGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          PageHeaderRow(
            title: Row(
              children: [
                Text(
                  'Leads',
                  style: TextStyle(
                    fontSize: context.pageTitleSize,
                    fontWeight: FontWeight.w800,
                    color: context.colors.textPrimary,
                  ),
                ),
                // The count is drawn ONCE per band. At 1024+ the table's own
                // footer carries it (`51:140`), so the header pill would be a
                // second copy — the duplication `D-385` ruled out. Below that
                // band there is no footer at all (`300:13550`: "No shell,
                // control band or pagination at this width"), and the frames put
                // the count here: tablet `63:2574` beside the title, mobile in
                // the Top bar.
                if (!_loading &&
                    _error == null &&
                    !context.useDataTable &&
                    context.screenWidth >= 360) ...[
                  const SizedBox(width: AppSpacing.md),
                  _countPill(),
                ],
              ],
            ),
            actions: [
              // Admin tier only: re-owning other people's leads is not an agent's job.
              if (const {
                'super_admin',
                'admin',
              }.contains(context.watch<AppState>().currentUser?.role ?? ''))
                AppButton(
                  key: const ValueKey('leads-select'),
                  label: _selecting ? 'Cancel' : 'Select',
                  icon: _selecting
                      ? Icons.close_rounded
                      : Icons.checklist_rounded,
                  variant: AppButtonVariant.secondary,
                  forceIconOnly: context.isCompact,
                  onPressed: _toggleSelecting,
                ),
              if (const {
                'super_admin',
                'admin',
              }.contains(context.watch<AppState>().currentUser?.role ?? ''))
                AppButton(
                  key: const ValueKey('leads-distribute'),
                  label: 'Distribute',
                  icon: Icons.groups_2_outlined,
                  variant: AppButtonVariant.secondary,
                  forceIconOnly: context.isCompact,
                  onPressed: _openDistribute,
                ),
              AppButton(
                label: 'History',
                icon: Icons.history_rounded,
                variant: AppButtonVariant.secondary,
                forceIconOnly: context.isCompact,
                onPressed: _openHistory,
              ),
              AppButton(
                label: 'Import',
                icon: Icons.upload_file_outlined,
                variant: AppButtonVariant.secondary,
                forceIconOnly: context.isCompact,
                onPressed: _openImport,
              ),
              _coach(
                key: _kAddLead,
                title: 'Add a new lead',
                description:
                    'Add a new lead to your workspace. Fill in the required details and save — we de-duplicate by phone, so re-adding the same number merges into the existing lead.',
                tooltipActions: [_skipAction(), _nextAction('Done')],
                child: AppButton(
                  label: 'Add lead',
                  icon: Icons.add,
                  forceIconOnly: context.isCompact,
                  onPressed: _openAddLead,
                ),
              ),
            ],
          ),
          if (context.showHeaderSubtitle) ...[
            const SizedBox(height: 2),
            Text(
              'Every lead in your workspace.',
              style: TextStyle(color: context.colors.textSecondary),
            ),
          ],
          if (!tableMode) ...[SizedBox(height: _bodyGap), _searchField()],
          // The stage tabs sit directly under the header on BOTH layouts, above the table's own
          // control band, so "which slice am I looking at" is answered before any row is read.
          SizedBox(height: _bodyGap),
          // `280:1937` — the same 42-tall strip Tasks uses, with a count
          // badge on every tab (`D-389`). It scrolls: mobile `288:15465` says
          // so in as many words — "The stage bar scrolls horizontally".
          Align(
            alignment: Alignment.centerLeft,
            child: AnvWindowTabs(
              key: const ValueKey('lead-stage-tabs'),
              tabs: [for (final tab in _stageTabs) tab.label],
              counts: _stageCounts.isEmpty
                  ? null
                  : [for (final tab in _stageTabs) _countFor(tab.key)],
              selected: _stageTab.index,
              onSelected: (int i) => setState(() => _stageTab.index = i),
            ),
          ),
          if (_callState != null) ...[
            SizedBox(height: _bodyGap),
            _callStateBanner(),
          ],
          if (_selecting && _canAssignLeads) ...[
            SizedBox(height: _bodyGap),
            _selectionBar(),
          ],
        ],
      ),
    );
  }

  /// The strip that appears while leads are being chosen: how many are ticked, and what to do
  /// with them. Figma draws this as the `Bulk selection bar` (`155:199`).
  Widget _selectionBar() {
    final colors = context.colors;
    final n = _selectedIds.length;
    return Container(
      key: const ValueKey('leads-selection-bar'),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Wrap(
        spacing: AppSpacing.md,
        runSpacing: AppSpacing.sm,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            n == 0
                ? 'Tick the leads you want to give to someone'
                : '$n ${n == 1 ? 'lead' : 'leads'} selected',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 13.5,
            ),
          ),
          AppButton(
            key: const ValueKey('leads-select-all-shown'),
            label: 'Select all shown',
            icon: Icons.done_all_rounded,
            variant: AppButtonVariant.tertiary,
            keepLabelOnMobile: true,
            onPressed: _shownLeads.isEmpty ? null : _selectAllShown,
          ),
          if (n > 0)
            AppButton(
              key: const ValueKey('leads-select-clear'),
              label: 'Clear',
              icon: Icons.remove_done_rounded,
              variant: AppButtonVariant.tertiary,
              keepLabelOnMobile: true,
              onPressed: () => setState(_selectedIds.clear),
            ),
          AppButton(
            key: const ValueKey('leads-assign-selected'),
            label: 'Assign to…',
            icon: Icons.how_to_reg_outlined,
            keepLabelOnMobile: true,
            onPressed: n == 0 ? null : _assignSelected,
          ),
        ],
      ),
    );
  }

  /// Move ONE lead to another stage from its row.
  ///
  /// Uses the shared `moveLeadStage` the Pipeline board's rules live in, so the reason prompt on a
  /// backward / to-or-from-Lost move, the wording of the toast, and the failure message are the
  /// same on both screens rather than re-derived here.
  ///
  /// After a successful move the lead usually belongs to a DIFFERENT tab than the one on screen, so
  /// the list and the tab counts are both refreshed — leaving the row visible under a stage it is
  /// no longer in would contradict the tab the user is standing on.
  Future<void> _changeStage(Customer lead) async {
    final toStage = await pickLeadStage(
      context,
      current: lead.lifecycleStage,
      leadName: lead.name,
    );
    if (toStage == null || !mounted) return;
    final moved = await moveLeadStage(context, lead: lead, toStage: toStage);
    if (moved == null || !mounted) return;
    await _fetch(reset: true, silent: true);
    await _loadStageCounts();
    _tableController.refresh();
  }

  Future<void> _openDistribute() async {
    final changed = await showLeadDistributeSheet(context);
    if (!mounted || !changed) return;
    await _fetch(reset: true, silent: true);
    await _loadFilterOptions();
    await _loadStageCounts();
    _tableController.refresh();
  }

  Widget _countPill() {
    // Shared AppChip (§1.3 component-first) — the header count pill is the same
    // chip system every sibling page uses, not a page-local pill style.
    return AppChip(
      label: '$_total ${_total == 1 ? 'lead' : 'leads'}',
      variant: AppChipVariant.info,
      dense: true,
    );
  }

  Widget _searchField() {
    // The shared one-perimeter search field prevents nested/double borders.
    return _coach(
      key: _kSearch,
      title: 'Find any lead',
      description:
          'Search across every lead by name, phone or email. Results filter as you type.',
      child: AppSearchField(
        controller: _searchController,
        hintText: 'Search leads by name, phone or email',
        onChanged: _onSearchChanged,
      ),
    );
  }

  Widget _desktopTable() {
    // No hand-computed height any more. The old wrapper sized a SizedBox from
    // `220 + rows * 74`, numbers that belonged to the legacy table's chrome and
    // row height; `AnvPagedTable` draws 54-tall headers over 52-tall rows and
    // owns its own scrolling, so a stale arithmetic box just clipped it — it
    // overflowed by 74 the first time this ran.
    return _coach(
      key: _kFilters,
      title: 'Filter leads',
      description:
          'Use each matching column funnel to narrow leads — the list always shows newest first.',
      child: _desktopPagedTable(),
    );
  }

  Widget _desktopPagedTable() {
    final filters = _tableFilterControls;
    return AnvPagedTable<Customer>(
      controller: _tableController,
      refreshKey: Object.hash(
        _search,
        _city,
        _stage,
        _source,
        _assignedTo,
        _callState,
        _createdRange?.start,
        _createdRange?.end,
        _fName,
        _fPhone,
        _fEmail,
      ),
      fetch: _fetchTable,
      onTotalChanged: (total) {
        if (mounted && total != _total) setState(() => _total = total);
      },
      // `281:12815` is 1346 wide. It draws an eleventh column the product has no
      // bulk selection behind — a 40-wide SELECT — so the ten this table keeps
      // need 1346 - 40 - 16 of its gap = **1290**, which is exactly the nine
      // fixed tracks (951) + nine gaps (144) + the row pad (32) + NAME at its
      // drawn 163 — 1290 in all. ACTION then takes 120 instead of 55 (see
      // below), so the tracks come to **1371**. The table scrolls inside the
      // card, as `284:1783` says.
      // While leads are being chosen the frame's own 40-wide SELECT column (`281:12816`) is drawn,
      // plus its 16 of gap.
      minTableWidth: _selecting ? 1427 : 1371,
      countNoun: 'lead',
      countNounPlural: 'leads',
      controlBand: _searchField(),
      // Choosing leads: the whole row ticks / unticks instead of opening the lead.
      onRowTap: (lead) =>
          _selecting ? _toggleSelected(lead.id) : _openLead(lead.id),
      loadErrorMessage: 'Could not load leads. Please try again.',
      emptyBuilder: (_) => _emptyState(embedded: true),
      // Bound by NAME, not by position: an indexed lookup silently shifts every
      // funnel one column left when the set changes.
      //
      // STAGE carries no funnel — the tabs above the table own stage now — and
      // NAME, PHONE and EMAIL carry CONTAINS funnels the frame does not draw.
      // Those are a recorded owner order (16-Jul-2026), and an owner order
      // outranks an undrawn frame.
      columns: [
        if (_selecting) const AnvColumn('', width: 40),
        AnvColumn(
          'NAME',
          flex: 1,
          filter: _containsFilter(
            'Name',
            _fName,
            (v) => setState(() => _fName = v),
          ),
        ),
        AnvColumn(
          'PHONE',
          width: 124,
          filter: _containsFilter(
            'Phone',
            _fPhone,
            (v) => setState(() => _fPhone = v),
          ),
        ),
        AnvColumn(
          'EMAIL',
          width: 180,
          filter: _containsFilter(
            'Email',
            _fEmail,
            (v) => setState(() => _fEmail = v),
          ),
        ),
        AnvColumn('CITY', width: 86, filter: _anvFilter(filters, 'City')),
        const AnvColumn('STAGE', width: 116),
        AnvColumn('SOURCE', width: 105, filter: _anvFilter(filters, 'Source')),
        AnvColumn(
          'ASSIGNED TO',
          width: 143,
          filter: _anvFilter(filters, 'Assigned to'),
        ),
        const AnvColumn('SCORE', width: 50, alignEnd: true),
        AnvColumn('CREATED', width: 92, filter: _anvFilter(filters, 'Created')),
        // `281:12835` says 55, but `281:12873` — its own ACTION CELL — holds
        // three 20px icon slots at gap 8, which needs **76**. The frame
        // overflows its own track by 21 before any code is written, and the
        // text-overflow census never saw it because these are frames, not TEXT
        // nodes (`D-389`). Three real 40px touch targets plus the frame's own 8 of gap need 136, so that is
        // what the column gets; the frame's number is recorded, not followed.
        const AnvColumn('ACTION', width: 136),
      ],
      cellsBuilder: (context, lead, _) => _leadCells(lead),
    );
  }

  /// A `FilterSpec` from this screen's own set, as the table's column filter.
  AnvColumnFilter _anvFilter(List<FilterSpec> filters, String label) {
    // `_filterNamed` throws rather than returning null when a label is missing,
    // which is what keeps a renamed filter from silently dropping its funnel.
    final FilterSpec spec = _filterNamed(filters, label);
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

  /// The per-column CONTAINS funnel on NAME, PHONE and EMAIL. It has no
  /// value-set behind it — any substring is legal — so it is modelled as a
  /// single "contains" option plus the clear row, which is what the legacy
  /// `appTableTextFilteredColumn` drew.
  /// A CONTAINS filter. `contains: true` is what makes the funnel draw a text
  /// field; without it the menu held one dead row and the option list below was
  /// empty until a value already existed — which only the unreachable filter
  /// could set (`D-397`).
  AnvColumnFilter _containsFilter(
    String label,
    String? value,
    ValueChanged<String?> onChanged,
  ) => AnvColumnFilter(
    label: label,
    allLabel: 'All',
    value: value,
    options: const <AnvFilterOption>[],
    contains: true,
    onChanged: onChanged,
  );

  /// One row action, at exactly 40x40. `281:12873` draws three 20px icon slots
  /// at gap 8; a real touch target is 40, so three of them plus the frame's own
  /// gaps need 136 — which is what the ACTION column reserves.
  Widget _rowAction({
    required String tooltip,
    required Widget icon,
    required VoidCallback onPressed,
    Color? color,
  }) => SizedBox(
    width: 40,
    height: 40,
    child: IconButton(
      tooltip: tooltip,
      padding: EdgeInsets.zero,
      visualDensity: VisualDensity.compact,
      constraints: const BoxConstraints.tightFor(width: 40, height: 40),
      color: color,
      onPressed: onPressed,
      icon: icon,
    ),
  );

  /// One widget per column, in `281:12815`'s order. The table owns the tracks
  /// and the row, so a cell is just its content.
  List<Widget> _leadCells(Customer lead) => <Widget>[
    if (_selecting) _selectBox(lead),
    Text(
      lead.name.isEmpty ? 'Unnamed lead' : lead.name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    ),
    _tableText(lead.phone),
    _tableText(lead.email),
    _tableText(lead.city),
    StageChip(lead.lifecycleStage),
    lead.source == null ? const Text('—') : _sourceChip(lead),
    _tableText(lead.assignedAgentName, fallback: 'Unassigned'),
    Text(lead.hasScore ? '${lead.score}' : '—'),
    Text(
      lead.createdAt == null ? '—' : _shortDate(lead.createdAt!),
      maxLines: 1,
    ),
    // Each button is pinned to 40x40. An IconButton sizes itself from its theme
    // and reserves more than that by default, which is what pushed this cell
    // past its track (`D-389`).
    Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        _rowAction(
          tooltip: 'Open lead',
          onPressed: () => _openLead(lead.id),
          icon: const Icon(Icons.open_in_new_rounded, size: 18),
        ),
        // The tabs sort leads BY stage, so the row needs a way to put one in the
        // right tab without opening the lead or going to the Pipeline board.
        _rowAction(
          tooltip: 'Change stage',
          onPressed: () => _changeStage(lead),
          icon: const Icon(Icons.swap_horiz_rounded, size: 18),
        ),
        if (lead.phone != null && lead.phone!.trim().isNotEmpty)
          _rowAction(
            tooltip: 'Open WhatsApp conversation',
            onPressed: () => _openConversation(lead),
            color: AppColors.whatsapp,
            icon: const FaIcon(FontAwesomeIcons.whatsapp, size: 17),
          ),
      ],
    ),
  ];

  /// The tick box for one lead while leads are being chosen.
  Widget _selectBox(Customer lead) => SizedBox(
    width: 40,
    height: 40,
    child: Checkbox(
      key: ValueKey('lead-select-${lead.id}'),
      value: _selectedIds.contains(lead.id),
      onChanged: (_) => _toggleSelected(lead.id),
    ),
  );

  Widget _tableText(String? value, {String fallback = '—'}) {
    final text = value?.trim();
    return Text(
      text == null || text.isEmpty ? fallback : text,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }

  String _shortDate(DateTime value) {
    const months = [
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
    final local = value.toLocal();
    return '${local.day.toString().padLeft(2, '0')}-${months[local.month - 1]}-${local.year}';
  }

  // ── body states ────────────────────────────────────────────────────────--
  Widget _body() {
    if (_loading) return _skeleton();
    if (_error != null) return _errorState(_error!);
    if (_items.isEmpty) return _emptyState();

    // Sibling tab content must change from a horizontal swipe as well as a tab tap whenever the
    // content does not own a horizontal scroller. The compact lead cards
    // do not scroll sideways, so a drag here moves to the neighbouring stage. The desktop table is
    // deliberately excluded - it owns its own horizontal scroller.
    return GestureDetector(
      behavior: HitTestBehavior.deferToChild,
      onHorizontalDragEnd: (details) {
        final velocity = details.primaryVelocity ?? 0;
        // Ignore a lazy nudge; only a real flick switches tabs.
        if (velocity.abs() < 200) return;
        final next = _stageTab.index + (velocity < 0 ? 1 : -1);
        if (next < 0 || next >= _stageTabs.length) return;
        _stageTab.animateTo(next);
      },
      child: RefreshIndicator(
        onRefresh: () => _fetch(reset: true),
        child: ListView.separated(
          controller: _scroll,
          // The header above already spent the body's top gap, so this
          // starts at 0 and only pays the body's bottom pad.
          padding: EdgeInsets.fromLTRB(_gutterX, 0, _gutterX, _padBottom),
          itemCount:
              _items.length + 1 + (_refreshing || _inlineError != null ? 1 : 0),
          separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
          itemBuilder: (context, i) {
            if (_refreshing || _inlineError != null) {
              if (i == 0) return _refreshBanner();
              i -= 1;
            }
            if (i == _items.length) {
              if (_loadingMore) {
                return const Padding(
                  padding: EdgeInsets.all(AppSpacing.lg),
                  child: Center(
                    child: SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                  ),
                );
              }
              if (_loadMoreFailed) {
                return Padding(
                  padding: const EdgeInsets.all(AppSpacing.lg),
                  child: Center(
                    child: AppButton(
                      label: "Couldn't load more — tap to retry",
                      icon: Icons.refresh_rounded,
                      variant: AppButtonVariant.tertiary,
                      keepLabelOnMobile: true,
                      onPressed: () {
                        setState(() => _loadMoreFailed = false);
                        _fetch();
                      },
                    ),
                  ),
                );
              }
              return const SizedBox.shrink();
            }
            return _leadCard(_items[i]);
          },
        ),
      ),
    );
  }

  /// Does the workspace hold leads at OTHER stages right now?
  ///
  /// This is what separates "you have no leads" from "this tab is empty". On a brand-new workspace
  /// every bucket is zero, and telling that user to "look in another tab" instead of "add your
  /// first lead" would be useless. Falls back to false while the counts are still loading, so the
  /// first-run copy is what shows before the numbers arrive.
  bool get _bookHasLeadsElsewhere => _stageCounts.values.any((n) => n > 0);

  /// [embedded] renders the same three answers WITHOUT a scroller.
  ///
  /// The compact band hands this straight to an `Expanded`, where a ListView is
  /// right — it keeps pull-to-refresh alive on an empty list. The table hands it
  /// to `AnvPagedTable`, whose card is a min-height Column, and a vertical
  /// viewport inside one of those has no height to expand into: it threw
  /// "Vertical viewport was given unbounded height" the first time this ran
  /// (`D-389`). The frame agrees — `288:15822` says the empty state "renders
  /// inside this card, above the pagination footer", which is not a scroller.
  Widget _emptyState({bool embedded = false}) {
    final List<Widget> children = [
      // Three genuinely different situations, three different answers. An empty WORKSPACE wants
      // "add or import"; an empty STAGE wants "look in another tab" - offering "add your first
      // lead" under the Won tab would be nonsense, because adding one never lands there.
      if (_hasActiveFilters)
        EmptyState(
          title: 'No matching leads',
          message: 'Try a different search or clear filters to see every lead.',
          actionLabel: 'Clear filters',
          onAction: _clearFilters,
          secondaryActionLabel: 'Refresh',
          onSecondaryAction: () => _fetch(reset: true),
        )
      else if (_stage != null && _bookHasLeadsElsewhere)
        EmptyState(
          title: 'No leads in ${leadStageLabel(_stage!)}',
          message:
              'Nothing sits at this stage right now. Other stages may still have leads.',
          actionLabel: 'Show all stages',
          onAction: () => _stageTab.animateTo(0),
          secondaryActionLabel: 'Refresh',
          onSecondaryAction: () => _fetch(reset: true),
        )
      else
        EmptyState(
          title: 'No leads yet',
          message:
              'New leads will show up here. Add one manually or import a sheet when you are ready.',
          actionLabel: 'Add your first lead',
          onAction: _openAddLead,
          secondaryActionLabel: 'Import leads',
          onSecondaryAction: _openImport,
        ),
    ];
    if (embedded) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.xxl),
        child: Column(mainAxisSize: MainAxisSize.min, children: children),
      );
    }
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: children,
    );
  }

  Widget _refreshBanner() {
    if (_inlineError != null) {
      return Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.md,
          vertical: AppSpacing.sm,
        ),
        decoration: BoxDecoration(
          color: AppColors.error.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: AppColors.error.withValues(alpha: 0.22)),
        ),
        child: Row(
          children: [
            const Icon(
              Icons.wifi_off_rounded,
              size: 18,
              color: AppColors.errorInk,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                _inlineError!,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 13,
                ),
              ),
            ),
            TextButton(
              onPressed: () => _fetch(reset: true),
              child: const Text('Retry'),
            ),
          ],
        ),
      );
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(AppRadius.pill),
      child: const LinearProgressIndicator(minHeight: 3),
    );
  }

  Widget _errorState(String message) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: 40),
        const Icon(Icons.cloud_off_rounded, size: 56, color: AppColors.error),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: FilledButton.icon(
            onPressed: () => _fetch(reset: true),
            icon: const Icon(Icons.refresh_rounded, size: 18),
            label: const Text('Retry'),
          ),
        ),
      ],
    );
  }

  // Branded loader (not grey skeleton bars) while the leads load — Vipin wants the
  // colour-wipe mark on a page switch.
  Widget _skeleton() => const BrandLoadingView();

  // ── lead card ──────────────────────────────────────────────────────────--
  /// `63:2593` (tablet) / `63:550` (mobile). Every value the old hand-built card
  /// carried is still here; what changed is that the geometry now comes from the
  /// contract instead of being spelt out per line (`D-389`).
  Widget _leadCard(Customer c) {
    final bool compact =
        anvBandFor(MediaQuery.sizeOf(context).width).name == 'mobile';

    // `63:2595`'s second line joins phone and city with a bullet. Composed here
    // so a lead with neither renders nothing rather than a stray separator.
    final String meta = <String>[
      if (c.phone != null && c.phone!.isNotEmpty) c.phone!,
      if (c.city != null && c.city!.isNotEmpty) c.city!,
    ].join('  •  ');

    if (_selecting) {
      // Choosing leads: a tick box beside the card, and a tap on the card ticks it too.
      return Row(
        children: [
          _selectBox(c),
          Expanded(
            child: _leadCardBody(c, compact: compact, meta: meta),
          ),
        ],
      );
    }
    return _leadCardBody(c, compact: compact, meta: meta);
  }

  Widget _leadCardBody(
    Customer c, {
    required bool compact,
    required String meta,
  }) {
    return AnvLeadCard(
      compact: compact,
      onTap: () => _selecting ? _toggleSelected(c.id) : _openLead(c.id),
      initials: _initialsOf(c.name),
      name: c.name.isEmpty ? 'Unnamed lead' : c.name,
      meta: meta,
      chips: <Widget>[
        StageChip(c.lifecycleStage),
        if (c.source != null) _sourceChip(c),
      ],
      score: c.hasScore ? AnvScoreChip(c.score!) : null,
      actions: <Widget>[
        // The tabs sort leads BY stage, so the card needs a way to put one in
        // the right tab without opening it.
        AnvRoundAction(
          icon: Icons.swap_horiz_rounded,
          tooltip: 'Change stage',
          onPressed: () => _changeStage(c),
        ),
        if (c.phone != null && c.phone!.trim().isNotEmpty)
          AnvRoundAction(
            icon: Icons.chat_rounded,
            tooltip: 'Open WhatsApp conversation',
            onPressed: () => _openConversation(c),
          ),
      ],
    );
  }

  /// `300:14175` carries two letters. The old `_avatar` built the whole tile;
  /// only the initials are the screen's business now.
  static String _initialsOf(String name) {
    final List<String> parts = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((String p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) {
      return parts.first.characters.take(2).toString().toUpperCase();
    }
    return (parts.first.characters.first + parts.last.characters.first)
        .toUpperCase();
  }

  Widget _sourceChip(Customer c) {
    final label = leadSourceLabel(c.source);
    final color = leadSourceColor(c.source, context.colors.textSecondary);
    // Google Sheets uses the verified SVG brand glyph (§2.9) — can't be an IconData.
    if (c.source == 'google_sheets') {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(color: color.withValues(alpha: 0.20)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SvgPicture.asset(
              'assets/branding/google_sheets.svg',
              width: 12,
              height: 12,
            ),
            const SizedBox(width: 4),
            Text(
              label,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 10.5,
              ),
            ),
          ],
        ),
      );
    }
    final icon = leadSourceIcon(c.source);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 12, color: color),
          const SizedBox(width: 4),
          // Flexible, not bare. `281:12866` is a 97 chip in a 105 track — it
          // fits the frame's font with 8 to spare and nothing to give. A longer
          // source name, or simply a wider glyph, runs straight out of the
          // track; the label ellipsizes instead (`D-389`).
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontWeight: FontWeight.w700,
                fontSize: 10.5,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _HoverCard extends StatefulWidget {
  const _HoverCard({required this.child, required this.onTap});

  final Widget child;
  final VoidCallback onTap;

  @override
  State<_HoverCard> createState() => _HoverCardState();
}

class _HoverCardState extends State<_HoverCard> {
  bool _hover = false;

  // Dark-mode lift shadows (the light ink shadows are invisible on a dark canvas).
  static const _darkRest = [
    BoxShadow(
      color: Color(0x40000000),
      blurRadius: 14,
      offset: Offset(0, 6),
      spreadRadius: -10,
    ),
  ];
  static const _darkHover = [
    BoxShadow(
      color: Color(0x59000000),
      blurRadius: 26,
      offset: Offset(0, 12),
      spreadRadius: -10,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // RepaintBoundary so a hover (shadow/border/transform repaint) is isolated to
    // this card and never repaints the whole scrolling list (Day-45 T3 perf).
    return RepaintBoundary(
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: AnimatedContainer(
          duration: AppDuration.hover,
          curve: AppCurve.standard,
          transform: _hover
              ? Matrix4.translationValues(0, -2, 0)
              : Matrix4.identity(),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            border: Border.all(
              color: _hover
                  ? AppColors.primary.withValues(alpha: 0.40)
                  : colors.border,
            ),
            boxShadow: colors.isDark
                ? (_hover ? _darkHover : _darkRest)
                : (_hover ? AppShadow.cardHover : AppShadow.cardRest),
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: InkWell(
              onTap: widget.onTap,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              child: widget.child,
            ),
          ),
        ),
      ),
    );
  }
}
