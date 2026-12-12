import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/webhook_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_copy_field.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_search_field.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page-level header block — the delivery/secret banner every band shows
/// above the registry. Carries `context.workforceHeaderPadding`, the shared
/// W4/W5 body contract. Tests read the inset through this key rather than
/// eyeballing it.
const Key webhookSubscriptionsHeaderKey = ValueKey<String>(
  'webhook-subscriptions-header',
);

/// The scrolling card registry under that header (the windowed list, or the
/// list that hosts the empty state) — the SAME gutter,
/// `context.workforceBodyPadding`, spent as the scroll view's own padding plus
/// the floating-Filters clearance. On the data-table band the table shell owns
/// the identical inset through its `padding` property instead.
const Key webhookSubscriptionsBodyKey = ValueKey<String>(
  'webhook-subscriptions-body',
);

/// The compact registry's own header block — intro copy, search, the optional
/// encryption notice and the New webhook action. It scrolls with the cards, so
/// the list's scroll padding supplies its horizontal inset and this block owns
/// only the banded section gap down to the first card.
const Key webhookSubscriptionsCardHeaderKey = ValueKey<String>(
  'webhook-subscriptions-card-header',
);

/// The "secret storage is not configured" strip that only the data-table branch
/// draws above the table. Sits at the body gutter so it starts at the same x as
/// the column titles beneath it.
const Key webhookSubscriptionsTableNoticeKey = ValueKey<String>(
  'webhook-subscriptions-table-notice',
);

/// Outbound Webhooks — Subscriptions (Day 137 · Sprint 28). A tenant admin subscribes an HTTPS
/// endpoint to a set of domain event types; when a subscribed event occurs we POST a SIGNED JSON
/// body (HMAC-SHA256, Anvatrix-Signature: t=,v1=). Admin-tier only (route-guarded). The signing
/// secret is shown ONCE on create/rotate. Editing the event types is how a tenant subscribes /
/// unsubscribes. "View deliveries" jumps to the delivery ledger filtered to this endpoint.
class WebhookSubscriptionsPage extends StatefulWidget {
  const WebhookSubscriptionsPage({super.key, this.embedded = false});

  /// When true, render only the page body — the unified Webhooks hub supplies the
  /// AppShell + direction toggle. The standalone route keeps its own shell.
  final bool embedded;

  @override
  State<WebhookSubscriptionsPage> createState() =>
      _WebhookSubscriptionsPageState();
}

class _WebhookSubscriptionsPageState extends State<WebhookSubscriptionsPage> {
  final _search = TextEditingController();
  final _compactController = InMemoryWindowController();
  bool _loading = true;
  bool _creating = false;
  String? _busyId;
  List<WebhookSubscription> _subs = const [];
  List<String> _eventTypes = const [];
  bool _encryptionConfigured = true;
  String _status = 'all';
  String? _eventType;
  String? _lastDeliveryFilter;
  String? _secretFilter;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _search.dispose();
    _compactController.dispose();
    super.dispose();
  }

  List<WebhookSubscription> get _filteredSubscriptions {
    final query = _search.text.trim().toLowerCase();
    return _subs.where((subscription) {
      final matchesQuery =
          query.isEmpty ||
          subscription.name.toLowerCase().contains(query) ||
          subscription.webhookUrl.toLowerCase().contains(query) ||
          subscription.eventTypes.any(
            (event) => event.toLowerCase().contains(query),
          );
      final matchesStatus = switch (_status) {
        'active' => subscription.isActive,
        'paused' => !subscription.isActive,
        _ => true,
      };
      final matchesEvent =
          _eventType == null || subscription.eventTypes.contains(_eventType);
      final matchesSecret = switch (_secretFilter) {
        'configured' => subscription.hasSecret,
        'missing' => !subscription.hasSecret,
        _ => true,
      };
      return matchesQuery &&
          matchesStatus &&
          matchesEvent &&
          matchesSecret &&
          _matchesLastDelivery(subscription.lastDeliveryAt);
    }).toList();
  }

  bool _matchesLastDelivery(DateTime? value) {
    final filter = _lastDeliveryFilter;
    if (filter == null) return true;
    if (filter == 'never') return value == null;
    if (value == null) return false;
    final age = DateTime.now().difference(value.toLocal());
    return switch (filter) {
      'last_24h' => age <= const Duration(hours: 24),
      'last_7d' =>
        age > const Duration(hours: 24) && age <= const Duration(days: 7),
      'last_30d' =>
        age > const Duration(days: 7) && age <= const Duration(days: 30),
      'older' => age > const Duration(days: 30),
      _ => true,
    };
  }

  List<FilterSpec> get _filterSpecs => [
    FilterSpec(
      label: 'Events',
      allLabel: 'All events',
      icon: Icons.bolt_outlined,
      value: _eventType,
      options: [
        for (final event in _eventTypes)
          AppSearchableItem<String?>(event, event),
      ],
      onChanged: (value) => setState(() => _eventType = value),
    ),
    FilterSpec(
      label: 'Last delivery',
      allLabel: 'Any delivery age',
      icon: Icons.schedule_rounded,
      value: _lastDeliveryFilter,
      options: const [
        AppSearchableItem<String?>('last_24h', 'Last 24 hours'),
        AppSearchableItem<String?>('last_7d', '1 to 7 days ago'),
        AppSearchableItem<String?>('last_30d', '8 to 30 days ago'),
        AppSearchableItem<String?>('older', 'More than 30 days ago'),
        AppSearchableItem<String?>('never', 'Never delivered'),
      ],
      onChanged: (value) => setState(() => _lastDeliveryFilter = value),
    ),
    FilterSpec(
      label: 'Secret',
      allLabel: 'Any secret state',
      icon: Icons.key_outlined,
      value: _secretFilter,
      options: const [
        AppSearchableItem<String?>('configured', 'Configured'),
        AppSearchableItem<String?>('missing', 'Missing'),
      ],
      onChanged: (value) => setState(() => _secretFilter = value),
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _status == 'all' ? null : _status,
      options: const [
        AppSearchableItem<String?>('active', 'Active'),
        AppSearchableItem<String?>('paused', 'Paused'),
      ],
      onChanged: (value) => setState(() => _status = value ?? 'all'),
    ),
  ];

  String get _registryRefreshKey => [
    _search.text,
    _eventType ?? '',
    _lastDeliveryFilter ?? '',
    _secretFilter ?? '',
    _status,
    for (final subscription in _subs)
      '${subscription.id}:${subscription.name}:${subscription.webhookUrl}:'
          '${subscription.eventTypes.join(',')}:${subscription.isActive}:'
          '${subscription.hasSecret}:${subscription.lastDeliveryAt?.toIso8601String() ?? ''}',
  ].join('|');

  void _clearFilters() {
    if (_status == 'all' &&
        _eventType == null &&
        _lastDeliveryFilter == null &&
        _secretFilter == null) {
      return;
    }
    setState(() {
      _status = 'all';
      _eventType = null;
      _lastDeliveryFilter = null;
      _secretFilter = null;
    });
  }

  Future<void> _fetch() async {
    _compactController.reset();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await context.read<WebhookApi>().listSubscriptions();
      if (!mounted) return;
      setState(() {
        _subs = r.subscriptions;
        _eventTypes = r.eventTypes;
        _encryptionConfigured = r.encryptionConfigured;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = e;
      });
    }
  }

  Future<void> _create() async {
    if (_creating) return;
    final result = await _editDialog();
    if (result == null || !mounted) return;
    setState(() => _creating = true);
    try {
      final created = await context.read<WebhookApi>().createSubscription(
        url: result.url,
        eventTypes: result.eventTypes,
        name: result.name.isEmpty ? null : result.name,
      );
      if (!mounted) return;
      setState(() {
        _subs = [created.subscription, ..._subs];
        _creating = false;
      });
      _compactController.reset();
      await _revealSecret(
        'Webhook created',
        created.subscription.webhookUrl,
        created.signingSecret,
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _creating = false);
      AppSnack.error(context, _errMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _creating = false);
      AppSnack.error(context, 'Could not create the webhook.');
    }
  }

  Future<void> _edit(WebhookSubscription w) async {
    if (_busyId != null) return;
    final result = await _editDialog(initial: w);
    if (result == null || !mounted) return;
    setState(() => _busyId = w.id);
    try {
      final updated = await context.read<WebhookApi>().patchSubscription(
        w.id,
        name: result.name.isEmpty ? null : result.name,
        url: result.url,
        eventTypes: result.eventTypes,
      );
      if (!mounted) return;
      setState(() {
        _subs = _subs.map((x) => x.id == updated.id ? updated : x).toList();
        _busyId = null;
      });
      _compactController.reset();
      AppSnack.success(context, 'Subscription updated.');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, _errMsg(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not update the webhook.');
    }
  }

  Future<void> _toggleActive(WebhookSubscription w, bool active) async {
    if (_busyId != null) return;
    if (!active) {
      final result = await showAppConfirm(
        context,
        title: 'Pause this webhook?',
        message:
            'We stop delivering events to this URL until you re-enable it. Already-queued deliveries pause too.',
        confirmLabel: 'Pause',
        danger: true,
      );
      if (!result.confirmed || !mounted) return;
    }
    setState(() => _busyId = w.id);
    try {
      final updated = await context.read<WebhookApi>().patchSubscription(
        w.id,
        isActive: active,
      );
      if (!mounted) return;
      setState(() {
        _subs = _subs.map((x) => x.id == updated.id ? updated : x).toList();
        _busyId = null;
      });
      _compactController.reset();
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(
        context,
        e is DioException ? _errMsg(e) : 'Could not update the webhook.',
      );
    }
  }

  Future<void> _rotate(WebhookSubscription w) async {
    if (_busyId != null) return;
    final result = await showAppConfirm(
      context,
      title: 'Rotate signing secret?',
      message:
          'A new secret is generated and shown once. Your endpoint must update to the NEW secret or signature checks will fail.',
      confirmLabel: 'Rotate secret',
      danger: true,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busyId = w.id);
    try {
      final rotated = await context.read<WebhookApi>().rotateSecret(w.id);
      if (!mounted) return;
      setState(() {
        _subs = _subs
            .map(
              (x) => x.id == rotated.subscription.id ? rotated.subscription : x,
            )
            .toList();
        _busyId = null;
      });
      _compactController.reset();
      await _revealSecret(
        'Secret rotated',
        rotated.subscription.webhookUrl,
        rotated.signingSecret,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(
        context,
        e is DioException ? _errMsg(e) : 'Could not rotate the secret.',
      );
    }
  }

  Future<void> _sendTest(WebhookSubscription w) async {
    if (_busyId != null) return;
    setState(() => _busyId = w.id);
    try {
      await context.read<WebhookApi>().sendTest(w.id);
      if (!mounted) return;
      setState(() => _busyId = null);
      _compactController.reset();
      AppSnack.success(
        context,
        'Test ping queued. Check the Deliveries tab in a moment.',
        title: 'Sent',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(
        context,
        e is DioException ? _errMsg(e) : 'Could not send the test ping.',
      );
    }
  }

  Future<void> _delete(WebhookSubscription w) async {
    if (_busyId != null) return;
    final result = await showAppConfirm(
      context,
      title: 'Delete this webhook?',
      message:
          'The endpoint stops receiving events immediately and its delivery history is removed. This cannot be undone.',
      confirmLabel: 'Delete',
      danger: true,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busyId = w.id);
    try {
      await context.read<WebhookApi>().removeSubscription(w.id);
      if (!mounted) return;
      setState(() {
        _subs = _subs.where((x) => x.id != w.id).toList();
        _busyId = null;
      });
      _compactController.reset();
      AppSnack.success(context, 'Webhook deleted.');
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(
        context,
        e is DioException ? _errMsg(e) : 'Could not delete the webhook.',
      );
    }
  }

  void _viewDeliveries(WebhookSubscription w) {
    context.push('/app/settings/webhook-deliveries?webhook=${w.id}');
  }

  Future<({String name, String url, List<String> eventTypes})?> _editDialog({
    WebhookSubscription? initial,
  }) {
    return showAppSideSheet<
      ({String name, String url, List<String> eventTypes})
    >(
      context,
      child: _SubscriptionDialog(initial: initial, eventTypes: _eventTypes),
    );
  }

  Future<void> _revealSecret(String title, String url, String secret) {
    return showAppFormDialog<void>(
      context,
      dismissible: false,
      child: _SecretRevealDialog(title: title, url: url, secret: secret),
    );
  }

  String _errMsg(DioException e) {
    if (e.response?.statusCode == 403 && e.response?.data is! Map) {
      return 'Only an admin can manage webhooks.';
    }
    final code = e.response?.data is Map
        ? (e.response?.data as Map)['error']?.toString()
        : null;
    return switch (code) {
      'encryption_not_configured' =>
        'The server is not set up to store secrets yet — please contact support.',
      'webhook_must_be_https' => 'The URL must use https://.',
      'webhook_private_address_blocked' =>
        'That URL points at a private/internal address and is not allowed.',
      'webhook_invalid_url' => 'That doesn\'t look like a valid URL.',
      'webhook_limit_reached' =>
        'You\'ve reached the maximum number of webhooks for your workspace.',
      'invalid_body' => 'Some details look wrong — please check and try again.',
      _ => 'Something went wrong. Please try again.',
    };
  }

  String _ago(DateTime? t) {
    if (t == null) return 'never';
    final d = DateTime.now().difference(t);
    if (d.inSeconds < 60) return 'just now';
    if (d.inMinutes < 60) return '${d.inMinutes} min ago';
    if (d.inHours < 24) return '${d.inHours} h ago';
    return '${d.inDays} d ago';
  }

  @override
  Widget build(BuildContext context) {
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Page gutter: the shared W4/W5 body contract (`D-401`), banded by
        // `anvBandFor` at the contract's 600 and 1024 edges — 28 across and 24
        // down at gap 16 from the tablet band up, 16 and 16 at gap 12 on a
        // phone. Figma Connections › Outbound webhooks Desktop `519:3402` /
        // DARK `519:3524`.
        //
        // This screen has a desktop frame and a dark twin but NO tablet or
        // mobile frame, so the phone row is the house convention rather than
        // frame-backed: the route genuinely renders on a phone inside the nav
        // shell, and every other adopted screen pads 16 there, so the mobile
        // widths are kept rather than skipped or invented differently.
        //
        // The banner used to sit flush against the window edge while the table
        // under it carried the shared table-shell inset and the card registry a
        // third number, so the notice, the column titles and the cards each
        // started at a different x on every band. It now lives in the page
        // header block, which spends the body's top pad and the section gap
        // beneath itself; everything under it opens at 0 and spends the bottom
        // pad.
        Padding(
          key: webhookSubscriptionsHeaderKey,
          padding: context.workforceHeaderPadding,
          // Approved W5 banner, above the table/compact branch so both show it.
          child: const AppInlineNotice(
            title:
                'Pausing an endpoint stops delivery attempts. The signing secret '
                'stays the same until you rotate it — rotating invalidates the old '
                'one immediately.',
            tone: AppInlineNoticeTone.warning,
          ),
        ),
        Expanded(child: _body()),
      ],
    );
    final compactBody =
        context.useCompactDataFilters && !_loading && _error == null
        ? Stack(
            children: [
              Positioned.fill(child: body),
              Positioned(
                right: AppSpacing.lg,
                bottom: AppSpacing.lg,
                child: FilterFab(
                  filters: _filterSpecs,
                  onClearAll: _clearFilters,
                  heroTag: widget.embedded
                      ? 'embedded-outbound-webhooks-filter-fab'
                      : 'outbound-webhooks-filter-fab',
                ),
              ),
            ],
          )
        : body;
    if (widget.embedded) return compactBody;
    return AppShell(
      activeNav: 'connected-webhooks',
      title: 'Outbound Webhooks',
      showBack: true,
      child: compactBody,
    );
  }

  Widget _body() {
    if (_loading) {
      return const BrandLoadingView(message: 'Loading your webhooks...');
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load your webhooks',
        message: 'Please check your connection and try again.',
        actionLabel: 'Retry',
        onAction: _fetch,
      );
    }
    if (context.useDataTable) return _tableRegistry();
    return _cardRegistry();
  }

  Widget _tableRegistry() {
    // The body gutter the header above already opened the page at. The header
    // spent the top pad, so this starts at 0 and closes with the bottom pad.
    final gutter = context.workforceBodyPadding;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!_encryptionConfigured)
          Padding(
            key: webhookSubscriptionsTableNoticeKey,
            // Same x as the table beneath it; the section gap separates them.
            padding: EdgeInsets.fromLTRB(
              gutter.left,
              0,
              gutter.right,
              context.workforceGap,
            ),
            child: _notice(
              Icons.info_outline_rounded,
              AppColors.primary,
              'Secret storage is not configured on the server yet (DB_ENCRYPTION_KEY). Creating a webhook becomes available once that is set.',
            ),
          ),
        Expanded(
          child: SingleChildScrollView(
            child: AppPagedDataTable<WebhookSubscription>(
              // The table shell owns the page gutter on this band.
              padding: gutter,
              naturalHeight: true,
              refreshKey: _registryRefreshKey,
              fetch: (page, limit) async {
                final subscriptions = _filteredSubscriptions;
                final start = (page - 1) * limit;
                return PagedResult<WebhookSubscription>(
                  start >= subscriptions.length
                      ? const []
                      : subscriptions.skip(start).take(limit).toList(),
                  subscriptions.length,
                );
              },
              controlBand: Row(
                children: [
                  Expanded(
                    child: AppSearchField(
                      controller: _search,
                      hintText: 'Search outbound webhooks',
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  AppButton(
                    label: _creating ? 'Creating…' : 'New webhook',
                    icon: Icons.add_rounded,
                    loading: _creating,
                    onPressed: !_encryptionConfigured || _creating
                        ? null
                        : _create,
                  ),
                ],
              ),
              columnFilters: {
                2: _filterSpecs[0],
                3: _filterSpecs[1],
                4: _filterSpecs[2],
                5: _filterSpecs[3],
              },
              columns: const [
                DataColumn(label: Text('NAME')),
                DataColumn(label: Text('ENDPOINT')),
                DataColumn(label: Text('EVENTS'), numeric: true),
                DataColumn(label: Text('LAST DELIVERY')),
                DataColumn(label: Text('SECRET')),
                DataColumn(label: Text('STATUS')),
                DataColumn(label: Text('ACTION')),
              ],
              minTableWidth: 1240,
              cellsBuilder: (context, subscription, _) => [
                DataCell(
                  Text(
                    subscription.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                DataCell(
                  Tooltip(
                    message: subscription.webhookUrl,
                    child: Text(
                      subscription.webhookUrl,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
                DataCell(
                  Align(
                    alignment: Alignment.centerRight,
                    child: Text('${subscription.eventTypes.length}'),
                  ),
                ),
                DataCell(Text(_ago(subscription.lastDeliveryAt))),
                DataCell(
                  AppChip(
                    label: subscription.hasSecret ? 'Configured' : 'Missing',
                    variant: subscription.hasSecret
                        ? AppChipVariant.info
                        : AppChipVariant.warning,
                    dense: true,
                  ),
                ),
                DataCell(
                  AppChip(
                    label: subscription.isActive ? 'Active' : 'Paused',
                    variant: subscription.isActive
                        ? AppChipVariant.success
                        : AppChipVariant.neutral,
                    dense: true,
                  ),
                ),
                DataCell(_tableActions(subscription)),
              ],
              emptyBuilder: (_) => _filteredEmpty(),
            ),
          ),
        ),
      ],
    );
  }

  /// Extra scroll room under the compact registry so the floating Filters
  /// button never sits on top of the last card. The contract's own bottom pad
  /// supplies the rest — on a phone 16 + 96 is exactly the 112 this list always
  /// reserved, so the clearance is preserved rather than re-invented.
  static const double _filterFabClearance = 96;

  Widget _cardRegistry() {
    final subscriptions = _filteredSubscriptions;
    // The scrolling registry spends the page gutter as its own scroll padding,
    // so the header block, the cards and the empty state all start at the one x
    // the banner above them opened. The header already spent the body's top
    // pad; the bottom adds the floating-Filters clearance on top of the
    // contract's own pad.
    final gutter = context.workforceBodyPadding;
    final listPadding = EdgeInsets.fromLTRB(
      gutter.left,
      gutter.top,
      gutter.right,
      gutter.bottom + _filterFabClearance,
    );
    final header = Padding(
      key: webhookSubscriptionsCardHeaderKey,
      // Horizontal inset comes from the list's scroll padding above; this only
      // owns the section gap down to the first card.
      padding: EdgeInsets.only(bottom: context.workforceGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _intro(),
          const SizedBox(height: AppSpacing.md),
          AppSearchField(
            controller: _search,
            hintText: 'Search outbound webhooks',
            onChanged: (_) => setState(() {}),
          ),
          if (!_encryptionConfigured) ...[
            const SizedBox(height: AppSpacing.md),
            _notice(
              Icons.info_outline_rounded,
              AppColors.primary,
              'Secret storage is not configured on the server yet (DB_ENCRYPTION_KEY). Creating a webhook becomes available once that is set.',
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: _creating ? 'Creating…' : 'New webhook',
            icon: Icons.add_rounded,
            loading: _creating,
            onPressed: !_encryptionConfigured || _creating ? null : _create,
          ),
        ],
      ),
    );

    if (subscriptions.isEmpty) {
      return RefreshIndicator(
        onRefresh: _fetch,
        child: ListView(
          key: webhookSubscriptionsBodyKey,
          physics: const AlwaysScrollableScrollPhysics(),
          padding: listPadding,
          children: [header, _filteredEmpty()],
        ),
      );
    }

    return InMemoryWindowedListView<WebhookSubscription>(
      key: webhookSubscriptionsBodyKey,
      controller: _compactController,
      refreshKey: _registryRefreshKey,
      items: subscriptions,
      header: header,
      onRefresh: _fetch,
      padding: listPadding,
      separatorHeight: AppSpacing.lg,
      itemBuilder: (_, subscription, _) => _card(subscription),
    );
  }

  Widget _filteredEmpty() {
    if (_subs.isEmpty) return _empty();
    return const EmptyState(
      embedded: true,
      title: 'No matching webhooks',
      message: 'Change the search or filters.',
    );
  }

  Widget _tableActions(WebhookSubscription subscription) {
    if (_busyId == subscription.id) {
      return const SizedBox.square(
        dimension: 22,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Webhook actions',
      onSelected: (action) {
        switch (action) {
          case 'edit':
            _edit(subscription);
          case 'deliveries':
            _viewDeliveries(subscription);
          case 'test':
            _sendTest(subscription);
          case 'rotate':
            _rotate(subscription);
          case 'toggle':
            _toggleActive(subscription, !subscription.isActive);
          case 'delete':
            _delete(subscription);
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'edit', child: Text('Edit events')),
        const PopupMenuItem(value: 'deliveries', child: Text('Deliveries')),
        const PopupMenuItem(value: 'test', child: Text('Send test')),
        const PopupMenuItem(value: 'rotate', child: Text('Rotate secret')),
        PopupMenuItem(
          value: 'toggle',
          child: Text(subscription.isActive ? 'Pause' : 'Resume'),
        ),
        const PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
      icon: const Icon(Icons.more_vert_rounded, size: 20),
    );
  }

  Widget _intro() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
    child: Text(
      'Get notified at your own server whenever something happens in your CRM. Subscribe a URL to '
      'event types (lead created, stage changed, task completed…); we POST a signed JSON payload to '
      'it and retry automatically if your endpoint is down.',
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 13,
        height: 1.5,
      ),
    ),
  );

  Widget _empty() => Padding(
    padding: const EdgeInsets.only(top: AppSpacing.xl),
    child: EmptyState(
      title: 'No webhooks yet',
      message:
          'Create your first outbound webhook to stream CRM events to your systems.',
      actionLabel: 'New webhook',
      onAction: !_encryptionConfigured ? null : _create,
    ),
  );

  Widget _card(WebhookSubscription w) {
    final colors = context.colors;
    final busy = _busyId == w.id;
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
              const Icon(
                Icons.webhook_outlined,
                color: AppColors.primary,
                size: 22,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      w.name,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'last delivery ${_ago(w.lastDeliveryAt)}${w.isActive ? '' : '  ·  paused'}',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (busy)
                const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Switch(
                  value: w.isActive,
                  onChanged: (v) => _toggleActive(w, v),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          AppCopyField(label: 'Endpoint URL', value: w.webhookUrl),
          const SizedBox(height: AppSpacing.xs),
          _label('Subscribed events'),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              for (final t in w.eventTypes)
                AppChip(label: t, variant: AppChipVariant.info, dense: true),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Edit events',
                  icon: Icons.tune_rounded,
                  variant: AppButtonVariant.secondary,
                  onPressed: busy ? null : () => _edit(w),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Deliveries',
                  icon: Icons.receipt_long_outlined,
                  variant: AppButtonVariant.tertiary,
                  onPressed: () => _viewDeliveries(w),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Send test',
                  icon: Icons.send_outlined,
                  variant: AppButtonVariant.tertiary,
                  onPressed: busy ? null : () => _sendTest(w),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Rotate secret',
                  icon: Icons.key_outlined,
                  variant: AppButtonVariant.tertiary,
                  onPressed: busy ? null : () => _rotate(w),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Delete',
                  icon: Icons.delete_outline_rounded,
                  variant: AppButtonVariant.tertiary,
                  onPressed: busy ? null : () => _delete(w),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _label(String t) => Text(
    t.toUpperCase(),
    style: TextStyle(
      color: context.colors.textSecondary,
      fontSize: 11,
      fontWeight: FontWeight.w700,
      letterSpacing: 0.3,
    ),
  );

  Widget _notice(IconData icon, Color color, String text) => Container(
    padding: const EdgeInsets.symmetric(
      horizontal: AppSpacing.md,
      vertical: AppSpacing.sm,
    ),
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.06),
      borderRadius: BorderRadius.circular(AppRadius.sm),
      border: Border.all(color: color.withValues(alpha: 0.14)),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              height: 1.45,
            ),
          ),
        ),
      ],
    ),
  );
}

/// Create / edit dialog — name, https URL, and the event-type multi-select (subscribe/unsubscribe).
class _SubscriptionDialog extends StatefulWidget {
  const _SubscriptionDialog({this.initial, required this.eventTypes});
  final WebhookSubscription? initial;
  final List<String> eventTypes;

  @override
  State<_SubscriptionDialog> createState() => _SubscriptionDialogState();
}

class _SubscriptionDialogState extends State<_SubscriptionDialog> {
  late final TextEditingController _name;
  late final TextEditingController _url;
  late final Set<String> _selected;
  String? _urlError;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController(text: widget.initial?.name ?? '');
    _url = TextEditingController(text: widget.initial?.webhookUrl ?? '');
    _selected = {...?widget.initial?.eventTypes};
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  void _submit() {
    final url = _url.text.trim();
    if (!url.startsWith('https://') || url.length < 12) {
      setState(() => _urlError = 'Enter an https:// URL');
      return;
    }
    if (_selected.isEmpty) {
      setState(() => _urlError = null);
      AppSnack.warning(context, 'Pick at least one event to subscribe to.');
      return;
    }
    Navigator.pop(context, (
      name: _name.text.trim(),
      url: url,
      eventTypes: _selected.toList()..sort(),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final isEdit = widget.initial != null;
    return AppSideSheetScaffold(
      title: isEdit ? 'Edit webhook' : 'New webhook',
      onClose: () => Navigator.of(context).pop(),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: const EdgeInsets.all(AppSpacing.xl),
        children: [
          AppTextField(
            controller: _name,
            label: 'Name',
            hint: 'e.g. Orders service',
            autofocus: !isEdit,
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _url,
            label: 'Endpoint URL',
            hint: 'https://…',
            keyboardType: TextInputType.url,
            errorText: _urlError,
          ),
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Subscribe to events',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w700,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          if (widget.eventTypes.isEmpty)
            Text(
              'No event types available.',
              style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
            )
          else
            for (final eventType in widget.eventTypes)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: _selected.contains(eventType),
                title: Text(
                  eventType,
                  style: TextStyle(color: colors.textPrimary, fontSize: 13),
                ),
                onChanged: (selected) => setState(() {
                  if (selected == true) {
                    _selected.add(eventType);
                  } else {
                    _selected.remove(eventType);
                  }
                }),
              ),
          const SizedBox(height: AppSpacing.xl),
        ],
      ),
      bottomNavigationBar: HrmsClayControlBar(
        safeBottom: true,
        fallbackBorderColor: colors.border,
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.tertiary,
                keepLabelOnMobile: true,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: isEdit ? 'Save' : 'Create',
                icon: isEdit ? Icons.save_outlined : Icons.add_rounded,
                keepLabelOnMobile: true,
                onPressed: _submit,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// One-time secret reveal — barrierDismissible:false; the Done button is gated on an "I've saved
/// this" checkbox so the secret can't be lost to an accidental tap-away.
class _SecretRevealDialog extends StatefulWidget {
  const _SecretRevealDialog({
    required this.title,
    required this.url,
    required this.secret,
  });
  final String title;
  final String url;
  final String secret;

  @override
  State<_SecretRevealDialog> createState() => _SecretRevealDialogState();
}

class _SecretRevealDialogState extends State<_SecretRevealDialog> {
  bool _saved = false;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.title,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            'Save the signing secret now — it is shown only ONCE and cannot be retrieved later. '
            'Verify each delivery by recomputing HMAC-SHA256 over "{t}.{rawBody}" and comparing the v1 hex.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 13,
              height: 1.45,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppCopyField(label: 'Endpoint URL', value: widget.url),
          AppCopyField(label: 'Signing secret', value: widget.secret),
          const SizedBox(height: AppSpacing.sm),
          InkWell(
            borderRadius: BorderRadius.circular(AppRadius.sm),
            onTap: () => setState(() => _saved = !_saved),
            child: Row(
              children: [
                Checkbox(
                  value: _saved,
                  onChanged: (value) => setState(() => _saved = value ?? false),
                ),
                Expanded(
                  child: Text(
                    "I've saved this secret",
                    style: TextStyle(color: colors.textPrimary, fontSize: 13),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppButton(
            label: 'Done',
            icon: Icons.check_rounded,
            fullWidth: true,
            keepLabelOnMobile: true,
            onPressed: _saved ? () => Navigator.of(context).pop() : null,
          ),
        ],
      ),
    );
  }
}
