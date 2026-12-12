import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/date_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/dpdp_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/form_section.dart';
import '../../widgets/page_header.dart';
import 'app_shell.dart';

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key dataExportHeaderKey = ValueKey<String>('data-export-header');

/// Everything under that header — the request card and the Export history card
/// — at the SAME gutter (`context.workforceBodyPadding`). The header already
/// spent the body's top pad and the section gap below itself, so this block
/// opens flush at 0.
const Key dataExportBodyKey = ValueKey<String>('data-export-body');

/// The gap BETWEEN the body's two stacked sections — the request card and the
/// Export history card. It is `context.workforceGap` (16 from 600px up, 12 on a
/// phone), the `Content` node's own `itemSpacing`.
///
/// Keyed because converting it changes what renders on a phone (it tightens by
/// 4px) and nothing else in the repo pins it. A change wider than its
/// assertions is an untested change, so it is asserted at every width rather
/// than left to drift.
const Key dataExportSectionGapKey = ValueKey<String>('data-export-section-gap');

/// Tenant Data Export page (Day 146 · Sprint 30).
///
/// Admin-only. Lets the workspace admin request a full encrypted-ZIP export of
/// all tenant data (DPDP compliance). Shows past export requests with status
/// chips and download links once completed. Auto-refreshes every 30 s while any
/// export is pending or processing.
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// `context.workforceHeaderPadding` on the header block and
/// `context.workforceBodyPadding` on the scrolling body, so the page title and
/// the cards beneath it sit on ONE inset: 28 across / 24 down at gap 16 from
/// 600px up, 16 across / 16 down at gap 12 on a phone. Figma Data export
/// Desktop `509:3457` / DARK `509:3615`.
///
/// THERE IS NO TABLET OR MOBILE FRAME for this route — `frame-bands.json` lists
/// only the `d1280` desktop frame and its dark twin. The mobile row of the
/// contract is therefore the house convention, not frame-backed: the app really
/// does render this route on a phone inside the nav shell, and every other
/// adopted screen spends 16 there, so this one does too rather than inventing a
/// different number.
///
/// Banded by `anvBandFor` (edges 600 and 1024), NOT by `Responsive` (edge 900).
/// The header used to take the app-wide header inset and the body a two-way
/// narrow/wide switch, both of which turn over at 900: a 700px window got a
/// phone's inset and a 1000px window a desktop's, and neither matched the
/// contract's 600/1024 edges. Only the 599 → 600 edge moves the number now.
class DataExportPage extends StatefulWidget {
  const DataExportPage({super.key});

  @override
  State<DataExportPage> createState() => _DataExportPageState();
}

class _DataExportPageState extends State<DataExportPage> {
  bool _loading = true;
  bool _requesting = false;
  Object? _error;
  List<DataExport> _exports = const [];
  Timer? _pollTimer;

  @override
  void initState() {
    super.initState();
    _fetch();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  bool get _hasActive =>
      _exports.any((e) => e.status == 'pending' || e.status == 'processing');

  void _schedulePoll() {
    _pollTimer?.cancel();
    if (_hasActive) {
      _pollTimer = Timer.periodic(const Duration(seconds: 30), (_) {
        if (mounted) _fetch(silent: true);
      });
    }
  }

  Future<void> _fetch({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final list = await context.read<DpdpApi>().listExports();
      if (!mounted) return;
      setState(() {
        _exports = list;
        _loading = false;
      });
      _schedulePoll();
    } catch (e) {
      if (!mounted) return;
      if (!silent) {
        setState(() {
          _loading = false;
          _error = e;
        });
      }
    }
  }

  Future<void> _requestExport() async {
    setState(() => _requesting = true);
    try {
      await context.read<DpdpApi>().requestExport();
      if (!mounted) return;
      AppSnack.info(
        context,
        'Export requested — the download will appear in Export history when it\'s ready.',
      );
      await _fetch();
    } catch (e) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not request export. Please try again.');
    } finally {
      if (mounted) setState(() => _requesting = false);
    }
  }

  Future<void> _download(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null) {
      AppSnack.error(context, 'Invalid download URL.');
      return;
    }
    if (!await launchUrl(uri, mode: LaunchMode.externalApplication)) {
      if (mounted) AppSnack.error(context, 'Could not open download link.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'data-export',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            key: dataExportHeaderKey,
            padding: context.workforceHeaderPadding,
            child: PageHeaderRow(title: _titleBlock()),
          ),
          Expanded(
            child: _loading
                ? const BrandLoadingView()
                : _error != null
                ? _ErrorBody(onRetry: _fetch)
                : _Body(
                    exports: _exports,
                    requesting: _requesting,
                    onRequest: _requestExport,
                    onRefresh: _fetch,
                    onDownload: _download,
                  ),
          ),
        ],
      ),
    );
  }

  Widget _titleBlock() => Text(
    'Data exports',
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
    style: TextStyle(
      fontSize: context.pageTitleSize,
      fontWeight: FontWeight.w800,
      color: context.colors.textPrimary,
    ),
  );
}

// ---------------------------------------------------------------------------
// Error body
// ---------------------------------------------------------------------------

class _ErrorBody extends StatelessWidget {
  const _ErrorBody({required this.onRetry});

  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    return EmptyState(
      icon: Icons.error_outline_rounded,
      title: 'Could not load exports',
      message: 'Check your connection and try again.',
      actionLabel: 'Retry',
      onAction: onRetry,
    );
  }
}

// ---------------------------------------------------------------------------
// Main body
// ---------------------------------------------------------------------------

class _Body extends StatelessWidget {
  const _Body({
    required this.exports,
    required this.requesting,
    required this.onRequest,
    required this.onRefresh,
    required this.onDownload,
  });

  final List<DataExport> exports;
  final bool requesting;
  final VoidCallback onRequest;
  final VoidCallback onRefresh;
  final void Function(String url) onDownload;

  bool get _hasActive =>
      exports.any((e) => e.status == 'pending' || e.status == 'processing');

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 760),
        child: SingleChildScrollView(
          // The page gutter moved onto the keyed block below so the inset stays
          // inside the scrollable (an over-scroll still paints to the edge) and
          // ONE widget owns it. It sits inside the 760 max-width cap, exactly
          // where the scroll view's own padding used to.
          padding: EdgeInsets.zero,
          child: Padding(
            key: dataExportBodyKey,
            padding: context.workforceBodyPadding,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // ── Request card ───────────────────────────────────────────
                FormSection(
                  icon: Icons.download_for_offline_outlined,
                  title: 'Request workspace export',
                  // Delivery truth: the sweeper uploads the ZIP and the row
                  // below is the real download; the email (a 7-day link) is
                  // best-effort, so the copy must not promise it.
                  subtitle:
                      'A complete encrypted ZIP of your workspace data — download it from Export history below once ready.',
                  children: [
                    if (_hasActive)
                      _InProgressBanner(onRefresh: onRefresh)
                    else
                      AppButton(
                        label: 'Request export',
                        icon: Icons.cloud_download_outlined,
                        loading: requesting,
                        onPressed: requesting ? null : onRequest,
                      ),
                  ],
                ),

                // The body's section gap, from the contract rather than a flat
                // constant: 16 from 600px up, 12 on a phone.
                SizedBox(
                  key: dataExportSectionGapKey,
                  height: context.workforceGap,
                ),

                // ── Past exports ───────────────────────────────────────────
                AttendanceCard(
                  title: 'Export history',
                  child: exports.isEmpty
                      ? const EmptyState(
                          embedded: true,
                          title: 'No exports yet',
                          message: 'Past export requests will appear here.',
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          physics: const NeverScrollableScrollPhysics(),
                          itemCount: exports.length,
                          separatorBuilder: (_, _) =>
                              Divider(height: 1, color: colors.divider),
                          itemBuilder: (context, i) => _ExportTile(
                            export: exports[i],
                            onDownload: onDownload,
                          ),
                        ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// In-progress banner
// ---------------------------------------------------------------------------

class _InProgressBanner extends StatelessWidget {
  const _InProgressBanner({required this.onRefresh});

  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final calloutSurface = context.isHrmsClay
        ? context.hrmsClay.semanticSurface(AppColors.primary, strong: true)
        : Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.08),
            colors.surface,
          );
    final calloutInk = context.hrmsClay.semanticInk(
      AppColors.primary,
      background: calloutSurface,
      minimumContrast: 3,
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = constraints.maxWidth < 520;
        final status = Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: calloutInk,
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Text(
                'An export is in progress — its download will appear in '
                'Export history when ready.',
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(color: colors.textPrimary),
              ),
            ),
          ],
        );
        final refresh = AppButton(
          label: 'Refresh',
          icon: Icons.refresh_rounded,
          variant: AppButtonVariant.secondary,
          forceIconOnly: compact,
          onPressed: onRefresh,
        );
        return Container(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.md,
          ),
          decoration: BoxDecoration(
            color: calloutSurface,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(
              color: context.isHrmsClay
                  ? context.hrmsClay.semanticBorder(AppColors.primary)
                  : AppColors.primary.withValues(alpha: 0.25),
            ),
          ),
          child: compact
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    status,
                    const SizedBox(height: AppSpacing.sm),
                    Align(alignment: Alignment.centerRight, child: refresh),
                  ],
                )
              : Row(
                  children: [
                    Expanded(child: status),
                    const SizedBox(width: AppSpacing.sm),
                    refresh,
                  ],
                ),
        );
      },
    );
  }
}

// ---------------------------------------------------------------------------
// Single export tile
// ---------------------------------------------------------------------------

class _ExportTile extends StatelessWidget {
  const _ExportTile({required this.export, required this.onDownload});

  final DataExport export;
  final void Function(String url) onDownload;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final theme = Theme.of(context);
    final isCompleted = export.status == 'completed';
    final isExpired = export.expired == true;
    final canDownload = isCompleted && !isExpired && export.downloadUrl != null;

    final dateAndSize = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          export.createdAt == null ? '—' : formatDateTime(export.createdAt),
          style: theme.textTheme.bodyMedium?.copyWith(
            color: colors.textPrimary,
            fontWeight: FontWeight.w500,
          ),
        ),
        if (export.sizeBytes != null) ...[
          const SizedBox(height: 2),
          Text(
            _formatBytes(export.sizeBytes!),
            style: theme.textTheme.bodySmall?.copyWith(
              color: colors.textSecondary,
            ),
          ),
        ],
      ],
    );
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.lg,
        vertical: AppSpacing.md,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 520;
          final identity = Row(
            children: [
              _StatusChip(status: export.status),
              const SizedBox(width: AppSpacing.md),
              Expanded(child: dateAndSize),
            ],
          );
          final actions = <Widget>[
            // Same-row chips share ONE density (§5.4) — the status chip
            // beside this one is normal density, so no `dense` here.
            if (isExpired)
              const AppChip(
                label: 'Expired',
                variant: AppChipVariant.danger,
                icon: Icons.timer_off_outlined,
              ),
            if (canDownload)
              AppButton(
                label: 'Download',
                icon: Icons.download_rounded,
                variant: AppButtonVariant.secondary,
                forceIconOnly: compact,
                onPressed: () => onDownload(export.downloadUrl!),
              ),
          ];
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                identity,
                if (actions.isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      spacing: AppSpacing.sm,
                      runSpacing: AppSpacing.sm,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: actions,
                    ),
                  ),
                ],
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: identity),
              if (actions.isNotEmpty) ...[
                const SizedBox(width: AppSpacing.sm),
                Wrap(
                  spacing: AppSpacing.sm,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: actions,
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    // Values whose 1-decimal rounding would read "1024.0 KB" bump to the next
    // unit instead of showing an impossible amount of the smaller one.
    var v = bytes / 1024;
    var unit = 'KB';
    if (v >= 1023.95) {
      v /= 1024;
      unit = 'MB';
    }
    if (v >= 1023.95 && unit == 'MB') {
      v /= 1024;
      unit = 'GB';
    }
    return '${v.toStringAsFixed(unit == 'GB' ? 2 : 1)} $unit';
  }
}

// ---------------------------------------------------------------------------
// Status chip
// ---------------------------------------------------------------------------

class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.status});

  final String status;

  @override
  Widget build(BuildContext context) {
    final (AppChipVariant variant, IconData icon) = switch (status) {
      'pending' => (AppChipVariant.neutral, Icons.hourglass_empty_rounded),
      'processing' => (AppChipVariant.info, Icons.sync_rounded),
      'completed' => (AppChipVariant.success, Icons.check_circle_rounded),
      'failed' => (AppChipVariant.danger, Icons.cancel_rounded),
      _ => (AppChipVariant.neutral, Icons.help_outline_rounded),
    };

    final label = status[0].toUpperCase() + status.substring(1);
    return AppChip(label: label, variant: variant, icon: icon);
  }
}
