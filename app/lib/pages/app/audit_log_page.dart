import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/audit_log_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/page_header.dart';
import '../../widgets/paged_list_view.dart';
import 'app_shell.dart';

/// The page-level header inset — the banner, the title block and the Export
/// action all sit inside it, at `context.workforceHeaderPadding` (`D-401`;
/// Audit log Desktop `3906:12372` / DARK `103:2481`, Tablet `101:1598`,
/// Mobile `102:2087` / DARK `103:3458`). Keyed so a widget test can read the
/// inset instead of eyeballing it.
const Key auditLogHeaderKey = ValueKey<String>('audit-log-header');

/// What sits under that header at the SAME gutter
/// (`context.workforceBodyPadding`): on the data-table band a `Padding` around
/// the paged table, on the compact band the card `ListView` that spends the
/// gutter in its own scroll padding (plus the floating-filter clearance). Keyed
/// so a body that drifts off the header's x fails loudly.
const Key auditLogBodyKey = ValueKey<String>('audit-log-body');

/// Audit Log (Day 139 · Sprint 28). A read-only, admin-only view over the domain-event ledger —
/// who did what, when, to which entity. Filterable by user, date range, action (event type) and
/// entity type, with a CSV export (the server builds the full filtered file, BOM-prefixed for
/// Excel). Admin-tier only (route-guarded). Desktop uses exact server paging;
/// compact cards retain cursor loading.
class AuditLogPage extends StatefulWidget {
  const AuditLogPage({super.key, this.activeNav = 'audit-log'});

  final String activeNav;

  @override
  State<AuditLogPage> createState() => _AuditLogPageState();
}

class _AuditLogPageState extends State<AuditLogPage> {
  // The stable set of domain event types (mirrors the backend's DOMAIN_EVENT_TYPES).
  static const _knownActions = [
    'customer.created',
    'customer.stage_changed',
    'customer.assigned',
    'task.created',
    'task.completed',
    'attendance.punched_in',
    'attendance.punched_out',
    'customer.birthday',
    'customer.anniversary',
    'customer.idle',
    'customer.erased',
    'customer.parental_consent_verified',
    'asset.schema_published',
    'asset.created',
    'asset.stock_adjusted',
    'asset.retired',
    'asset.issued',
    'asset.acknowledged',
    'asset.returned',
    'asset.transferred',
    'asset.replaced',
    'asset.request_created',
    'asset.request_cancelled',
    'asset.request_decided',
    'asset.request_fulfilled',
    'asset.recovery_proposed',
    'asset.recovery_employee_responded',
    'asset.recovery_decided',
  ];
  static const _entityTypes = [
    'customer',
    'task',
    'attendance',
    'asset',
    'asset_assignment',
    'asset_request',
    'asset_recovery',
    'asset_type',
  ];

  bool _loading = true;
  bool _loadingMore = false;
  bool _exporting = false;
  List<AuditLogEntry> _items = const [];
  String? _nextCursor;
  Object? _error;
  // Exact filtered total from the desktop server-paged table (header pill).
  int _total = 0;

  // Filters
  String _entityType = 'all';
  String? _action;
  String? _userId;
  DateTimeRange? _range;
  final PagedListController _tableController = PagedListController();
  bool? _lastDataTableMode;
  int _compactRequestGeneration = 0;
  // id → display label, accumulated across loads so the user dropdown never shrinks under filtering.
  final Map<String, String> _actors = {};

  AuditLogFilters get _filters => AuditLogFilters(
    user: _userId,
    action: _action,
    entityType: _entityType == 'all' ? null : _entityType,
    from: _range?.start,
    to: _range?.end,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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
  void dispose() {
    _tableController.dispose();
    super.dispose();
  }

  void _absorbActors(List<AuditLogEntry> entries) {
    for (final e in entries) {
      if (e.actorUserId != null && e.actorUserId!.isNotEmpty) {
        _actors[e.actorUserId!] = e.actorName ?? e.actorEmail ?? e.actorUserId!;
      }
    }
  }

  Future<void> _fetch() async {
    final generation = ++_compactRequestGeneration;
    setState(() {
      _loading = true;
      _loadingMore = false;
      _error = null;
    });
    try {
      final r = await context.read<AuditLogApi>().list(filters: _filters);
      if (!mounted || generation != _compactRequestGeneration) return;
      _absorbActors(r.entries);
      setState(() {
        _items = r.entries;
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
      final r = await context.read<AuditLogApi>().list(
        filters: _filters,
        cursor: requestedCursor,
      );
      if (!mounted ||
          generation != _compactRequestGeneration ||
          requestedCursor != _nextCursor) {
        return;
      }
      _absorbActors(r.entries);
      setState(() {
        _items = [..._items, ...r.entries];
        _nextCursor = r.nextCursor;
        _loadingMore = false;
      });
    } catch (_) {
      if (!mounted || generation != _compactRequestGeneration) return;
      setState(() => _loadingMore = false);
      AppSnack.error(context, 'Could not load more.');
    }
  }

  void _setEntity(String e) {
    if (e == _entityType) return;
    _mutateFilters(() => _entityType = e);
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

  /// True when any server-side filter narrows the ledger — drives the honest
  /// filtered-empty copy (§6.9: filtered-empty ≠ genuine-empty).
  bool get _constrained =>
      _action != null ||
      _userId != null ||
      _entityType != 'all' ||
      _range != null;

  List<FilterSpec> get _filterSpecs {
    final actorEntries = _actors.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));
    return [
      FilterSpec(
        label: 'Action',
        allLabel: 'Any action',
        value: _action,
        icon: Icons.bolt_outlined,
        options: [
          for (final action in _knownActions) AppSearchableItem(action, action),
        ],
        onChanged: (value) => _mutateFilters(() => _action = value),
      ),
      FilterSpec(
        label: 'User',
        allLabel: 'Any user',
        value: _userId,
        icon: Icons.person_outline_rounded,
        options: [
          for (final actor in actorEntries)
            AppSearchableItem(actor.key, actor.value),
        ],
        onChanged: (value) => _mutateFilters(() => _userId = value),
      ),
      FilterSpec(
        label: 'Entity type',
        allLabel: 'All entity types',
        value: _entityType == 'all' ? null : _entityType,
        icon: Icons.category_outlined,
        options: [
          for (final entity in _entityTypes)
            AppSearchableItem(entity, _titleCase(entity)),
        ],
        onChanged: (value) => _setEntity(value ?? 'all'),
      ),
      FilterSpec(
        label: 'Date range',
        allLabel: 'Any date',
        value: _range == null ? null : 'current',
        icon: Icons.date_range_rounded,
        options: [
          if (_range != null)
            AppSearchableItem(
              'current',
              '${_fmtDay(_range!.start)} - ${_fmtDay(_range!.end)}',
            ),
          const AppSearchableItem('today', 'Today'),
          const AppSearchableItem('last7', 'Last 7 days'),
          const AppSearchableItem('last30', 'Last 30 days'),
          const AppSearchableItem('custom', 'Choose date range...'),
        ],
        onChanged: _applyDateFilter,
      ),
    ];
  }

  Future<void> _applyDateFilter(String? value) async {
    if (value == 'custom') {
      final now = DateTime.now();
      final picked = await showBrandDateRange(
        context,
        firstDate: DateTime(now.year - 3),
        lastDate: now,
        initial: _range,
        title: 'Date range',
      );
      if (picked == null || !mounted) return;
      _mutateFilters(() {
        _range = DateTimeRange(
          start: DateTime(
            picked.start.year,
            picked.start.month,
            picked.start.day,
          ),
          end: DateTime(
            picked.end.year,
            picked.end.month,
            picked.end.day,
            23,
            59,
            59,
          ),
        );
      });
      return;
    }

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    _mutateFilters(() {
      _range = switch (value) {
        'today' => DateTimeRange(
          start: today,
          end: today
              .add(const Duration(days: 1))
              .subtract(const Duration(seconds: 1)),
        ),
        'last7' => DateTimeRange(
          start: today.subtract(const Duration(days: 6)),
          end: today
              .add(const Duration(days: 1))
              .subtract(const Duration(seconds: 1)),
        ),
        'last30' => DateTimeRange(
          start: today.subtract(const Duration(days: 29)),
          end: today
              .add(const Duration(days: 1))
              .subtract(const Duration(seconds: 1)),
        ),
        'current' => _range,
        _ => null,
      };
    });
  }

  void _clearAllFilters() {
    _mutateFilters(() {
      _action = null;
      _userId = null;
      _entityType = 'all';
      _range = null;
    });
  }

  Future<PagedResult<AuditLogEntry>> _fetchPage(int page, int limit) async {
    final result = await context.read<AuditLogApi>().listPage(
      filters: _filters,
      page: page,
      limit: limit,
    );
    if (mounted) {
      _absorbActors(result.items);
      setState(() {});
    }
    return result;
  }

  Future<void> _refreshDesktop() async {
    _tableController.refresh();
    await Future<void>.delayed(Duration.zero);
  }

  Future<void> _exportCsv() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final result = await context.read<AuditLogApi>().exportCsv(
        filters: _filters,
      );
      final now = DateTime.now();
      final stamp = '${now.year}-${_two(now.month)}-${_two(now.day)}';
      await saveBytes(
        name: 'audit-log-$stamp',
        bytes: result.bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
      if (!mounted) return;
      setState(() => _exporting = false);
      if (result.truncated) {
        AppSnack.warning(
          context,
          'Exported the most recent 10,000 events — narrow the filters to capture older ones.',
          title: 'Partial export',
        );
      } else {
        AppSnack.success(context, 'Exported to CSV.');
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _exporting = false);
      AppSnack.error(context, 'Could not export. Please try again.');
    }
  }

  static String _two(int n) => n.toString().padLeft(2, '0');

  // §4.7 — dd-MMM-yyyy + hh:mm AM/PM (never raw ISO / 24-hour in visible UI).
  String _fmt(DateTime? t) => formatDateTime(t);

  String _fmtDay(DateTime t) => formatDate(t);

  @override
  Widget build(BuildContext context) {
    final filters = _filterSpecs;
    return AppShell(
      activeNav: widget.activeNav,
      pageVisualId: widget.activeNav == 'crm-settings'
          ? 'crm-audit-log'
          : widget.activeNav,
      showBack: widget.activeNav == 'crm-settings',
      backFallback: widget.activeNav == 'crm-settings'
          ? '/app/crm-settings'
          : null,
      floatingActionButton: context.useCompactDataFilters
          ? FilterFab(
              heroTag: 'audit-log-filters',
              filters: filters,
              onClearAll: _clearAllFilters,
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The page gutter is the W4/W5 workforce body contract (`D-401`),
          // banded at 600 and 1024 for 28 / 28 / 16 across and 24 / 24 / 16
          // down. It used to be the shared compact-header helper, a two-way
          // switch on `Responsive` whose edge is 900 — so a 700px tablet took a
          // phone's inset and a 1000px window a desktop's, both wrong against
          // the contract's edges. (The superseded expression is deliberately
          // not quoted here: a source-text guard grepping for a forbidden token
          // matches the comment explaining its absence exactly as happily as
          // real code.) The header owns the body's top pad and the section gap
          // below itself; the body under it starts at 0 and spends the bottom
          // pad. The banner moves inside the same block so the notice, the page
          // title and the rows below all start at one x.
          Padding(
            key: auditLogHeaderKey,
            padding: context.workforceHeaderPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Approved W5 banner, verified true against the repository.
                const AppInlineNotice(
                  title:
                      'Entries are only ever added here. Nothing in Anvatrix rewrites or removes '
                      'what an entry says.',
                ),
                const SizedBox(height: AppSpacing.lg),
                PageHeaderRow(
                  title: _titleBlock(),
                  // Desktop keeps Export in the table's attached control band
                  // (§6.2); compact promotes the same icon action to the header
                  // instead of a one-icon standalone band (§10.3).
                  actions: [if (!context.useDataTable) _exportIcon()],
                ),
              ],
            ),
          ),
          Expanded(
            child: context.useDataTable ? _desktopBody(filters) : _body(),
          ),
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
          'Audit log',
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
          label: '$_total ${_total == 1 ? 'event' : 'events'}',
          variant: AppChipVariant.info,
          dense: true,
        ),
      ],
    ],
  );

  /// The single Export action — rendered in the desktop control band and, on
  /// compact, promoted into the page header (one source, two placements).
  Widget _exportIcon() {
    final colors = context.colors;
    return IconButton(
      tooltip: 'Export CSV',
      onPressed: _exporting ? null : _exportCsv,
      icon: _exporting
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(Icons.download_rounded, color: colors.textSecondary),
    );
  }

  /// The desktop table's attached control band (§6.2) — just the export
  /// action, right-aligned; filters live in the column headers.
  Widget _controls() =>
      Align(alignment: Alignment.centerRight, child: _exportIcon());

  Widget _desktopBody(List<FilterSpec> filters) {
    final filtersByLabel = {for (final filter in filters) filter.label: filter};
    final refreshKey = (
      _action,
      _userId,
      _entityType,
      _range?.start.millisecondsSinceEpoch,
      _range?.end.millisecondsSinceEpoch,
    );

    return RefreshIndicator(
      onRefresh: _refreshDesktop,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          Padding(
            key: auditLogBodyKey,
            padding: context.workforceBodyPadding,
            child: AppPagedDataTable<AuditLogEntry>(
              controller: _tableController,
              refreshKey: refreshKey,
              pageSize: 50,
              fetch: _fetchPage,
              naturalHeight: true,
              minTableWidth: 1080,
              controlBand: _controls(),
              onTotalChanged: (total) {
                if (mounted && total != _total) setState(() => _total = total);
              },
              columnFilters: {
                0: filtersByLabel['Action']!,
                1: filtersByLabel['User']!,
                3: filtersByLabel['Entity type']!,
                6: filtersByLabel['Date range']!,
              },
              loadErrorMessage:
                  'Could not load the audit log. Please check your connection and retry.',
              emptyBuilder: (_) => Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
                child: _constrained
                    ? EmptyState(
                        embedded: true,
                        title: 'No events match',
                        message: 'Try a different filter or date range.',
                        actionLabel: 'Clear filters',
                        onAction: _clearAllFilters,
                      )
                    : const EmptyState(
                        embedded: true,
                        title: 'No activity yet',
                        message:
                            'Tenant activity (lead and task changes, attendance, automations) will appear here.',
                      ),
              ),
              columns: const [
                DataColumn(label: Text('ACTION')),
                DataColumn(label: Text('ACTOR')),
                DataColumn(label: Text('EMAIL')),
                DataColumn(label: Text('ENTITY TYPE')),
                DataColumn(label: Text('ENTITY ID')),
                DataColumn(label: Text('SOURCE')),
                DataColumn(label: Text('OCCURRED')),
              ],
              cellsBuilder: (context, entry, index) => [
                DataCell(_tableText(entry.eventType, maxWidth: 210)),
                DataCell(
                  _tableText(
                    entry.actorName ??
                        (entry.source == 'automation'
                            ? 'Automation'
                            : 'System'),
                    maxWidth: 170,
                  ),
                ),
                DataCell(_tableText(entry.actorEmail ?? '—', maxWidth: 210)),
                DataCell(
                  AppChip(
                    label: _titleCase(entry.entityType),
                    variant: AppChipVariant.info,
                    icon: _iconFor(entry.entityType),
                    dense: true,
                  ),
                ),
                DataCell(_tableText(entry.entityId ?? '—', maxWidth: 170)),
                DataCell(
                  AppChip(
                    label: _titleCase(entry.source),
                    variant: entry.source == 'automation'
                        ? AppChipVariant.info
                        : AppChipVariant.neutral,
                    icon: entry.source == 'automation'
                        ? Icons.auto_awesome_outlined
                        : Icons.person_outline_rounded,
                    dense: true,
                  ),
                ),
                DataCell(Text(_fmt(entry.occurredAt))),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _tableText(String value, {required double maxWidth}) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }

  String _titleCase(String value) {
    if (value.isEmpty) return 'Unknown';
    // snake_case enums ('asset_assignment') read as plain words, never
    // 'Asset_assignment' (§13.3/§13.5) — same treatment as the DSR registry.
    final words = value.replaceAll('_', ' ');
    return '${words[0].toUpperCase()}${words.substring(1)}';
  }

  /// Extra scroll room under the card list so the floating Filters button never
  /// sits on top of the last row. The body's own bottom pad supplies the rest.
  static const double _filterFabClearance = 96;

  Widget _body() {
    if (_loading) {
      return const Center(
        child: BrandLoadingView(message: 'Loading the audit trail...'),
      );
    }
    if (_error != null) {
      return EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Could not load the audit log',
        message: 'Please check your connection and try again.',
        actionLabel: 'Retry',
        onAction: _fetch,
      );
    }
    if (_items.isEmpty) {
      return _constrained
          ? EmptyState(
              title: 'No events match',
              message: 'Try a different filter or date range.',
              actionLabel: 'Clear filters',
              onAction: _clearAllFilters,
            )
          : const EmptyState(
              title: 'No activity yet',
              message:
                  'Tenant activity (lead and task changes, attendance, automations) will appear here.',
            );
    }
    // The same page gutter the header spends, kept inside the scroll view so
    // the cards scroll under the top edge rather than being clipped short of
    // it. The header already spent the top pad, so this opens at 0; the bottom
    // adds the floating-filter clearance on top of the contract's own pad.
    final gutter = context.workforceBodyPadding;
    return RefreshIndicator(
      onRefresh: _fetch,
      child: ListView.builder(
        key: auditLogBodyKey,
        padding: EdgeInsets.fromLTRB(
          gutter.left,
          gutter.top,
          gutter.right,
          gutter.bottom + _filterFabClearance,
        ),
        itemCount: _items.length + (_nextCursor != null ? 1 : 0),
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
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: _row(_items[i]),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _row(AuditLogEntry e) {
    final colors = context.colors;
    final iconSurface = context.isHrmsClay
        ? context.hrmsClay.semanticSurface(AppColors.primary, strong: true)
        : Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.10),
            colors.surface,
          );
    final iconInk = context.hrmsClay.semanticInk(
      AppColors.primary,
      background: iconSurface,
      minimumContrast: 3,
    );
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.md),
      radius: AppRadius.md,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 34,
            height: 34,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: iconSurface,
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(_iconFor(e.entityType), size: 18, color: iconInk),
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  e.eventType,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w700,
                    fontSize: 13.5,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${e.actorName ?? (e.source == 'automation' ? 'Automation' : 'System')}'
                  '  ·  ${e.entityType}${e.source == 'automation' ? '  ·  auto' : ''}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textSecondary, fontSize: 12),
                ),
                const SizedBox(height: 4),
                Text(
                  _fmt(e.occurredAt),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textTertiary, fontSize: 11.5),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  IconData _iconFor(String entityType) {
    switch (entityType) {
      case 'customer':
        return Icons.person_outline_rounded;
      case 'task':
        return Icons.check_circle_outline_rounded;
      case 'attendance':
        return Icons.fingerprint_rounded;
      default:
        return Icons.bolt_outlined;
    }
  }
}
