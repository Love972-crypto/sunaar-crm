import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/webhook_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page-level gutter — the ONE inset this ledger spends, in whichever band
/// it renders. Carries `context.workforceHeaderPadding` (the shared W4/W5 body
/// contract, `D-401`). Keyed so a widget test can read the resolved inset
/// instead of eyeballing it.
const Key webhookDeliveriesGutterKey = ValueKey<String>(
  'webhook-deliveries-gutter',
);

/// The compact card feed's own scroll padding. The page gutter above it is now
/// spent exactly once, so all this scroll view still owns is the clearance that
/// lifts the last card clear of the floating filter button. Keyed because that
/// bottom inset changed with the gutter and an unasserted change is untested.
const Key webhookDeliveriesCardListKey = ValueKey<String>(
  'webhook-deliveries-card-list',
);

/// Outbound Webhooks — Deliveries (Day 136 · Sprint 28). The per-tenant delivery ledger: every
/// attempt to POST a domain event to a subscription, with status / retry count / response. Admins
/// can filter by status, open a delivery to view the exact SIGNED request body + the response, and
/// REPLAY a delivery (re-queues it for a fresh attempt). Admin-tier only (route-guarded).
class WebhookDeliveriesPage extends StatefulWidget {
  const WebhookDeliveriesPage({super.key, this.webhookId});

  /// Optional subscription filter (the "Deliveries" link from the Subscriptions page sets it).
  final String? webhookId;

  @override
  State<WebhookDeliveriesPage> createState() => _WebhookDeliveriesPageState();
}

class _WebhookDeliveriesPageState extends State<WebhookDeliveriesPage> {
  /// Room under the last card for the filter FAB that floats over it.
  static const double _filterFabClearance = 96;

  static const _statuses = [
    'all',
    'pending',
    'retry',
    'delivering',
    'delivered',
    'dead',
  ];

  bool _loading = true;
  bool _loadingMore = false;
  String? _busyId;
  String _status = 'all';
  String? _eventType;
  String? _httpStatus;
  DateTimeRange? _createdRange;
  String? _errorState;
  List<String> _eventTypes = const [];
  bool _filterOptionsRequested = false;
  List<WebhookDelivery> _items = const [];
  String? _nextBefore;
  Object? _error;
  final PagedListController _tableController = PagedListController();
  bool? _lastDataTableMode;
  int _compactRequestGeneration = 0;

  List<FilterSpec> get _filterSpecs => [
    FilterSpec(
      label: 'Event',
      allLabel: 'All events',
      icon: Icons.bolt_outlined,
      value: _eventType,
      options: [
        for (final eventType in _eventTypes)
          AppSearchableItem<String?>(eventType, eventType),
      ],
      onChanged: _setEventType,
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.filter_alt_outlined,
      value: _status == 'all' ? null : _status,
      options: [
        for (final status in _statuses.skip(1))
          AppSearchableItem<String?>(status, _statusLabel(status)),
      ],
      onChanged: (value) => _setStatus(value ?? 'all'),
    ),
    FilterSpec(
      label: 'HTTP status',
      allLabel: 'All HTTP statuses',
      icon: Icons.http_rounded,
      value: _httpStatus,
      options: const [
        AppSearchableItem<String?>('2xx', '2xx success'),
        AppSearchableItem<String?>('3xx', '3xx redirect'),
        AppSearchableItem<String?>('4xx', '4xx client error'),
        AppSearchableItem<String?>('5xx', '5xx server error'),
        AppSearchableItem<String?>('none', 'No response'),
      ],
      onChanged: _setHttpStatus,
    ),
    _createdFilter,
    FilterSpec(
      label: 'Error',
      allLabel: 'All error states',
      icon: Icons.error_outline_rounded,
      value: _errorState,
      options: const [
        AppSearchableItem<String?>('has_error', 'Has error'),
        AppSearchableItem<String?>('no_error', 'No error'),
      ],
      onChanged: _setErrorState,
    ),
  ];

  FilterSpec get _createdFilter {
    final value = _createdFilterValue;
    final range = _createdRange;
    return FilterSpec(
      label: 'Created',
      allLabel: 'Any date',
      icon: Icons.date_range_rounded,
      value: value,
      options: [
        const AppSearchableItem<String?>('today', 'Today'),
        const AppSearchableItem<String?>('last_7_days', 'Last 7 days'),
        const AppSearchableItem<String?>('last_30_days', 'Last 30 days'),
        const AppSearchableItem<String?>('this_month', 'This month'),
        if (range != null && value?.startsWith('selected:') == true)
          AppSearchableItem<String?>(
            value,
            formatDateRange(range.start, range.end),
          ),
        const AppSearchableItem<String?>('choose', 'Choose date range...'),
      ],
      onChanged: _setCreatedFilter,
    );
  }

  bool get _hasActiveFilters =>
      _status != 'all' ||
      _eventType != null ||
      _httpStatus != null ||
      _createdRange != null ||
      _errorState != null;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_filterOptionsRequested) {
      _filterOptionsRequested = true;
      _loadFilterOptions();
    }
    final tableMode = context.useDataTable;
    if (_lastDataTableMode == tableMode) return;
    _lastDataTableMode = tableMode;
    if (!tableMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !context.useDataTable) _fetch();
      });
    }
  }

  @override
  void didUpdateWidget(covariant WebhookDeliveriesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.webhookId == widget.webhookId) return;
    // The desktop table refreshes itself when its webhook-scoped refreshKey
    // changes. Compact mode keeps the cursor-backed card feed.
    if (!context.useDataTable) _fetch();
  }

  @override
  void dispose() {
    _tableController.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    final generation = ++_compactRequestGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    try {
      final r = await context.read<WebhookApi>().listDeliveries(
        webhookId: widget.webhookId,
        status: _status == 'all' ? null : _status,
        eventType: _eventType,
        httpStatus: _httpStatus,
        createdFrom: _createdRange?.start,
        createdTo: _createdRange?.end,
        errorState: _errorState,
      );
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() {
        _items = r.deliveries;
        _nextBefore = r.nextBefore;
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
    if (_loadingMore || _nextBefore == null) return;
    final generation = _compactRequestGeneration;
    final requestedBefore = _nextBefore;
    setState(() => _loadingMore = true);
    try {
      final r = await context.read<WebhookApi>().listDeliveries(
        webhookId: widget.webhookId,
        status: _status == 'all' ? null : _status,
        eventType: _eventType,
        httpStatus: _httpStatus,
        createdFrom: _createdRange?.start,
        createdTo: _createdRange?.end,
        errorState: _errorState,
        before: requestedBefore,
      );
      if (!mounted ||
          generation != _compactRequestGeneration ||
          requestedBefore != _nextBefore) {
        return;
      }
      setState(() {
        _items = [..._items, ...r.deliveries];
        _nextBefore = r.nextBefore;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() => _loadingMore = false);
      AppSnack.error(context, 'Could not load more deliveries.');
    }
  }

  Future<void> _loadFilterOptions() async {
    try {
      final eventTypes = await context
          .read<WebhookApi>()
          .listDeliveryEventTypes();
      if (!mounted) return;
      setState(() => _eventTypes = eventTypes);
    } catch (_) {
      if (!mounted) return;
      // The ledger remains usable with its other filters. A refresh retries the
      // catalog; never infer an incomplete catalog from the visible page.
      AppSnack.error(context, 'Could not load event filter options.');
    }
  }

  void _reloadForFilters() {
    // Desktop refreshes from the AppPagedDataTable refreshKey changed by the
    // surrounding setState. Calling the controller here as well would issue a
    // duplicate COUNT/page request for one filter change.
    if (!context.useDataTable) {
      _fetch();
    }
  }

  void _setEventType(String? value) {
    if (value == _eventType) return;
    setState(() => _eventType = value);
    _reloadForFilters();
  }

  void _setStatus(String value) {
    if (value == _status) return;
    setState(() => _status = value);
    _reloadForFilters();
  }

  void _setHttpStatus(String? value) {
    if (value == _httpStatus) return;
    setState(() => _httpStatus = value);
    _reloadForFilters();
  }

  void _setErrorState(String? value) {
    if (value == _errorState) return;
    setState(() => _errorState = value);
    _reloadForFilters();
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

  String _dateKey(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  bool _sameDateRange(DateTimeRange left, DateTimeRange right) =>
      _dateKey(left.start) == _dateKey(right.start) &&
      _dateKey(left.end) == _dateKey(right.end);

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
    return 'selected:${_dateKey(range.start)}:${_dateKey(range.end)}';
  }

  void _setCreatedFilter(String? value) {
    if (value == null) {
      if (_createdRange == null) return;
      setState(() => _createdRange = null);
      _reloadForFilters();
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
    _reloadForFilters();
  }

  Future<void> _pickCreatedRange() async {
    final picked = await showBrandDateRange(
      context,
      initial: _createdRange,
      firstDate: DateTime(2000),
      lastDate: _today,
      title: 'Webhook delivery date range',
    );
    if (picked == null || !mounted) return;
    if (_createdRange != null && _sameDateRange(_createdRange!, picked)) return;
    setState(() => _createdRange = picked);
    _reloadForFilters();
  }

  void _clearFilters() {
    if (!_hasActiveFilters) return;
    setState(() {
      _status = 'all';
      _eventType = null;
      _httpStatus = null;
      _createdRange = null;
      _errorState = null;
    });
    _reloadForFilters();
  }

  Future<PagedResult<WebhookDelivery>> _fetchPage(int page, int limit) =>
      context.read<WebhookApi>().listDeliveriesPage(
        webhookId: widget.webhookId,
        status: _status == 'all' ? null : _status,
        eventType: _eventType,
        httpStatus: _httpStatus,
        createdFrom: _createdRange?.start,
        createdTo: _createdRange?.end,
        errorState: _errorState,
        page: page,
        limit: limit,
      );

  Future<void> _refreshDesktop() async {
    if (_eventTypes.isEmpty) await _loadFilterOptions();
    _tableController.refresh();
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _refreshCompact() async {
    if (_eventTypes.isEmpty) await _loadFilterOptions();
    await _fetch();
  }

  Future<void> _replay(WebhookDelivery d) async {
    if (_busyId != null) return;
    setState(() => _busyId = d.id);
    try {
      await context.read<WebhookApi>().replay(d.id);
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.success(context, 'Delivery re-queued.');
      if (context.useDataTable) {
        _tableController.refresh();
      } else {
        await _fetch();
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not replay this delivery.');
    }
  }

  Future<void> _viewDetail(WebhookDelivery d) async {
    await showAppSideSheet<void>(
      context,
      child: _DeliveryDetailDialog(id: d.id),
    );
  }

  String _statusLabel(String status) => switch (status) {
    'delivered' => 'Delivered',
    'dead' => 'Dead',
    'retry' => 'Retrying',
    'delivering' => 'Delivering',
    _ => 'Pending',
  };

  AppChipVariant _statusVariant(String status) => switch (status) {
    'delivered' => AppChipVariant.success,
    'dead' => AppChipVariant.danger,
    'retry' => AppChipVariant.warning,
    'delivering' => AppChipVariant.info,
    _ => AppChipVariant.neutral,
  };

  IconData _statusIcon(String status) => switch (status) {
    'delivered' => Icons.check_circle_outline_rounded,
    'dead' => Icons.error_outline_rounded,
    'retry' => Icons.replay_rounded,
    'delivering' => Icons.sync_rounded,
    _ => Icons.hourglass_empty_rounded,
  };

  String _ago(DateTime? t) {
    if (t == null) return '';
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'connected-webhooks',
      title: 'Webhook Delivery Ledger',
      showBack: true,
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(
              filters: _filterSpecs,
              onClearAll: _hasActiveFilters ? _clearFilters : null,
              heroTag: 'webhook-deliveries-filter-fab',
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [Expanded(child: _pageGutter(_body()))],
      ),
    );
  }

  // The page-level gutter: `context.workforceHeaderPadding`, the shared W4/W5
  // body contract, banded by `anvBandFor` at 600 and 1024 — 28 across, 24 down
  // and a 16 section gap from 600 up; 16 / 16 / 12 on a phone. It is applied
  // ONCE, around whichever body this width renders, so the desktop table and
  // the compact card feed open at exactly one x.
  //
  // This page carries no in-body header block (the shell owns the title), so
  // the top of the body takes the full header inset — the shape `D-401` gives
  // every adopted screen whose header lives in the shell.
  //
  // What it replaces: the compact feed baked a flat phone-sized inset into its
  // own scroll padding and handed it to every window, desktop included, while
  // the desktop table had no page gutter whatsoever and sat flush to the window
  // edge. Neither number moved at either of the contract's edges. (The
  // superseded expression is deliberately not quoted here: a source-text guard
  // grepping for a forbidden token matches the comment explaining its absence
  // exactly as happily as real code.) Only the floating-filter clearance stays
  // inside the scroll view.
  //
  // Figma Connections › Webhook delivery ledger — Desktop `519:3646` / DARK
  // `519:3769`. These are the only frames for this screen: there is no tablet
  // and no mobile frame, so the mobile row (16 across, 16 down, 12 gap) is the
  // house convention rather than a frame-backed measurement. That is the right
  // answer here — the route genuinely renders on a phone inside the nav shell,
  // and every other adopted screen in the wave uses 16 there.
  //
  // Card, chip, side-sheet and table-cell insets are component geometry and are
  // deliberately untouched by this contract.
  Widget _pageGutter(Widget child) => Padding(
    key: webhookDeliveriesGutterKey,
    padding: context.workforceHeaderPadding,
    child: child,
  );

  Widget _body() {
    if (context.useDataTable) return _desktopTable();
    if (_loading) {
      return const Center(
        child: BrandLoadingView(message: 'Loading deliveries...'),
      );
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load deliveries',
        message: 'Please check your connection and try again.',
        actionLabel: 'Retry',
        onAction: _refreshCompact,
      );
    }
    if (_items.isEmpty) {
      return EmptyState(
        title: _hasActiveFilters
            ? 'No matching deliveries'
            : 'No deliveries yet',
        message: _hasActiveFilters
            ? 'No delivery matches the selected filters.'
            : 'Once a subscribed event fires, its delivery attempts appear here.',
        actionLabel: _hasActiveFilters ? 'Clear filters' : null,
        onAction: _hasActiveFilters ? _clearFilters : null,
      );
    }
    return _cardList();
  }

  Widget _cardList() {
    return RefreshIndicator(
      onRefresh: _refreshCompact,
      child: ListView.builder(
        key: webhookDeliveriesCardListKey,
        // The page gutter is spent once, above this scroll view. What stays
        // here is only the clearance under the last card for the floating
        // filter button.
        padding: const EdgeInsets.only(bottom: _filterFabClearance),
        itemCount: _items.length + (_nextBefore != null ? 1 : 0),
        itemBuilder: (ctx, i) {
          if (i >= _items.length) {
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
                padding: const EdgeInsets.only(bottom: AppSpacing.md),
                child: _card(_items[i]),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _desktopTable() {
    return SingleChildScrollView(
      child: AppPagedDataTable<WebhookDelivery>(
        controller: _tableController,
        refreshKey: (
          widget.webhookId,
          _status,
          _eventType,
          _httpStatus,
          _createdRange == null ? null : _dateKey(_createdRange!.start),
          _createdRange == null ? null : _dateKey(_createdRange!.end),
          _errorState,
        ),
        pageSize: 50,
        fetch: _fetchPage,
        naturalHeight: true,
        minTableWidth: 1320,
        controlBand: Row(
          children: [
            if (widget.webhookId != null)
              AppChip(
                label: 'Subscription scoped',
                icon: Icons.link_rounded,
                variant: AppChipVariant.info,
                dense: true,
              ),
            const Spacer(),
            AppButton(
              label: 'Refresh',
              icon: Icons.refresh_rounded,
              variant: AppButtonVariant.secondary,
              forceIconOnly: true,
              onPressed: _refreshDesktop,
            ),
          ],
        ),
        columnFilters: {
          0: _filterSpecs[0],
          1: _filterSpecs[1],
          2: _filterSpecs[2],
          4: _filterSpecs[3],
          6: _filterSpecs[4],
        },
        loadErrorMessage:
            'Could not load deliveries. Please check your connection and retry.',
        emptyBuilder: (_) => Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
          child: EmptyState(
            embedded: true,
            title: _hasActiveFilters
                ? 'No matching deliveries'
                : 'No deliveries yet',
            message: _hasActiveFilters
                ? 'No delivery matches the selected filters.'
                : 'Once a subscribed event fires, its delivery attempts appear here.',
            actionLabel: _hasActiveFilters ? 'Clear filters' : null,
            onAction: _hasActiveFilters ? _clearFilters : null,
          ),
        ),
        columns: const [
          DataColumn(label: Text('EVENT')),
          DataColumn(label: Text('STATUS')),
          DataColumn(label: Text('HTTP STATUS'), numeric: true),
          DataColumn(label: Text('ATTEMPTS'), numeric: true),
          DataColumn(label: Text('CREATED')),
          DataColumn(label: Text('NEXT ATTEMPT')),
          DataColumn(label: Text('ERROR')),
          DataColumn(label: Text('ACTION')),
        ],
        cellsBuilder: (context, delivery, _) => [
          DataCell(
            Text(
              delivery.eventType,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
            ),
          ),
          DataCell(
            AppChip(
              label: _statusLabel(delivery.status),
              variant: _statusVariant(delivery.status),
              icon: _statusIcon(delivery.status),
              dense: true,
            ),
          ),
          DataCell(
            Align(
              alignment: Alignment.centerRight,
              child: Text(
                delivery.responseStatus == null
                    ? '-'
                    : '${delivery.responseStatus}',
              ),
            ),
          ),
          DataCell(
            Align(
              alignment: Alignment.centerRight,
              child: Text('${delivery.retryCount}'),
            ),
          ),
          DataCell(
            Text(
              formatDateTime(delivery.createdAt).isEmpty
                  ? '-'
                  : formatDateTime(delivery.createdAt),
            ),
          ),
          DataCell(
            Text(
              delivery.nextAttemptAt == null
                  ? '-'
                  : formatDateTime(delivery.nextAttemptAt),
            ),
          ),
          DataCell(
            Tooltip(
              message: delivery.lastError ?? '',
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 220),
                child: Text(
                  delivery.lastError?.isNotEmpty == true
                      ? delivery.lastError!
                      : '-',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ),
          ),
          DataCell(
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  tooltip: 'View request and response',
                  onPressed: () => _viewDetail(delivery),
                  icon: const Icon(Icons.visibility_outlined, size: 19),
                ),
                if (_busyId == delivery.id)
                  const SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                else
                  IconButton(
                    tooltip: 'Replay',
                    onPressed: () => _replay(delivery),
                    icon: const Icon(Icons.replay_rounded, size: 19),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _card(WebhookDelivery d) {
    final colors = context.colors;
    final busy = _busyId == d.id;
    return Container(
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
              AppChip(
                label: _statusLabel(d.status),
                variant: _statusVariant(d.status),
                icon: _statusIcon(d.status),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  d.eventType,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
              if (d.responseStatus != null)
                Text(
                  'HTTP ${d.responseStatus}',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'attempt ${d.retryCount}'
            '${d.createdAt != null ? '  ·  ${_ago(d.createdAt)}' : ''}'
            '${d.status == 'retry' && d.nextAttemptAt != null ? '  ·  next ${_fmtNext(d.nextAttemptAt!)}' : ''}',
            style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
          ),
          if (d.lastError != null && d.lastError!.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              d.lastError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.errorInk,
                fontSize: 12,
                fontFamily: 'monospace',
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'View request / response',
                  icon: Icons.visibility_outlined,
                  variant: AppButtonVariant.secondary,
                  onPressed: () => _viewDetail(d),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Replay',
                  icon: Icons.replay_rounded,
                  variant: AppButtonVariant.tertiary,
                  loading: busy,
                  onPressed: busy ? null : () => _replay(d),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String _fmtNext(DateTime t) {
    final d = t.difference(DateTime.now());
    if (d.isNegative) return 'due';
    if (d.inMinutes < 60) return 'in ${d.inMinutes} min';
    if (d.inHours < 24) return 'in ${d.inHours} h';
    return 'in ${d.inDays} d';
  }
}

/// Loads + shows one delivery's reconstructed signed request body and the response body.
class _DeliveryDetailDialog extends StatefulWidget {
  const _DeliveryDetailDialog({required this.id});

  final String id;

  @override
  State<_DeliveryDetailDialog> createState() => _DeliveryDetailDialogState();
}

class _DeliveryDetailDialogState extends State<_DeliveryDetailDialog> {
  WebhookDelivery? _detail;
  bool _loading = true;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final detail = await context.read<WebhookApi>().getDelivery(widget.id);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    Widget payloadBox(String value) => Container(
      width: double.infinity,
      constraints: const BoxConstraints(maxHeight: 180),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: colors.border),
      ),
      child: SingleChildScrollView(
        child: SelectableText(
          value.isEmpty ? '—' : value,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 11.5,
            fontFamily: 'monospace',
            height: 1.4,
          ),
        ),
      ),
    );

    Widget label(String value) => Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xs),
      child: Text(
        value.toUpperCase(),
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 11,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.3,
        ),
      ),
    );

    final body = _loading
        ? const BrandLoadingView()
        : _failed || _detail == null
        ? EmptyState(
            embedded: true,
            icon: Icons.cloud_off_outlined,
            title: 'Could not load this delivery',
            message: 'Check your connection and try again.',
            actionLabel: 'Retry',
            onAction: _load,
          )
        : ListView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            children: [
              label('Request body (signed)'),
              payloadBox(_detail!.requestBody ?? ''),
              const SizedBox(height: AppSpacing.lg),
              label(
                'Response${_detail!.responseStatus != null ? ' · HTTP ${_detail!.responseStatus}' : ''}',
              ),
              payloadBox(_detail!.responseBody ?? (_detail!.lastError ?? '')),
              const SizedBox(height: AppSpacing.xl),
            ],
          );

    return AppSideSheetScaffold(
      title: 'Delivery ${widget.id}',
      onClose: () => Navigator.of(context).pop(),
      body: body,
    );
  }
}
