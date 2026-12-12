import 'package:flutter/material.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/embed_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_searchable_select.dart';
import 'app_text_field.dart';
import 'attendance_ui.dart';

String embedReportLabel(String key) => switch (key) {
  'source_performance' => 'Source performance',
  'funnel' => 'Funnel',
  _ => key,
};

class EmbedManagerIntro extends StatelessWidget {
  const EmbedManagerIntro({super.key, required this.onCreate});

  final VoidCallback onCreate;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return AttendanceCard(
      title: 'Public embeds',
      trailing: AppButton(
        label: 'Create embed',
        icon: Icons.add_rounded,
        onPressed: onCreate,
      ),
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Text(
          'Embed a read-only dashboard on an external site (no login). Only the Funnel report is embeddable - pure stage aggregates, no customer or staff names. Revoke any time; it stops working instantly.',
          style: TextStyle(
            color: colors.textSecondary,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
      ),
    );
  }
}

class EmbedTokenCard extends StatelessWidget {
  const EmbedTokenCard({
    super.key,
    required this.token,
    required this.snippet,
    required this.onCopy,
    required this.onToggle,
    required this.onDelete,
  });

  final EmbedToken token;
  final String snippet;
  final VoidCallback onCopy;
  final VoidCallback onToggle;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final report = embedReportLabel(token.reportKey);
    final title = token.label?.trim().isNotEmpty == true
        ? '${token.label} - $report'
        : report;
    return AttendanceCard(
      title: title,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.xs,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                EmbedStatusChip(active: token.isActive),
                Text(
                  '${token.viewCount} view${token.viewCount == 1 ? '' : 's'}',
                  style: TextStyle(
                    color: colors.textTertiary,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                if (token.expiresAt != null)
                  Text(
                    'expires ${_ymd(token.expiresAt!.toLocal())}',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textTertiary,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: AppSpacing.sm),
            EmbedSnippetBox(snippet: snippet),
            const SizedBox(height: AppSpacing.sm),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              alignment: WrapAlignment.end,
              children: [
                AppButton(
                  label: 'Copy snippet',
                  icon: Icons.copy_rounded,
                  variant: AppButtonVariant.secondary,
                  onPressed: onCopy,
                ),
                AppButton(
                  label: token.isActive ? 'Revoke' : 'Reactivate',
                  icon: token.isActive
                      ? Icons.block_rounded
                      : Icons.check_rounded,
                  variant: AppButtonVariant.tertiary,
                  onPressed: onToggle,
                ),
                Tooltip(
                  message: 'Delete',
                  child: IconButton(
                    onPressed: onDelete,
                    icon: const Icon(Icons.delete_outline_rounded, size: 20),
                    color: AppColors.error,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  static String _ymd(DateTime date) =>
      '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';
}

class EmbedStatusChip extends StatelessWidget {
  const EmbedStatusChip({super.key, required this.active});

  final bool active;

  @override
  Widget build(BuildContext context) {
    return AppChip(
      label: active ? 'Active' : 'Revoked',
      icon: active ? Icons.check_circle_outline_rounded : Icons.block_rounded,
      variant: active ? AppChipVariant.success : AppChipVariant.neutral,
    );
  }
}

class EmbedSnippetBox extends StatelessWidget {
  const EmbedSnippetBox({super.key, required this.snippet});

  final String snippet;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        border: Border.all(color: colors.softBorder),
      ),
      child: Text(
        snippet,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: colors.textSecondary,
          fontSize: 11.5,
          fontFamily: 'monospace',
        ),
      ),
    );
  }
}

class EmbedMintDialog extends StatefulWidget {
  const EmbedMintDialog({super.key, required this.api});

  final EmbedApi api;

  @override
  State<EmbedMintDialog> createState() => _EmbedMintDialogState();
}

class _EmbedMintDialogState extends State<EmbedMintDialog> {
  String _report = 'funnel';
  final TextEditingController _label = TextEditingController();
  // Defaults to 90 days, NOT "Never". This mints a PUBLIC, unauthenticated URL:
  // the way these leak is that someone pastes one into a group chat, leaves the
  // company, and it still works two years later. "Never" stays available — an
  // admin can still choose it — but forever is no longer what you get by not
  // choosing. The report itself is aggregate-only with no PII, so the blast
  // radius of a leaked link is a stage funnel, not a customer list. (D-040)
  int? _expiryDays = 90;
  bool _saving = false;

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.api.mint(
        reportKey: _report,
        label: _label.text,
        expiresAt: _expiryDays == null
            ? null
            : DateTime.now().add(Duration(days: _expiryDays!)),
      );
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _saving = false);
      AppSnack.error(context, 'Could not create the embed.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final cancel = AppButton(
      label: 'Cancel',
      variant: AppButtonVariant.tertiary,
      keepLabelOnMobile: true,
      fullWidth: true,
      onPressed: _saving ? null : () => Navigator.of(context).pop(false),
    );
    final create = AppButton(
      label: 'Create',
      icon: Icons.add_rounded,
      loading: _saving,
      keepLabelOnMobile: true,
      fullWidth: true,
      onPressed: _saving ? null : _create,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.lg,
            AppSpacing.xl,
            AppSpacing.md,
          ),
          child: Text(
            'Create embed',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        Flexible(
          fit: FlexFit.loose,
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              0,
              AppSpacing.xl,
              AppSpacing.lg,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                AppSearchableSelect<String>(
                  value: _report,
                  label: 'Report',
                  icon: Icons.assessment_outlined,
                  items: const [AppSearchableItem('funnel', 'Funnel')],
                  onChanged: (value) =>
                      setState(() => _report = value ?? 'funnel'),
                ),
                const SizedBox(height: AppSpacing.md),
                AppTextField(
                  controller: _label,
                  label: 'Label (optional)',
                  hint: 'e.g. Investor deck',
                  icon: Icons.label_outline_rounded,
                ),
                const SizedBox(height: AppSpacing.md),
                AppSearchableSelect<int?>(
                  value: _expiryDays,
                  label: 'Expiry',
                  icon: Icons.event_outlined,
                  items: const [
                    AppSearchableItem<int?>(30, '30 days'),
                    AppSearchableItem<int?>(90, '90 days'),
                    AppSearchableItem<int?>(365, '1 year'),
                    AppSearchableItem<int?>(null, 'Never (revoke-only)'),
                  ],
                  onChanged: (value) => setState(() => _expiryDays = value),
                ),
              ],
            ),
          ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.all(AppSpacing.lg),
          child: LayoutBuilder(
            builder: (context, constraints) {
              if (constraints.maxWidth < 340) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    cancel,
                    const SizedBox(height: AppSpacing.sm),
                    create,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: cancel),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(child: create),
                ],
              );
            },
          ),
        ),
      ],
    );
  }
}

// The public embed view used to live here: EmbedPublicView, EmbedPublicLoading,
// EmbedPublicUnavailable, EmbedPublicTable and a private _EmbedPublicStyle
// holding five raw hexes. It moved to `embed_public_view.dart` on 28-Aug-2026
// when `/embed/:token` became the first screen built from the design contract
// (`D-027`). Two implementations of one screen is the ambiguity this programme
// exists to remove, so it was moved rather than copied. This file keeps only
// the ADMIN manager UI, which is not adopted and still uses the legacy theme.
