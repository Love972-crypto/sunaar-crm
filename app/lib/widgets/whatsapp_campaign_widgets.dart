import 'dart:async';

import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/responsive.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../core/whatsapp_delivery_errors.dart';
import '../models/whatsapp_broadcast.dart';
import '../services/whatsapp_broadcast_api.dart';
import 'app_button.dart';
import 'app_action_row.dart';
import 'app_chip.dart';
import 'app_error_state.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'brand_loading_view.dart';
import 'empty_state.dart';
import 'filter_bar.dart';
import 'filter_toolbar.dart';
import 'stat_grid.dart';

class WhatsAppCampaignStepItem {
  /// [summary] is what this step currently holds ("2 selected") — the one line that turns four flat
  /// tabs into a progress rail an admin can read at a glance.
  const WhatsAppCampaignStepItem({
    required this.label,
    required this.icon,
    this.summary,
  });

  final String? summary;

  final String label;
  final IconData icon;
}

/// Scroll-safe workflow strip. On a narrow phone it scrolls inside its own
/// bounded surface; the page itself never gains horizontal scroll.
class WhatsAppCampaignStepStrip extends StatelessWidget {
  const WhatsAppCampaignStepStrip({
    super.key,
    required this.items,
    required this.currentIndex,
    required this.onChanged,
  });

  final List<WhatsAppCampaignStepItem> items;
  final int currentIndex;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      height: 74,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final itemWidth = constraints.maxWidth >= items.length * 168
              ? constraints.maxWidth / items.length
              : 158.0;
          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var index = 0; index < items.length; index++)
                  SizedBox(
                    width: itemWidth,
                    height: 72,
                    child: _CampaignStep(
                      item: items[index],
                      index: index,
                      selected: index == currentIndex,
                      complete: index < currentIndex,
                      onTap: () => onChanged(index),
                    ),
                  ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _CampaignStep extends StatelessWidget {
  const _CampaignStep({
    required this.item,
    required this.index,
    required this.selected,
    required this.complete,
    required this.onTap,
  });

  final WhatsAppCampaignStepItem item;
  final int index;
  final bool selected;
  final bool complete;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Semantics(
      button: true,
      selected: selected,
      label: 'Step ${index + 1}: ${item.label}',
      child: InkWell(
        onTap: onTap,
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(
                color: selected
                    ? AppColors.primary.withValues(alpha: 0.08)
                    : Colors.transparent,
              ),
            ),
            if (selected)
              const Positioned(
                left: 12,
                right: 12,
                bottom: 0,
                height: 3,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: AppColors.primary,
                    borderRadius: BorderRadius.vertical(
                      top: Radius.circular(AppRadius.pill),
                    ),
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.sm,
                vertical: AppSpacing.xs,
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  // A numbered marker (a tick once the step is behind you) — the rail reads as
                  // progress, not as four identical tabs.
                  Container(
                    width: 24,
                    height: 24,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: complete
                          ? AppColors.success.withValues(alpha: 0.14)
                          : selected
                          ? AppColors.primary
                          : colors.surfaceElevated,
                      border: Border.all(
                        color: complete
                            ? AppColors.success.withValues(alpha: 0.4)
                            : selected
                            ? AppColors.primary
                            : colors.softBorder,
                      ),
                    ),
                    child: complete
                        ? const Icon(
                            Icons.check_rounded,
                            size: 14,
                            color: AppColors.success,
                          )
                        : Text(
                            '${index + 1}',
                            style: TextStyle(
                              fontSize: 11.5,
                              fontWeight: FontWeight.w800,
                              color: selected
                                  ? Colors.white
                                  : colors.textSecondary,
                            ),
                          ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: selected
                                ? AppColors.primary
                                : colors.textPrimary,
                            fontSize: 12.5,
                            fontWeight: selected
                                ? FontWeight.w800
                                : FontWeight.w700,
                          ),
                        ),
                        // What this step is holding right now — an admin should never have to open
                        // a step to remember what is in it.
                        Text(
                          item.summary?.trim().isNotEmpty == true
                              ? item.summary!
                              : '—',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// The delivery of ONE campaign, in proportion: read, delivered, still awaiting a receipt, failed —
/// and whatever Meta has not answered on yet as the quiet remainder. A single fill bar could only
/// ever say "we finished sending", which is exactly the question nobody has.
class CampaignOutcomeBar extends StatelessWidget {
  const CampaignOutcomeBar({super.key, required this.job, this.height = 8});

  final WhatsAppBroadcastJob job;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final total = job.totalCount <= 0 ? 1 : job.totalCount;
    final read = job.readCount.clamp(0, total);
    // 'delivered' includes read on the server — show them as separate slices, never twice.
    final delivered = (job.deliveredCount - job.readCount).clamp(0, total);
    final failed = (job.failedCount + job.blockedCount).clamp(0, total);
    final awaiting = job.unknownCount.clamp(0, total);
    final pending = (total - read - delivered - failed - awaiting).clamp(
      0,
      total,
    );
    final segments = <(int, Color)>[
      (read, AppColors.primary),
      (delivered, AppColors.success),
      (awaiting, AppColors.warning),
      (failed, AppColors.error),
      (pending, colors.border),
    ].where((segment) => segment.$1 > 0).toList();

    return Semantics(
      label:
          'Delivery: $read read, $delivered delivered, $awaiting awaiting, $failed failed '
          'of ${job.totalCount}',
      child: ClipRRect(
        borderRadius: BorderRadius.circular(AppRadius.pill),
        child: SizedBox(
          height: height,
          child: Row(
            children: [
              for (final segment in segments)
                Expanded(
                  flex: segment.$1,
                  child: ColoredBox(color: segment.$2),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// The one campaign-outcome summary used by both the history workspace and the
/// recipient report. It makes the denominator explicit in each rate caption.
class WhatsAppCampaignOutcomeSummary extends StatelessWidget {
  const WhatsAppCampaignOutcomeSummary({super.key, required this.metrics});

  final WhatsAppBroadcastMetrics metrics;

  @override
  Widget build(BuildContext context) {
    final attention = metrics.failedCount + metrics.blockedCount;
    return StatGrid(
      mobileCols: 2,
      tabletCols: 3,
      desktopCols: 6,
      children: [
        StatTile(
          label: 'Audience',
          value: _number(metrics.totalRecipients),
          color: AppColors.primary,
          icon: Icons.groups_2_outlined,
        ),
        StatTile(
          label: 'Accepted',
          value: _number(metrics.sentCount),
          color: AppColors.accentBlue,
          icon: Icons.send_outlined,
          caption: 'Accepted by Meta',
        ),
        StatTile(
          label: 'Delivered',
          value: _number(metrics.deliveredCount),
          color: AppColors.success,
          icon: Icons.done_all_rounded,
          caption: '${_percent(metrics.deliveryRate)} of accepted',
        ),
        StatTile(
          label: 'Read',
          value: _number(metrics.readCount),
          color: AppColors.accentViolet,
          icon: Icons.visibility_outlined,
          caption: '${_percent(metrics.readRate)} of delivered',
        ),
        StatTile(
          label: 'Awaiting receipt',
          value: _number(metrics.unknownCount),
          color: AppColors.warning,
          icon: Icons.schedule_rounded,
          caption: 'No final receipt yet',
        ),
        StatTile(
          label: 'Needs attention',
          value: _number(attention),
          color: AppColors.error,
          icon: Icons.error_outline_rounded,
          caption:
              '${_number(metrics.failedCount)} failed · ${_number(metrics.blockedCount)} blocked',
        ),
      ],
    );
  }
}

/// One campaign history row/card. "Processing complete" is intentionally
/// distinct from delivery completion; delivery/read remain separate outcomes.
class WhatsAppCampaignHistoryCard extends StatelessWidget {
  const WhatsAppCampaignHistoryCard({
    super.key,
    required this.job,
    required this.onOpen,
    this.onCancel,
    this.onDelete,
    this.highlighted = false,
  });

  final WhatsAppBroadcastJob job;
  final VoidCallback onOpen;
  final VoidCallback? onCancel;
  final VoidCallback? onDelete;
  final bool highlighted;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final running = job.status == 'queued' || job.status == 'running';
    final processed = job.completedCount.clamp(0, job.totalCount).toInt();
    final status = _campaignStatusVisual(job.status);
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: highlighted ? AppColors.primary : colors.softBorder,
          width: highlighted ? 1.4 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      job.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      _campaignDate(job),
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              AppChip(
                label: status.$1,
                variant: status.$2,
                icon: status.$3,
                dense: true,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(child: CampaignOutcomeBar(job: job)),
              const SizedBox(width: AppSpacing.sm),
              Text(
                '$processed/${job.totalCount}',
                style: TextStyle(
                  color: colors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          // Only what actually happened. A row of "Delivered 0 · Read 0 · Awaiting 0" reads as a
          // broken screen; Accepted always shows because it is the denominator.
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: [
              _outcomeChip('Accepted', job.sentCount),
              if (job.deliveredCount > 0)
                _outcomeChip(
                  'Delivered',
                  job.deliveredCount,
                  AppChipVariant.success,
                ),
              if (job.readCount > 0)
                _outcomeChip('Read', job.readCount, AppChipVariant.info),
              if (job.unknownCount > 0)
                _outcomeChip(
                  'Awaiting',
                  job.unknownCount,
                  AppChipVariant.warning,
                ),
              if (job.failedCount + job.blockedCount > 0)
                _outcomeChip(
                  'Failed',
                  job.failedCount + job.blockedCount,
                  AppChipVariant.danger,
                ),
            ],
          ),
          if (job.lastError != null && job.lastError!.trim().isNotEmpty) ...[
            const SizedBox(height: AppSpacing.sm),
            Text(
              job.lastError!,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: AppColors.errorInk,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          AppActionRow(
            items: [
              AppActionItem(
                label: 'Recipient report',
                icon: Icons.analytics_outlined,
                onPressed: onOpen,
              ),
              AppActionItem(
                label: running ? 'Cancel campaign' : 'Delete campaign',
                icon: running
                    ? Icons.close_rounded
                    : Icons.delete_outline_rounded,
                variant: running
                    ? AppButtonVariant.tertiary
                    : AppButtonVariant.danger,
                onPressed: running ? onCancel : onDelete,
              ),
            ],
          ),
        ],
      ),
    );
  }

  static Widget _outcomeChip(
    String label,
    int value, [
    AppChipVariant variant = AppChipVariant.neutral,
  ]) =>
      AppChip(label: '$label ${_number(value)}', variant: variant, dense: true);

  static String _campaignDate(WhatsAppBroadcastJob job) {
    final created = formatDateTime(job.createdAt);
    final type = job.messageType == 'promo' ? 'Marketing' : 'Utility/Auth';
    return created.isEmpty ? type : '$created · $type';
  }
}

Future<void> showWhatsAppCampaignReport(
  BuildContext context, {
  required WhatsAppBroadcastJob job,
}) async {
  await showAppSideSheet<void>(
    context,
    child: _WhatsAppCampaignReportSheet(job: job),
  );
}

class _WhatsAppCampaignReportSheet extends StatefulWidget {
  const _WhatsAppCampaignReportSheet({required this.job});

  final WhatsAppBroadcastJob job;

  @override
  State<_WhatsAppCampaignReportSheet> createState() =>
      _WhatsAppCampaignReportSheetState();
}

class _WhatsAppCampaignReportSheetState
    extends State<_WhatsAppCampaignReportSheet> {
  final _search = TextEditingController();
  Timer? _debounce;
  List<WhatsAppBroadcastRecipient> _items = const [];
  String? _status;
  String? _error;
  int _page = 1;
  int _total = 0;
  bool _loading = true;
  bool _loadingMore = false;
  bool _exporting = false;
  bool _hasMore = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _search.dispose();
    super.dispose();
  }

  Future<void> _load({bool append = false}) async {
    if (append ? _loadingMore : (_loading && _items.isNotEmpty)) return;
    setState(() {
      if (append) {
        _loadingMore = true;
      } else if (_items.isEmpty) {
        _loading = true;
        _error = null;
      }
    });
    try {
      final result = await context.read<WhatsAppBroadcastApi>().recipients(
        widget.job.id,
        page: append ? _page + 1 : 1,
        status: _status,
        search: _search.text,
      );
      if (!mounted) return;
      setState(() {
        _items = append ? [..._items, ...result.items] : result.items;
        _page = result.page;
        _total = result.total;
        _hasMore = result.hasMore;
        _loading = false;
        _loadingMore = false;
        _error = null;
      });
    } catch (_) {
      if (!mounted) return;
      final hadItems = _items.isNotEmpty;
      setState(() {
        _loading = false;
        _loadingMore = false;
        if (!hadItems) {
          _error = 'Could not load the recipient delivery report.';
        }
      });
      if (hadItems) {
        AppSnack.error(
          context,
          'Could not refresh recipients. Showing the last loaded report.',
        );
      }
    }
  }

  Future<void> _export() async {
    if (_exporting) return;
    setState(() => _exporting = true);
    try {
      final bytes = await context
          .read<WhatsAppBroadcastApi>()
          .exportRecipientsCsv(
            widget.job.id,
            status: _status,
            search: _search.text,
          );
      final safeName = widget.job.displayName
          .replaceAll(RegExp(r'[^a-zA-Z0-9_-]+'), '-')
          .replaceAll(RegExp(r'-+'), '-');
      await saveBytes(
        name: 'whatsapp-$safeName-recipient-report',
        bytes: bytes,
        ext: 'csv',
        mime: 'text/csv',
      );
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not download the recipient report.');
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  List<FilterSpec> _filters() => [
    FilterSpec(
      label: 'Outcome',
      allLabel: 'All outcomes',
      icon: Icons.fact_check_outlined,
      value: _status,
      options: const [
        AppSearchableItem<String?>('queued', 'Queued'),
        AppSearchableItem<String?>('sending', 'Sending'),
        AppSearchableItem<String?>('sent', 'Accepted / awaiting receipt'),
        AppSearchableItem<String?>('delivered', 'Delivered'),
        AppSearchableItem<String?>('read', 'Read'),
        AppSearchableItem<String?>('failed', 'Failed'),
        AppSearchableItem<String?>('blocked', 'Blocked'),
        AppSearchableItem<String?>('cancelled', 'Cancelled'),
      ],
      onChanged: (value) {
        setState(() => _status = value);
        _load();
      },
    ),
  ];

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: widget.job.displayName,
      onClose: () => Navigator.of(context).pop(),
      actions: [
        IconButton(
          tooltip: 'Download all matching recipients',
          onPressed: _exporting ? null : _export,
          icon: _exporting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Icon(Icons.download_rounded),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          _jobSummary(),
          const SizedBox(height: AppSpacing.lg),
          FilterToolbar(
            searchController: _search,
            searchHint: 'Search recipient name or phone...',
            onSearchChanged: (_) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 350), _load);
            },
            filters: _filters(),
            onClearAll: () {
              setState(() => _status = null);
              _load();
            },
          ),
          const SizedBox(height: AppSpacing.md),
          if (_loading)
            const SizedBox(
              height: 260,
              child: BrandLoadingView(message: 'Loading recipients...'),
            )
          else if (_error != null)
            SizedBox(
              height: 280,
              child: AppErrorState(
                message: _error!,
                onRetry: _load,
                scrollable: false,
              ),
            )
          else if (_items.isEmpty)
            EmptyState(
              title: 'No matching recipients',
              message: 'Change the search or outcome filter.',
              actionLabel: 'Clear filters',
              onAction: () {
                _search.clear();
                setState(() => _status = null);
                _load();
              },
            )
          else ...[
            Text(
              '${_items.length} loaded of $_total recipients',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: AppSpacing.sm),
            for (final recipient in _items) ...[
              _RecipientOutcomeCard(recipient: recipient),
              const SizedBox(height: AppSpacing.sm),
            ],
            if (_hasMore)
              AppButton(
                label: _loadingMore
                    ? 'Loading more...'
                    : 'Load more recipients',
                icon: Icons.expand_more_rounded,
                variant: AppButtonVariant.secondary,
                fullWidth: true,
                loading: _loadingMore,
                onPressed: _loadingMore ? null : () => _load(append: true),
              ),
          ],
        ],
      ),
    );
  }

  Widget _jobSummary() {
    final job = widget.job;
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        AppChip(label: 'Audience ${job.totalCount}', dense: true),
        AppChip(
          label: 'Accepted ${job.sentCount}',
          variant: AppChipVariant.info,
          dense: true,
        ),
        AppChip(
          label: 'Delivered ${job.deliveredCount}',
          variant: AppChipVariant.success,
          dense: true,
        ),
        AppChip(
          label: 'Read ${job.readCount}',
          variant: AppChipVariant.info,
          dense: true,
        ),
        AppChip(
          label: 'Awaiting ${job.unknownCount}',
          variant: AppChipVariant.warning,
          dense: true,
        ),
        AppChip(
          label: 'Failed ${job.failedCount + job.blockedCount}',
          variant: AppChipVariant.danger,
          dense: true,
        ),
      ],
    );
  }
}

class _RecipientOutcomeCard extends StatelessWidget {
  const _RecipientOutcomeCard({required this.recipient});

  final WhatsAppBroadcastRecipient recipient;

  @override
  Widget build(BuildContext context) {
    final visual = _recipientStatusVisual(recipient);
    final timestamp =
        recipient.readAt ??
        recipient.deliveredAt ??
        recipient.sentAt ??
        recipient.updatedAt;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.softBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      recipient.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    if (recipient.phone != null)
                      Text(
                        recipient.phone!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.colors.textSecondary,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              AppChip(
                label: visual.$1,
                variant: visual.$2,
                icon: visual.$3,
                dense: true,
              ),
            ],
          ),
          if (timestamp != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text(
              formatDateTime(timestamp),
              style: TextStyle(
                color: context.colors.textTertiary,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (recipient.reason != null || recipient.detail != null)
            _RecipientFailureNote(recipient: recipient),
        ],
      ),
    );
  }
}

/// What happened, then what to do about it — Meta's own words stay, quietly, underneath.
class _RecipientFailureNote extends StatelessWidget {
  const _RecipientFailureNote({required this.recipient});

  final WhatsAppBroadcastRecipient recipient;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final code = recipient.reason?.trim();
    final known = whatsAppFailureFor(code);
    final metaText = tidyMetaDetail(recipient.detail);
    // No mapping: Meta's sentence IS the explanation, so it leads instead of hiding at the bottom.
    final headline =
        known?.title ??
        metaText ??
        code ??
        'The message could not be delivered';
    final advice = known?.advice;
    final footnote = [
      if (code != null && code.isNotEmpty) 'Meta code $code',
      if (known != null && metaText != null) metaText,
    ].join(' · ');

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          color: AppColors.error.withValues(alpha: 0.06),
          borderRadius: BorderRadius.circular(AppRadius.sm),
          border: Border.all(color: AppColors.error.withValues(alpha: 0.18)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  size: 15,
                  color: AppColors.errorInk,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    headline,
                    style: const TextStyle(
                      color: AppColors.errorInk,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w800,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
            if (advice != null) ...[
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 21),
                child: Text(
                  advice,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 11.5,
                    height: 1.35,
                  ),
                ),
              ),
            ],
            if (footnote.isNotEmpty) ...[
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: 21),
                child: Text(
                  footnote,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textTertiary, fontSize: 10.5),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

(String, AppChipVariant, IconData) _recipientStatusVisual(
  WhatsAppBroadcastRecipient recipient,
) {
  final status = recipient.deliveryStatus;
  return switch (status) {
    'read' => ('Read', AppChipVariant.info, Icons.visibility_outlined),
    'delivered' => (
      'Delivered',
      AppChipVariant.success,
      Icons.done_all_rounded,
    ),
    'failed' => ('Failed', AppChipVariant.danger, Icons.error_outline_rounded),
    'sent' => (
      'Awaiting receipt',
      AppChipVariant.warning,
      Icons.schedule_rounded,
    ),
    _ when recipient.status == 'blocked' => (
      'Blocked',
      AppChipVariant.danger,
      Icons.block_rounded,
    ),
    _ when recipient.status == 'queued' || recipient.status == 'sending' => (
      recipient.status == 'sending' ? 'Sending' : 'Queued',
      AppChipVariant.warning,
      Icons.schedule_rounded,
    ),
    _ => ('Unknown', AppChipVariant.neutral, Icons.help_outline_rounded),
  };
}

Future<void> showWhatsAppCampaignGuide(BuildContext context) async {
  await showAppFormDialog<void>(context, child: const _WhatsAppCampaignGuide());
}

class _WhatsAppCampaignGuide extends StatelessWidget {
  const _WhatsAppCampaignGuide();

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.campaign_outlined, color: AppColors.whatsapp),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'WhatsApp campaigns guide',
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontSize: context.sectionTitleSize,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Close',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close_rounded),
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            const _CampaignGuideRow(
              title: 'Audience',
              body:
                  'Pick CRM leads or upload consented numbers. Selections stay intact while you search and filter.',
            ),
            const _CampaignGuideRow(
              title: 'Template',
              body:
                  'Only Meta-approved templates are available. Marketing or Utility/Auth is derived from that template.',
            ),
            const _CampaignGuideRow(
              title: 'Review',
              body:
                  'Confirm the audience, template, consent and connection readiness before queueing.',
            ),
            const _CampaignGuideRow(
              title: 'Outcome definitions',
              body:
                  'Accepted means Meta returned a message ID. Delivered and Read come from Meta receipts. Awaiting receipt means no final receipt has arrived. Blocked means the CRM stopped an unsafe send before Meta.',
            ),
            const _CampaignGuideRow(
              title: 'Export',
              body:
                  'Date-range export includes all matching campaigns, not only the cards currently visible.',
            ),
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Got it',
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        ),
      ),
    );
  }
}

class _CampaignGuideRow extends StatelessWidget {
  const _CampaignGuideRow({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.md),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Padding(
          padding: EdgeInsets.only(top: 2),
          child: Icon(
            Icons.check_circle_outline_rounded,
            size: 18,
            color: AppColors.success,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                body,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12.5,
                  height: 1.4,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

(String, AppChipVariant, IconData) _campaignStatusVisual(String status) =>
    switch (status) {
      'completed' => (
        'Processing complete',
        AppChipVariant.success,
        Icons.check_circle_outline_rounded,
      ),
      'failed' => (
        'Processing failed',
        AppChipVariant.danger,
        Icons.error_outline_rounded,
      ),
      'cancelled' => (
        'Cancelled',
        AppChipVariant.neutral,
        Icons.cancel_outlined,
      ),
      'running' => ('Sending', AppChipVariant.info, Icons.autorenew_rounded),
      _ => ('Queued', AppChipVariant.warning, Icons.schedule_rounded),
    };

String _percent(double value) => '${(value * 100).round()}%';

String _number(int value) {
  if (value >= 10000000) {
    return '${(value / 10000000).toStringAsFixed(value % 10000000 == 0 ? 0 : 1)}Cr';
  }
  if (value >= 100000) {
    return '${(value / 100000).toStringAsFixed(value % 100000 == 0 ? 0 : 1)}L';
  }
  if (value >= 1000) {
    return '${(value / 1000).toStringAsFixed(value % 1000 == 0 ? 0 : 1)}K';
  }
  return '$value';
}
