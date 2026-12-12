import 'package:flutter/material.dart';

import '../core/date_format.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../models/whatsapp_template.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_side_sheet.dart';
import 'whatsapp_message_preview.dart';

/// Shared template summary used by the management grid and any future picker.
/// The page supplies data/actions; this widget owns the visual language.
class WhatsAppTemplateCard extends StatelessWidget {
  const WhatsAppTemplateCard({
    super.key,
    required this.template,
    required this.onOpen,
    this.onUse,
  });

  final WhatsAppTemplate template;
  final VoidCallback onOpen;
  final VoidCallback? onUse;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final visual = whatsappTemplateStatusVisual(template.status);
    return Semantics(
      button: true,
      label: 'Open ${template.name} template details',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onOpen,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: Container(
            height: double.infinity,
            padding: const EdgeInsets.all(AppSpacing.lg),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.softBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: AppColors.whatsapp.withValues(alpha: 0.11),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      child: const Icon(
                        Icons.chat_bubble_outline_rounded,
                        color: AppColors.whatsapp,
                        size: 19,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        template.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    AppChip(
                      label: template.status.label,
                      variant: visual.$1,
                      icon: visual.$2,
                      dense: true,
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Wrap(
                  spacing: AppSpacing.xs,
                  runSpacing: AppSpacing.xs,
                  children: [
                    AppChip(
                      label: template.category,
                      variant: AppChipVariant.info,
                      icon: Icons.sell_outlined,
                      dense: true,
                    ),
                    AppChip(
                      label: template.language.toUpperCase(),
                      icon: Icons.language_rounded,
                      dense: true,
                    ),
                    if (template.qualityRating != null)
                      AppChip(
                        label: 'Quality ${template.qualityRating}',
                        variant: whatsappTemplateQualityVariant(
                          template.qualityRating!,
                        ),
                        icon: Icons.star_outline_rounded,
                        dense: true,
                      ),
                    ...whatsappTemplateShapeChips(template),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  template.body,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                if (template.status == WaTemplateStatus.rejected &&
                    template.rejectionReason != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    template.rejectionReason!,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.errorInk,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                const Spacer(),
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        _updatedLabel(template),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textTertiary,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    if (onUse != null)
                      AppButton(
                        label: 'Use in campaign',
                        icon: Icons.campaign_outlined,
                        variant: AppButtonVariant.tertiary,
                        onPressed: onUse,
                      )
                    else
                      Icon(
                        Icons.chevron_right_rounded,
                        color: colors.textSecondary,
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  static String _updatedLabel(WhatsAppTemplate template) {
    final date = formatDate(template.updatedAt ?? template.createdAt);
    return date.isEmpty ? 'Status from workspace' : 'Updated $date';
  }
}

Future<void> showWhatsAppTemplateDetails(
  BuildContext context, {
  required WhatsAppTemplate template,
  VoidCallback? onUse,
}) async {
  await showAppSideSheet<void>(
    context,
    child: _WhatsAppTemplateDetails(template: template, onUse: onUse),
  );
}

Future<void> showWhatsAppTemplatesGuide(BuildContext context) async {
  await showAppFormDialog<void>(
    context,
    child: const _WhatsAppTemplatesGuide(),
  );
}

class _WhatsAppTemplatesGuide extends StatelessWidget {
  const _WhatsAppTemplatesGuide();

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      child: Padding(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.article_outlined, color: AppColors.whatsapp),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'WhatsApp templates guide',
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
            const _GuideStep(
              number: '1',
              title: 'Create',
              body:
                  'Choose the language and category, then write the exact message Meta will review.',
            ),
            const _GuideStep(
              number: '2',
              title: 'Review status',
              body:
                  'Pending is waiting for Meta. Rejected and paused templates need attention. Only Approved templates can be used in campaigns.',
            ),
            const _GuideStep(
              number: '3',
              title: 'Sync with Meta',
              body:
                  'Use Sync with Meta when you need the latest review or quality status. A failed sync keeps the existing workspace data visible.',
            ),
            const _GuideStep(
              number: '4',
              title: 'Use safely',
              body:
                  'Campaign sends still check consent, phone availability, connection readiness, and template-variable data for every recipient.',
            ),
            const SizedBox(height: AppSpacing.lg),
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

class _GuideStep extends StatelessWidget {
  const _GuideStep({
    required this.number,
    required this.title,
    required this.body,
  });

  final String number;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: AppSpacing.md),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: AppColors.primary.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(AppRadius.pill),
          ),
          child: Text(
            number,
            style: const TextStyle(
              color: AppColors.primary,
              fontWeight: FontWeight.w800,
            ),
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

class _WhatsAppTemplateDetails extends StatelessWidget {
  const _WhatsAppTemplateDetails({required this.template, this.onUse});

  final WhatsAppTemplate template;
  final VoidCallback? onUse;

  @override
  Widget build(BuildContext context) {
    final visual = whatsappTemplateStatusVisual(template.status);
    return AppSideSheetScaffold(
      title: template.name,
      onClose: () => Navigator.of(context).pop(),
      bottomNavigationBar: onUse == null
          ? null
          : SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.all(AppSpacing.lg),
                child: AppButton(
                  label: 'Use in campaign',
                  icon: Icons.campaign_outlined,
                  fullWidth: true,
                  onPressed: () {
                    Navigator.of(context).pop();
                    onUse!();
                  },
                ),
              ),
            ),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              AppChip(
                label: template.status.label,
                variant: visual.$1,
                icon: visual.$2,
              ),
              AppChip(
                label: template.category,
                variant: AppChipVariant.info,
                icon: Icons.sell_outlined,
              ),
              AppChip(
                label: template.language.toUpperCase(),
                icon: Icons.language_rounded,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          WhatsAppMessagePreview(
            body: template.body,
            headerType: template.headerType,
            headerText: template.headerText,
            headerMediaUrl: template.headerMediaUrl,
            footerText: template.footerText,
            buttons: template.buttons,
          ),
          if (template.needsSendInput) ...[
            const SizedBox(height: AppSpacing.lg),
            _DetailBlock(
              label: 'Filled when sending',
              value: _sendInputsSummary(template),
            ),
          ],
          if (template.rejectionReason != null) ...[
            const SizedBox(height: AppSpacing.md),
            _DetailBlock(
              label: 'Meta feedback',
              value: template.rejectionReason!,
              danger: true,
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          _MetadataRow('Quality', template.qualityRating ?? 'Not rated'),
          _MetadataRow(
            'Updated',
            formatDateTime(template.updatedAt ?? template.createdAt).isEmpty
                ? 'Not available'
                : formatDateTime(template.updatedAt ?? template.createdAt),
          ),
          if (template.metaTemplateId != null)
            _MetadataRow('Meta template ID', template.metaTemplateId!),
        ],
      ),
    );
  }
}

/// One line per send-time input: variables (with their binding), the location pin, and button
/// values — the same facts the fill sheet asks for.
String _sendInputsSummary(WhatsAppTemplate t) {
  String bindingLabel(String key) {
    final b = t.variableMap?[key];
    if (b == null || b == '__manual__') return 'typed when sending';
    if (b.startsWith('cf:')) return 'from custom field ${b.substring(3)}';
    return 'from contact ${b.replaceAll('_', ' ')}';
  }

  final lines = <String>[
    if (t.headerVariable != null)
      'Header ${waIsPositionalKey(t.headerVariable!) ? '{{${t.headerVariable}}}' : t.headerVariable} — ${bindingLabel(t.headerVariable!)}',
    for (final k in t.bodyVariables)
      '${waIsPositionalKey(k) ? '{{$k}}' : k} — ${bindingLabel(k)}',
    if (t.hasLocationHeader) 'Location pin — coordinates, place name, address',
    for (final b in t.buttonInputs)
      b.isUrl
          ? 'Link ending for “${b.text}”'
          : 'OTP code for the Copy code button',
  ];
  return lines.join('\n');
}

/// Compact chips describing a template's shape: header kind, variable count, button count.
List<Widget> whatsappTemplateShapeChips(WhatsAppTemplate template) {
  final variables =
      template.bodyVariables.length + (template.headerVariable != null ? 1 : 0);
  return [
    if (template.headerKindLabel != null)
      AppChip(
        label: template.headerKindLabel!.replaceAll(' header', ''),
        icon: switch (template.headerType) {
          'IMAGE' => Icons.image_outlined,
          'VIDEO' => Icons.videocam_outlined,
          'DOCUMENT' => Icons.description_outlined,
          'LOCATION' => Icons.location_on_outlined,
          _ => Icons.title_rounded,
        },
        dense: true,
      ),
    if (variables > 0)
      AppChip(
        label: '$variables variable${variables == 1 ? '' : 's'}',
        icon: Icons.data_object_rounded,
        dense: true,
      ),
    if (template.buttons.isNotEmpty)
      AppChip(
        label:
            '${template.buttons.length} button${template.buttons.length == 1 ? '' : 's'}',
        icon: Icons.smart_button_outlined,
        dense: true,
      ),
  ];
}

class _DetailBlock extends StatelessWidget {
  const _DetailBlock({
    required this.label,
    required this.value,
    this.danger = false,
  });

  final String label;
  final String value;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final color = danger ? AppColors.error : AppColors.primary;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.18)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            value,
            style: TextStyle(
              color: danger ? AppColors.errorInk : context.colors.textPrimary,
              height: 1.45,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetadataRow extends StatelessWidget {
  const _MetadataRow(this.label, this.value);

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 112,
          child: Text(
            label,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        Expanded(
          child: Text(
            value,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}

(AppChipVariant, IconData) whatsappTemplateStatusVisual(
  WaTemplateStatus status,
) => switch (status) {
  WaTemplateStatus.pending => (
    AppChipVariant.warning,
    Icons.hourglass_top_rounded,
  ),
  WaTemplateStatus.approved => (
    AppChipVariant.success,
    Icons.check_circle_outline_rounded,
  ),
  WaTemplateStatus.rejected => (AppChipVariant.danger, Icons.cancel_outlined),
  WaTemplateStatus.paused => (
    AppChipVariant.neutral,
    Icons.pause_circle_outline_rounded,
  ),
  WaTemplateStatus.disabled => (AppChipVariant.neutral, Icons.block_rounded),
  WaTemplateStatus.unknown => (
    AppChipVariant.neutral,
    Icons.help_outline_rounded,
  ),
};

AppChipVariant whatsappTemplateQualityVariant(String rating) =>
    switch (rating) {
      'HIGH' => AppChipVariant.success,
      'MEDIUM' => AppChipVariant.warning,
      'LOW' => AppChipVariant.danger,
      _ => AppChipVariant.neutral,
    };
