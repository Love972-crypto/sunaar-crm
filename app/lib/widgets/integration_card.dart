import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import 'app_button.dart';
import 'app_chip.dart';

enum IntegrationStatusTone { positive, warning, neutral }

/// Shared connector doorway card used by the Integration hub.
///
/// The card owns no page-local paint recipe: its shell, status/category chips,
/// and action all come from the authenticated Clay component system.
class IntegrationCard extends StatelessWidget {
  const IntegrationCard({
    super.key,
    required this.title,
    required this.category,
    required this.description,
    required this.icon,
    required this.iconColor,
    required this.actionLabel,
    this.statusLabel,
    this.statusTone = IntegrationStatusTone.neutral,
    this.connected = false,
    this.disabled = false,
    this.onPressed,
  });

  final String title;
  final String category;
  final String description;
  final Widget icon;
  final Color iconColor;
  final String actionLabel;
  final String? statusLabel;
  final IntegrationStatusTone statusTone;
  final bool connected;
  final bool disabled;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = context.colors;
    final clay = context.hrmsClay;
    final enabled = !disabled && onPressed != null;
    final iconSurface = context.isHrmsClay
        ? clay.semanticSurface(iconColor, strong: true)
        : iconColor.withValues(alpha: colors.isDark ? 0.20 : 0.12);
    final iconInk = context.isHrmsClay
        ? clay.semanticInk(iconColor, background: iconSurface)
        : colors.isDark
        ? Color.lerp(iconColor, Colors.white, 0.45)!
        : iconColor;

    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 46,
                height: 46,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: iconSurface,
                  borderRadius: BorderRadius.circular(AppRadius.lg),
                  border: Border.all(
                    color: context.isHrmsClay
                        ? clay.semanticBorder(iconColor)
                        : iconColor.withValues(alpha: 0.28),
                  ),
                ),
                child: IconTheme(
                  data: IconThemeData(color: iconInk, size: 24),
                  child: icon,
                ),
              ),
              if (statusLabel != null) ...[
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Align(
                    alignment: Alignment.topRight,
                    child: AppChip(
                      label: statusLabel!,
                      variant: switch (statusTone) {
                        IntegrationStatusTone.positive =>
                          AppChipVariant.success,
                        IntegrationStatusTone.warning => AppChipVariant.warning,
                        IntegrationStatusTone.neutral => AppChipVariant.neutral,
                      },
                      icon: switch (statusTone) {
                        IntegrationStatusTone.positive => Icons.check_rounded,
                        IntegrationStatusTone.warning =>
                          Icons.warning_amber_rounded,
                        IntegrationStatusTone.neutral => Icons.info_outline,
                      },
                    ),
                  ),
                ),
              ] else
                const Spacer(),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.xs,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: colors.textPrimary,
                  fontWeight: FontWeight.w800,
                  height: 1.15,
                ),
              ),
              AppChip(label: category),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            description,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: colors.textSecondary,
              height: 1.35,
            ),
          ),
          const Spacer(),
          AppButton(
            label: actionLabel,
            fullWidth: true,
            keepLabelOnMobile: true,
            variant: connected && !disabled
                ? AppButtonVariant.secondary
                : AppButtonVariant.primary,
            onPressed: enabled ? onPressed : null,
          ),
        ],
      ),
    );
  }
}
