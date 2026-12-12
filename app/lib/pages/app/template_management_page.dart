import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/whatsapp_template.dart';
import '../../services/whatsapp_template_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_inline_notice.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/page_header.dart';
import '../../widgets/stat_grid.dart';
import '../../widgets/whatsapp_template_card.dart';
import 'app_shell.dart';

/// The page-level header inset — the gutter the banner, the page title and the
/// body below them all share. Carries `context.workforceHeaderPadding`, the
/// shared W4/W5 body contract (`D-401`; Message templates Desktop `97:252` /
/// DARK `103:2169`, Tablet `101:1036`, Mobile `102:1749` / DARK `103:3232`).
/// Tests read the inset through this key.
const Key templateManagementHeaderKey = ValueKey<String>(
  'template-management-header',
);

/// What sits under that header — stats, sync notice, filter toolbar and the
/// template grid, on `context.workforceBodyPadding` (the header already spent
/// the body's top pad).
const Key templateManagementBodyKey = ValueKey<String>(
  'template-management-body',
);

/// Admin workspace for WhatsApp templates. Provider sync is explicit and its
/// outcome remains visible, so a stale local status can never masquerade as a
/// successful Meta refresh.
class TemplateManagementPage extends StatefulWidget {
  const TemplateManagementPage({super.key});

  @override
  State<TemplateManagementPage> createState() => _TemplateManagementPageState();
}

class _TemplateManagementPageState extends State<TemplateManagementPage> {
  final _search = TextEditingController();
  List<WhatsAppTemplate> _templates = const [];
  Timer? _refreshTimer;
  bool _loading = true;
  bool _refreshing = false;
  bool _syncing = false;
  String _query = '';
  String _status = 'all';
  String? _error;
  String? _syncMessage;
  bool _syncFailed = false;

  @override
  void initState() {
    super.initState();
    _fetch();
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _fetch(silent: true),
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _fetch({bool silent = false}) async {
    if (!mounted || _refreshing) return;
    _refreshing = true;
    if (!silent && _templates.isEmpty) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final templates = await context.read<WhatsAppTemplateApi>().list();
      if (!mounted) return;
      setState(() {
        _templates = templates;
        _loading = false;
        _error = null;
      });
    } on DioException catch (e) {
      if (!mounted || silent) return;
      if (_templates.isEmpty) {
        setState(() {
          _loading = false;
          _error = _errMsg(e);
        });
      } else {
        AppSnack.error(
          context,
          'Could not refresh templates. Existing data is still shown.',
        );
      }
    } catch (_) {
      if (!mounted || silent) return;
      if (_templates.isEmpty) {
        setState(() {
          _loading = false;
          _error = 'Could not load templates.';
        });
      }
    } finally {
      _refreshing = false;
    }
  }

  Future<void> _syncWithMeta() async {
    if (_syncing) return;
    setState(() {
      _syncing = true;
      _syncMessage = null;
      _syncFailed = false;
    });
    try {
      final result = await context.read<WhatsAppTemplateApi>().sync();
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _templates = result.templates;
        _loading = false;
        _syncFailed = !result.ok;
        _syncMessage = result.ok
            ? 'Meta sync complete: ${result.updated} updated from ${result.fetched} templates.'
            : _syncReason(result.reason);
      });
      if (result.ok) {
        AppSnack.success(context, 'Template statuses synced with Meta.');
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _syncFailed = true;
        _syncMessage = _errMsg(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _syncing = false;
        _syncFailed = true;
        _syncMessage =
            'Meta sync failed. Existing template data is still shown.';
      });
    }
  }

  String _syncReason(String? reason) => switch (reason) {
    'whatsapp_not_connected' =>
      'Connect WhatsApp before syncing template review statuses.',
    'timeout' =>
      'Meta did not answer in time. Existing template data is still shown.',
    _ => 'Meta sync failed. Existing template data is still shown.',
  };

  String _errMsg(DioException e) {
    final code = e.response?.data is Map
        ? (e.response!.data as Map)['error']?.toString()
        : null;
    if (e.response?.statusCode == 403 || code == 'forbidden') {
      return 'Only an admin can manage WhatsApp templates.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the server. Check your connection and retry.';
    }
    return 'Could not load templates.';
  }

  Future<void> _openSubmit() async {
    final saved = await context.push<bool>(
      '/app/settings/whatsapp-templates/new',
    );
    if (saved == true && mounted) await _fetch();
  }

  List<WhatsAppTemplate> get _visibleTemplates {
    final q = _query.trim().toLowerCase();
    return _templates
        .where((template) {
          final statusMatches =
              _status == 'all' || template.status.name == _status;
          if (!statusMatches) return false;
          if (q.isEmpty) return true;
          return '${template.name} ${template.body} ${template.category} ${template.language} ${template.status.label}'
              .toLowerCase()
              .contains(q);
        })
        .toList(growable: false);
  }

  List<FilterSpec> _filters() => [
    FilterSpec(
      label: 'Review status',
      allLabel: 'All statuses',
      icon: Icons.fact_check_outlined,
      value: _status == 'all' ? null : _status,
      options: const [
        AppSearchableItem<String?>('approved', 'Approved'),
        AppSearchableItem<String?>('pending', 'Pending review'),
        AppSearchableItem<String?>('rejected', 'Rejected'),
        AppSearchableItem<String?>('paused', 'Paused'),
        AppSearchableItem<String?>('disabled', 'Disabled'),
      ],
      onChanged: (value) => setState(() => _status = value ?? 'all'),
    ),
  ];

  void _clearFilters() {
    if (_status == 'all') return;
    setState(() => _status = 'all');
  }

  @override
  Widget build(BuildContext context) {
    final filters = _filters();
    return AppShell(
      activeNav: 'crm-settings',
      pageVisualId: 'crm-whatsapp-templates',
      showBack: true,
      backFallback: '/app/crm-settings',
      floatingActionButton:
          context.useCompactDataFilters && !_loading && _error == null
          ? FilterFab(
              filters: filters,
              onClearAll: _clearFilters,
              heroTag: 'whatsapp-templates-filter-fab',
            )
          : null,
      child: RefreshIndicator(
        onRefresh: _fetch,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Page gutter: the shared W4/W5 body contract (`D-401`) —
            // `context.workforceHeaderPadding` above,
            // `context.workforceBodyPadding` below, so the banner, the page
            // title and the grid all start at the same x. The old inset was a
            // single unbanded scale token on all four sides — 24 at every
            // width, including a 390px phone where the frame asks for 16, and
            // 24 on a 1280px desktop where the frame asks for 28.
            // The bottom 104 was the floating Filters button's clearance; it is
            // now the body's own bottom pad plus an explicit spacer, so the
            // contract's inset is readable on its own.
            return ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              padding: EdgeInsets.zero,
              children: [
                Padding(
                  key: templateManagementHeaderKey,
                  padding: context.workforceHeaderPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // Approved W5 banner, verified true against the repository.
                      const AppInlineNotice(
                        title:
                            'WhatsApp reviews every template. You cannot approve your own.',
                        message:
                            'A template can only be used once Meta marks it Approved, and Meta can pause '
                            'or disable one at any time — including one that worked yesterday.',
                        tone: AppInlineNoticeTone.warning,
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      _header(),
                    ],
                  ),
                ),
                Padding(
                  key: templateManagementBodyKey,
                  padding: context.workforceBodyPadding,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_loading)
                        const SizedBox(
                          height: 420,
                          child: BrandLoadingView(
                            message: 'Loading templates...',
                          ),
                        )
                      else if (_error != null)
                        SizedBox(
                          height: 420,
                          child: AppErrorState(
                            title: 'Could not load templates',
                            message: _error!,
                            onRetry: _fetch,
                            scrollable: false,
                          ),
                        )
                      else ...[
                        _stats(),
                        const SizedBox(height: AppSpacing.lg),
                        if (_syncMessage != null) ...[
                          _syncNotice(),
                          const SizedBox(height: AppSpacing.md),
                        ],
                        FilterToolbar(
                          searchController: _search,
                          searchHint:
                              'Search name, content, category, language...',
                          onSearchChanged: (value) =>
                              setState(() => _query = value),
                          filters: filters,
                          onClearAll: _clearFilters,
                          externalCompactFilterTrigger: true,
                        ),
                        const SizedBox(height: AppSpacing.lg),
                        // The column count bands on the width the GRID gets,
                        // not on the page width before the gutter. Passing
                        // `constraints.maxWidth` meant a 700px window went to
                        // two columns while the grid actually held 700 minus
                        // the gutter, so each card was 316 wide — 3px narrower
                        // than `WhatsAppTemplateCard`'s footer row (the
                        // "Use in campaign" button plus the updated-at label)
                        // can draw, and the card overflowed. It cleared by ONE
                        // pixel under the old 24px inset; the contract's 28
                        // exposed it.
                        _templateGrid(
                          constraints.maxWidth - context.workforceGutterX * 2,
                        ),
                      ],
                    ],
                  ),
                ),
                // Clearance for the floating Filters button, which overlays the
                // bottom of the scroll view on the compact data band.
                const SizedBox(height: 80),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header() {
    final title = Text(
      'WhatsApp templates',
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: context.colors.textPrimary,
        fontSize: context.pageTitleSize,
        fontWeight: FontWeight.w800,
      ),
    );
    return PageHeaderRow(
      title: title,
      actions: [
        AppButton(
          label: 'Page guide',
          icon: Icons.help_outline_rounded,
          variant: AppButtonVariant.tertiary,
          forceIconOnly: context.isCompact,
          onPressed: () => showWhatsAppTemplatesGuide(context),
        ),
        AppButton(
          label: _syncing ? 'Syncing...' : 'Sync with Meta',
          icon: Icons.sync_rounded,
          variant: AppButtonVariant.secondary,
          loading: _syncing,
          forceIconOnly: context.isCompact,
          onPressed: _syncing ? null : _syncWithMeta,
        ),
        AppButton(
          label: 'New template',
          icon: Icons.add_rounded,
          forceIconOnly: context.isCompact,
          onPressed: _openSubmit,
        ),
      ],
    );
  }

  Widget _stats() {
    final approved = _templates
        .where((t) => t.status == WaTemplateStatus.approved)
        .length;
    final pending = _templates
        .where((t) => t.status == WaTemplateStatus.pending)
        .length;
    final attention = _templates
        .where(
          (t) =>
              t.status == WaTemplateStatus.rejected ||
              t.status == WaTemplateStatus.paused ||
              t.status == WaTemplateStatus.disabled,
        )
        .length;
    return StatGrid(
      desktopCols: 4,
      tabletCols: 4,
      mobileCols: 2,
      children: [
        StatTile(
          label: 'Total',
          value: '${_templates.length}',
          color: AppColors.primary,
          icon: Icons.article_outlined,
        ),
        StatTile(
          label: 'Approved',
          value: '$approved',
          color: AppColors.success,
          icon: Icons.check_circle_outline_rounded,
        ),
        StatTile(
          label: 'Pending review',
          value: '$pending',
          color: AppColors.warning,
          icon: Icons.hourglass_top_rounded,
        ),
        StatTile(
          label: 'Needs attention',
          value: '$attention',
          color: AppColors.error,
          icon: Icons.error_outline_rounded,
        ),
      ],
    );
  }

  Widget _syncNotice() {
    final color = _syncFailed ? AppColors.warning : AppColors.success;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.md,
        vertical: AppSpacing.sm,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Row(
        children: [
          Icon(
            _syncFailed
                ? Icons.sync_problem_rounded
                : Icons.cloud_done_outlined,
            color: color,
            size: 19,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              _syncMessage!,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          IconButton(
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _syncMessage = null),
            icon: const Icon(Icons.close_rounded, size: 17),
          ),
        ],
      ),
    );
  }

  /// [gridWidth] is the width available INSIDE the page gutter — what the grid
  /// itself gets to share between its columns, not the page width.
  Widget _templateGrid(double gridWidth) {
    final items = _visibleTemplates;
    if (items.isEmpty) {
      final filtered = _query.trim().isNotEmpty || _status != 'all';
      return EmptyState(
        title: filtered ? 'No matching templates' : 'No templates yet',
        message: filtered
            ? 'Change the search or review-status filter.'
            : 'Create a template and submit it for Meta review.',
        actionLabel: filtered ? 'Clear filters' : 'New template',
        onAction: filtered
            ? () {
                _search.clear();
                setState(() {
                  _query = '';
                  _status = 'all';
                });
              }
            : _openSubmit,
      );
    }
    final cols = gridWidth >= 1120
        ? 3
        : gridWidth >= 700
        ? 2
        : 1;
    return GridView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: items.length,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: cols,
        crossAxisSpacing: AppSpacing.md,
        mainAxisSpacing: AppSpacing.md,
        mainAxisExtent: 270,
      ),
      itemBuilder: (context, index) {
        final template = items[index];
        final canUse = template.status == WaTemplateStatus.approved;
        void use() => context.go(
          '/app/whatsapp-broadcasts?template=${Uri.encodeQueryComponent(template.id)}',
        );
        return WhatsAppTemplateCard(
          template: template,
          onOpen: () => showWhatsAppTemplateDetails(
            context,
            template: template,
            onUse: canUse ? use : null,
          ),
          onUse: canUse ? use : null,
        );
      },
    );
  }
}
