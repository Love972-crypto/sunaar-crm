import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/lead_webhooks_api.dart';
import '../../state/integration_status_controller.dart';
import '../../widgets/app_button.dart';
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

/// The page-level header inset — the intro copy, the server notices and (on the
/// compact band) the search field, the New-webhook action and the empty state
/// all sit inside it.
///
/// On the data-table band it carries `context.workforceHeaderPadding` outright.
/// On the compact band the header scrolls WITH the cards, and the scroll view
/// under it already spends the contract's horizontal gutter on every row
/// including this one — so there the same key carries the vertical half only:
/// the body's top pad above and the section gap below. Either way the header
/// and the rows start at one x.
const Key leadWebhooksHeaderKey = ValueKey<String>('lead-webhooks-header');

/// What sits under that header at the SAME gutter
/// (`context.workforceBodyPadding`): on the data-table band a `Padding` around
/// the paged table, on the compact band the card list that spends the gutter in
/// its own scroll padding (plus the floating-filter clearance). Keyed so a body
/// that drifts off the header's x fails loudly.
const Key leadWebhooksBodyKey = ValueKey<String>('lead-webhooks-body');

/// Incoming Webhooks (Day 118) — admin creates a per-tenant endpoint, copies its URL into Zapier (or
/// any tool that can send a web request), and every lead it sends becomes a CRM lead (auto-assigned,
/// "Webhook" source chip). The URL key authenticates (no-code Zapier); an optional HMAC signing secret
/// can be required. Admin-tier only (route-guarded). The secret is shown ONCE on create/rotate.
class LeadWebhooksPage extends StatefulWidget {
  const LeadWebhooksPage({super.key, this.embedded = false});

  /// When true, render only the page body — the unified Webhooks hub supplies the
  /// AppShell + direction toggle. The standalone route keeps its own shell.
  final bool embedded;

  @override
  State<LeadWebhooksPage> createState() => _LeadWebhooksPageState();
}

class _LeadWebhooksPageState extends State<LeadWebhooksPage> {
  final _searchController = TextEditingController();
  final _tableController = PagedListController();
  final _windowController = InMemoryWindowController();

  static const int _pageSize = 50;

  bool _loading = true;
  bool _creating = false;
  String?
  _busyId; // id of the webhook whose action (toggle/rotate/test/delete) is in flight
  List<LeadWebhook> _webhooks = const [];
  bool _notMigrated = false;
  bool _encryptionConfigured = true;
  Object? _error;
  String _search = '';
  String? _lastReceivedFilter;
  String? _signedRequestFilter;
  String? _statusFilter;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _tableController.dispose();
    _windowController.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await context.read<LeadWebhooksApi>().list();
      if (!mounted) return;
      setState(() {
        _webhooks = r.webhooks;
        _notMigrated = r.notMigrated;
        _encryptionConfigured = r.encryptionConfigured;
        _loading = false;
      });
      _windowController.reset();
      _tableController.refresh();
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
    final name = await _askName();
    if (name == null || !mounted) return;
    setState(() => _creating = true);
    try {
      final created = await context.read<LeadWebhooksApi>().create(
        name: name.isEmpty ? null : name,
      );
      if (!mounted) return;
      setState(() {
        _webhooks = [created.webhook, ..._webhooks];
        _creating = false;
      });
      _windowController.reset();
      _tableController.refresh();
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
      await _revealSecret(
        'Webhook created',
        created.webhook.url,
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

  Future<void> _rotate(LeadWebhook w) async {
    if (_busyId != null) return;
    final result = await showAppConfirm(
      context,
      title: 'Rotate signing secret?',
      message:
          'A new secret is generated and shown once. Any system using the OLD secret (with HMAC required) will stop verifying until you update it.',
      confirmLabel: 'Rotate secret',
      danger: true,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busyId = w.id);
    try {
      final rotated = await context.read<LeadWebhooksApi>().rotate(w.id);
      if (!mounted) return;
      setState(() {
        _webhooks = _webhooks
            .map((x) => x.id == rotated.webhook.id ? rotated.webhook : x)
            .toList();
        _busyId = null;
      });
      _windowController.reset();
      _tableController.refresh();
      await _revealSecret(
        'Secret rotated',
        rotated.webhook.url,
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

  Future<void> _toggleActive(LeadWebhook w, bool active) async {
    if (_busyId != null) return;
    if (!active) {
      final result = await showAppConfirm(
        context,
        title: 'Disable this webhook?',
        message:
            'Any external system still sending to this URL will get a 404 and leads will stop flowing in. Leads already captured stay in your CRM. You can re-enable it any time.',
        confirmLabel: 'Disable',
        danger: true,
      );
      if (!result.confirmed || !mounted) return;
    }
    await _patch(w, isActive: active);
  }

  Future<void> _toggleSignature(LeadWebhook w, bool require) async {
    await _patch(w, requireSignature: require);
  }

  Future<void> _patch(
    LeadWebhook w, {
    bool? isActive,
    bool? requireSignature,
  }) async {
    if (_busyId != null) return;
    setState(() => _busyId = w.id);
    try {
      final updated = await context.read<LeadWebhooksApi>().patch(
        w.id,
        isActive: isActive,
        requireSignature: requireSignature,
      );
      if (!mounted) return;
      setState(() {
        _webhooks = _webhooks
            .map((x) => x.id == updated.id ? updated : x)
            .toList();
        _busyId = null;
      });
      _windowController.reset();
      _tableController.refresh();
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      final code = e.response?.data is Map
          ? (e.response?.data as Map)['error']?.toString()
          : null;
      if (code == 'no_secret') {
        AppSnack.warning(
          context,
          'Rotate the webhook to generate a signing secret before requiring a signature.',
        );
      } else {
        AppSnack.error(context, _errMsg(e));
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(context, 'Could not update the webhook.');
    }
  }

  Future<void> _sendTest(LeadWebhook w) async {
    if (_busyId != null) return;
    setState(() => _busyId = w.id);
    try {
      final r = await context.read<LeadWebhooksApi>().sendTest(w.id);
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.success(
        context,
        'Test lead sent (${r.status}). Look for "Test Lead (webhook)" in your Leads inbox.',
        title: 'It works',
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(
        context,
        e is DioException ? _errMsg(e) : 'Could not send the test lead.',
      );
    }
  }

  Future<void> _delete(LeadWebhook w) async {
    if (_busyId != null) return;
    final result = await showAppConfirm(
      context,
      title: 'Delete this webhook?',
      message:
          'The URL stops working immediately and cannot be restored. Leads already captured stay in your CRM. Any external system still sending to it will get a 404.',
      confirmLabel: 'Continue',
      danger: true,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busyId = w.id);
    try {
      await context.read<LeadWebhooksApi>().remove(w.id);
      if (!mounted) return;
      setState(() {
        _webhooks = _webhooks.where((x) => x.id != w.id).toList();
        _busyId = null;
      });
      _windowController.reset();
      _tableController.refresh();
      AppSnack.success(context, 'Webhook deleted.');
      context.read<IntegrationStatusController?>()?.refresh(silent: true);
    } catch (e) {
      if (!mounted) return;
      setState(() => _busyId = null);
      AppSnack.error(
        context,
        e is DioException ? _errMsg(e) : 'Could not delete the webhook.',
      );
    }
  }

  Future<String?> _askName() =>
      showAppFormDialog<String>(context, child: const _NewLeadWebhookDialog());
  Future<void> _revealSecret(String title, String url, String secret) {
    return showAppFormDialog<void>(
      context,
      dismissible:
          false, // the secret is shown once — don't let an accidental tap-away lose it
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
      'not_migrated' =>
        'The webhook backend is not enabled on the server yet (a pending update).',
      'no_secret' => 'Rotate the webhook to generate a signing secret first.',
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
    final Widget body = _loading
        ? const Center(
            child: BrandLoadingView(message: 'Loading your webhooks...'),
          )
        : _error != null
        ? EmptyState(
            icon: Icons.cloud_off_outlined,
            title: 'Could not load your webhooks',
            message: 'Please check your connection and try again.',
            actionLabel: 'Retry',
            onAction: _fetch,
          )
        : _loadedBody();
    final filteredBody =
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
                      ? 'embedded-inbound-webhooks-filter-fab'
                      : 'inbound-webhooks-filter-fab',
                ),
              ),
            ],
          )
        : body;
    return widget.embedded
        ? filteredBody
        : AppShell(
            activeNav: 'connected-webhooks',
            title: 'Inbound Lead Webhooks',
            child: filteredBody,
          );
  }

  List<LeadWebhook> get _filteredWebhooks {
    final query = _search.trim().toLowerCase();
    final now = DateTime.now();
    return _webhooks
        .where((webhook) {
          final matchesQuery =
              query.isEmpty ||
              webhook.name.toLowerCase().contains(query) ||
              webhook.url.toLowerCase().contains(query) ||
              webhook.publicKey.toLowerCase().contains(query);
          final matchesSignedRequest = switch (_signedRequestFilter) {
            'required' => webhook.requireSignature,
            'optional' => !webhook.requireSignature,
            _ => true,
          };
          final matchesStatus = switch (_statusFilter) {
            'active' => webhook.isActive,
            'paused' => !webhook.isActive,
            _ => true,
          };
          return matchesQuery &&
              matchesSignedRequest &&
              matchesStatus &&
              _matchesLastReceived(webhook.lastReceivedAt, now);
        })
        .toList(growable: false);
  }

  bool _matchesLastReceived(DateTime? lastReceivedAt, DateTime now) {
    if (_lastReceivedFilter == 'never') return lastReceivedAt == null;
    if (lastReceivedAt == null) return _lastReceivedFilter == null;
    final age = now.difference(lastReceivedAt.toLocal());
    return switch (_lastReceivedFilter) {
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
      label: 'Last received',
      allLabel: 'Any received age',
      icon: Icons.schedule_rounded,
      value: _lastReceivedFilter,
      options: const [
        AppSearchableItem<String?>('last_24h', 'Last 24 hours'),
        AppSearchableItem<String?>('last_7d', '1 to 7 days ago'),
        AppSearchableItem<String?>('last_30d', '8 to 30 days ago'),
        AppSearchableItem<String?>('older', 'More than 30 days ago'),
        AppSearchableItem<String?>('never', 'Never received'),
      ],
      onChanged: (value) {
        setState(() => _lastReceivedFilter = value);
        _windowController.reset();
      },
    ),
    FilterSpec(
      label: 'Signed request',
      allLabel: 'Any signature requirement',
      icon: Icons.verified_user_outlined,
      value: _signedRequestFilter,
      options: const [
        AppSearchableItem<String?>('required', 'Required'),
        AppSearchableItem<String?>('optional', 'Optional'),
      ],
      onChanged: (value) {
        setState(() => _signedRequestFilter = value);
        _windowController.reset();
      },
    ),
    FilterSpec(
      label: 'Status',
      allLabel: 'All statuses',
      icon: Icons.toggle_on_outlined,
      value: _statusFilter,
      options: const [
        AppSearchableItem<String?>('active', 'Active'),
        AppSearchableItem<String?>('paused', 'Paused'),
      ],
      onChanged: (value) {
        setState(() => _statusFilter = value);
        _windowController.reset();
      },
    ),
  ];

  bool get _hasActiveFilters =>
      _lastReceivedFilter != null ||
      _signedRequestFilter != null ||
      _statusFilter != null;

  String get _registryRefreshKey => [
    _search,
    _lastReceivedFilter ?? '',
    _signedRequestFilter ?? '',
    _statusFilter ?? '',
    for (final webhook in _webhooks)
      '${webhook.id}:${webhook.name}:${webhook.url}:${webhook.publicKey}:'
          '${webhook.deliveryCount}:'
          '${webhook.lastReceivedAt?.toIso8601String() ?? ''}:'
          '${webhook.requireSignature}:${webhook.isActive}',
  ].join('|');

  void _onSearchChanged(String value) {
    setState(() => _search = value);
    _windowController.reset();
  }

  void _clearSearch() {
    _searchController.clear();
    setState(() => _search = '');
    _windowController.reset();
  }

  void _clearFilters() {
    if (!_hasActiveFilters) return;
    setState(() {
      _lastReceivedFilter = null;
      _signedRequestFilter = null;
      _statusFilter = null;
    });
    _windowController.reset();
  }

  void _clearFiltersAndSearch() {
    _searchController.clear();
    setState(() {
      _search = '';
      _lastReceivedFilter = null;
      _signedRequestFilter = null;
      _statusFilter = null;
    });
    _windowController.reset();
  }

  Widget _loadedBody() {
    return context.useDataTable ? _desktopRegistry() : _compactRegistry();
  }

  /// Extra scroll room under the last card so the floating Filters button never
  /// sits on top of it — the same clearance the sibling registries use. The
  /// contract's own bottom pad supplies the rest, so on a phone the total is
  /// unchanged from what this page shipped.
  static const double _filterFabClearance = 96;

  Widget _compactRegistry() {
    final rows = _filteredWebhooks;
    // The page gutter, kept INSIDE the scroll view so the cards scroll under
    // the top edge rather than being clipped short of it. The header block
    // below is the first row of this list and spends the top pad and the
    // section gap itself, so this opens at 0.
    final body = context.workforceBodyPadding;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: InMemoryWindowedListView<LeadWebhook>(
          key: leadWebhooksBodyKey,
          items: rows,
          pageSize: _pageSize,
          controller: _windowController,
          refreshKey: _registryRefreshKey,
          onRefresh: _fetch,
          padding: EdgeInsets.fromLTRB(
            body.left,
            body.top,
            body.right,
            body.bottom + _filterFabClearance,
          ),
          header: _compactRegistryHeader(rows.isEmpty),
          itemBuilder: (_, webhook, _) => _card(webhook),
        ),
      ),
    );
  }

  Widget _compactRegistryHeader(bool isEmpty) {
    // The scroll view around this header already spends the contract's
    // horizontal gutter on every row, so the header adds only the vertical
    // half of `context.workforceHeaderPadding` — the body's top pad above it
    // and the section gap below it.
    final header = context.workforceHeaderPadding;
    return Padding(
      key: leadWebhooksHeaderKey,
      padding: EdgeInsets.only(top: header.top, bottom: header.bottom),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _intro(),
          const SizedBox(height: AppSpacing.lg),
          ..._notices(),
          AppSearchField(
            controller: _searchController,
            hintText: 'Search inbound webhooks',
            onChanged: _onSearchChanged,
          ),
          const SizedBox(height: AppSpacing.md),
          AppButton(
            label: _creating ? 'Creating…' : 'New webhook',
            icon: Icons.add_rounded,
            loading: _creating,
            onPressed: (_notMigrated || !_encryptionConfigured)
                ? null
                : _create,
          ),
          if (isEmpty) ...[const SizedBox(height: AppSpacing.lg), _empty()],
        ],
      ),
    );
  }

  List<Widget> _notices() => [
    if (_notMigrated) ...[
      _notice(
        Icons.warning_amber_rounded,
        AppColors.warning,
        'The webhook backend is not enabled on the server yet. Once the update is applied, you can create one here.',
      ),
      const SizedBox(height: AppSpacing.lg),
    ],
    if (!_encryptionConfigured) ...[
      _notice(
        Icons.info_outline_rounded,
        AppColors.primary,
        'Secret storage is not configured on the server yet (DB_ENCRYPTION_KEY). Creating a webhook becomes available once that is set.',
      ),
      const SizedBox(height: AppSpacing.lg),
    ],
  ];

  Widget _desktopRegistry() {
    final filters = _filterSpecs;
    return ListView(
      children: [
        // The page gutter is the shared W4/W5 body contract, banded at 600 and
        // 1024 for 28 / 28 / 16 across and 24 / 24 / 16 down. What it replaces
        // was a flat spacing-scale constant here and NO page gutter at all on
        // the table below, so the intro copy and the column titles started at
        // different x on every band. (The superseded expression is deliberately
        // not quoted: a source-text guard grepping for a forbidden token
        // matches the comment explaining its absence just as happily as real
        // code.) The header owns the body's top pad and the section gap below
        // itself; the body under it opens at 0 and spends the bottom pad.
        //
        // Figma Connections › Inbound lead webhooks — Desktop `519:3892` /
        // DARK `519:4014`. There is no tablet or mobile frame for this screen,
        // so the mobile row (16 / 16 / 12) is the house convention every other
        // adopted body already uses rather than a frame-backed number — and the
        // app genuinely renders this route on a phone inside the nav shell, so
        // the phone widths are asserted, not skipped.
        Padding(
          key: leadWebhooksHeaderKey,
          padding: context.workforceHeaderPadding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [_intro(), ..._notices()],
          ),
        ),
        Padding(
          key: leadWebhooksBodyKey,
          padding: context.workforceBodyPadding,
          child: AppPagedDataTable<LeadWebhook>(
            controller: _tableController,
            refreshKey: _registryRefreshKey,
            pageSize: _pageSize,
            naturalHeight: true,
            minTableWidth: 1220,
            fetch: (page, limit) async {
              final rows = _filteredWebhooks;
              final start = (page - 1) * limit;
              final items = start >= rows.length
                  ? const <LeadWebhook>[]
                  : rows.sublist(start, (start + limit).clamp(0, rows.length));
              return PagedResult<LeadWebhook>(items, rows.length);
            },
            controlBand: Row(
              children: [
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 560),
                    child: AppSearchField(
                      controller: _searchController,
                      hintText: 'Search inbound webhooks',
                      onChanged: _onSearchChanged,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                AppButton(
                  label: _creating ? 'Creating…' : 'New webhook',
                  icon: Icons.add_rounded,
                  loading: _creating,
                  onPressed: (_notMigrated || !_encryptionConfigured)
                      ? null
                      : _create,
                ),
              ],
            ),
            emptyBuilder: (_) => _empty(embedded: true),
            columnFilters: {3: filters[0], 4: filters[1], 5: filters[2]},
            columns: const [
              DataColumn(label: Text('NAME')),
              DataColumn(label: Text('WEBHOOK URL')),
              DataColumn(label: Text('RECEIVED'), numeric: true),
              DataColumn(label: Text('LAST RECEIVED')),
              DataColumn(label: Text('SIGNED REQUEST')),
              DataColumn(label: Text('STATUS')),
              DataColumn(label: Text('ACTION')),
            ],
            cellsBuilder: (context, webhook, _) => [
              DataCell(
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 190),
                  child: Text(
                    webhook.name,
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
              DataCell(_urlCell(webhook)),
              DataCell(Text('${webhook.deliveryCount}')),
              DataCell(Text(_ago(webhook.lastReceivedAt))),
              DataCell(_signatureToggle(webhook)),
              DataCell(_activeToggle(webhook)),
              DataCell(_tableActions(webhook)),
            ],
          ),
        ),
      ],
    );
  }

  Widget _urlCell(LeadWebhook webhook) {
    return SizedBox(
      width: 300,
      child: Row(
        children: [
          Expanded(
            child: Text(
              webhook.url,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          AppCopyIconButton(label: 'webhook URL', value: webhook.url),
        ],
      ),
    );
  }

  Widget _tableActions(LeadWebhook webhook) {
    if (_busyId == webhook.id) {
      return const SizedBox.square(
        dimension: 20,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    return PopupMenuButton<String>(
      tooltip: 'Webhook actions',
      position: PopupMenuPosition.under,
      onSelected: (value) {
        if (value == 'test') _sendTest(webhook);
        if (value == 'rotate') _rotate(webhook);
        if (value == 'delete') _delete(webhook);
      },
      itemBuilder: (_) => [
        const PopupMenuItem(value: 'test', child: Text('Send test lead')),
        PopupMenuItem(
          value: 'rotate',
          child: Text(webhook.hasSecret ? 'Rotate secret' : 'Generate secret'),
        ),
        const PopupMenuItem(value: 'delete', child: Text('Delete')),
      ],
      child: const Icon(Icons.more_vert_rounded, size: 20),
    );
  }

  Widget _signatureToggle(LeadWebhook webhook) {
    final busy = _busyId == webhook.id;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Switch(
          value: webhook.requireSignature,
          onChanged: busy ? null : (value) => _toggleSignature(webhook, value),
        ),
        Text(webhook.requireSignature ? 'Required' : 'Optional'),
      ],
    );
  }

  Widget _activeToggle(LeadWebhook webhook) {
    final busy = _busyId == webhook.id;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Switch(
          value: webhook.isActive,
          onChanged: busy ? null : (value) => _toggleActive(webhook, value),
        ),
        Text(webhook.isActive ? 'Active' : 'Paused'),
      ],
    );
  }

  Widget _intro() => Padding(
    padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xs),
    child: Text(
      'Connect Zapier, a landing-page builder, or any tool that can send a web request. Create an inbound lead webhook, '
      'copy its URL into your tool, and every lead it sends becomes a CRM lead — auto-assigned, with a "Webhook" tag.',
      style: TextStyle(
        color: context.colors.textSecondary,
        fontSize: 13,
        height: 1.5,
      ),
    ),
  );

  Widget _empty({bool embedded = false}) {
    final hasSearch = _search.trim().isNotEmpty;
    final isGenuinelyEmpty = _webhooks.isEmpty;
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xl),
      child: EmptyState(
        embedded: embedded,
        title: isGenuinelyEmpty
            ? 'No inbound lead webhooks yet'
            : 'No matching inbound webhooks',
        message: isGenuinelyEmpty
            ? 'Create your first inbound webhook to pipe leads in from Zapier or any external tool.'
            : 'Change the search or filters.',
        actionLabel: isGenuinelyEmpty
            ? 'New inbound webhook'
            : hasSearch && _hasActiveFilters
            ? 'Clear filters & search'
            : hasSearch
            ? 'Clear search'
            : 'Clear filters',
        onAction: isGenuinelyEmpty
            ? !_notMigrated && _encryptionConfigured
                  ? _create
                  : null
            : hasSearch && _hasActiveFilters
            ? _clearFiltersAndSearch
            : hasSearch
            ? _clearSearch
            : _clearFilters,
      ),
    );
  }

  Widget _card(LeadWebhook w) {
    final colors = context.colors;
    final busy = _busyId == w.id;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Material(
        color: Colors.transparent,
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
                        '${w.deliveryCount} received · last ${_ago(w.lastReceivedAt)}${w.isActive ? '' : '  ·  paused'}',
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
            AppCopyField(
              label: 'Webhook URL',
              value: w.url,
              copiedMessage: w.requireSignature
                  ? 'Webhook URL copied.'
                  : 'Webhook URL copied — keep it private (anyone with this link can add leads).',
            ),
            AppButton(
              label: 'Send test lead',
              icon: Icons.send_outlined,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              onPressed: busy ? null : () => _sendTest(w),
            ),
            const SizedBox(height: AppSpacing.md),
            _howTo(w, colors),
            const SizedBox(height: AppSpacing.md),
            // Require-signature (HMAC) toggle.
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Require a signed request (HMAC)',
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontWeight: FontWeight.w600,
                          fontSize: 13,
                        ),
                      ),
                      Text(
                        w.hasSecret
                            ? 'On = senders must sign with the secret (needs a Zapier Code step). Off = the URL alone authenticates.'
                            : 'Rotate to generate a signing secret first.',
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 11.5,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
                Switch(
                  value: w.requireSignature,
                  onChanged: busy ? null : (v) => _toggleSignature(w, v),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: w.hasSecret ? 'Rotate secret' : 'Generate secret',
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
      ),
    );
  }

  Widget _howTo(LeadWebhook w, AppPalette colors) {
    return Theme(
      data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
      child: ExpansionTile(
        tilePadding: EdgeInsets.zero,
        childrenPadding: const EdgeInsets.only(bottom: AppSpacing.sm),
        leading: const Icon(
          Icons.help_outline_rounded,
          size: 20,
          color: AppColors.primary,
        ),
        title: Text(
          'How to use',
          style: TextStyle(
            color: colors.textPrimary,
            fontWeight: FontWeight.w700,
            fontSize: 13.5,
          ),
        ),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Text(
              'Point your tool to send an HTTP POST of the lead as JSON to the URL above. Common keys '
              '(name / full_name, phone / mobile, email, city) are recognised automatically. Example body:',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                height: 1.4,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          _mono(
            'POST ${w.url}\n\n{\n  "name": "Jane Doe",\n  "phone": "+919876543210",\n  "email": "jane@example.com",\n  "city": "Pune",\n  "utm_source": "facebook"\n}',
            colors,
            maxHeight: 170,
          ),
        ],
      ),
    );
  }

  Widget _mono(String text, AppPalette colors, {double maxHeight = 120}) =>
      Container(
        width: double.infinity,
        constraints: BoxConstraints(maxHeight: maxHeight),
        padding: const EdgeInsets.all(AppSpacing.md),
        decoration: BoxDecoration(
          color: colors.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(color: colors.border),
        ),
        child: SingleChildScrollView(
          child: SelectableText(
            text,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 11.5,
              fontFamily: 'monospace',
              height: 1.4,
            ),
          ),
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

class _NewLeadWebhookDialog extends StatefulWidget {
  const _NewLeadWebhookDialog();

  @override
  State<_NewLeadWebhookDialog> createState() => _NewLeadWebhookDialogState();
}

class _NewLeadWebhookDialogState extends State<_NewLeadWebhookDialog> {
  final _name = TextEditingController();
  bool _acknowledged = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'New webhook',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                AppTextField(
                  controller: _name,
                  label: 'Name',
                  hint: 'e.g. Zapier — Facebook leads',
                  autofocus: true,
                ),
                const SizedBox(height: AppSpacing.md),
                InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  onTap: () => setState(() => _acknowledged = !_acknowledged),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      vertical: AppSpacing.xs,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Checkbox(
                          value: _acknowledged,
                          onChanged: (value) =>
                              setState(() => _acknowledged = value ?? false),
                        ),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(top: AppSpacing.sm),
                            child: Text(
                              'I confirm we have a lawful basis (consent or a legitimate business relationship) to contact the leads piped in. They sync WITHOUT WhatsApp marketing consent until they opt in.',
                              style: TextStyle(
                                color: colors.textSecondary,
                                fontSize: 12.5,
                                height: 1.4,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        HrmsClayControlBar(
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
                  label: 'Create',
                  icon: Icons.add_rounded,
                  keepLabelOnMobile: true,
                  onPressed: _acknowledged
                      ? () => Navigator.of(context).pop(_name.text.trim())
                      : null,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// One-time secret reveal — barrierDismissible:false; the Done button is gated on an "I've saved this"
/// checkbox so the secret can't be lost to an accidental tap-away (it cannot be retrieved later).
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
            '(You can rotate to generate a new one if you lose it.)',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 13,
              height: 1.45,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppCopyField(label: 'Webhook URL', value: widget.url),
          AppCopyField(label: 'Signing secret (HMAC)', value: widget.secret),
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
