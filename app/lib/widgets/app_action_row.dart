import 'package:flutter/material.dart';

import '../core/responsive.dart';
import '../core/theme.dart';
import 'app_button.dart';

/// One action in an [AppActionRow].
class AppActionItem {
  const AppActionItem({
    required this.label,
    required this.icon,
    required this.onPressed,
    this.key,
    this.variant = AppButtonVariant.secondary,
    this.loading = false,
  });

  final Key? key;
  final String label;
  final IconData icon;
  final VoidCallback? onPressed;
  final AppButtonVariant variant;
  final bool loading;
}

/// A row of related actions that never stacks into a column on a phone.
///
/// Desktop/tablet (`!context.isCompact`): labelled [AppButton]s in a wrapping row.
/// Compact (mobile nav active, `<=900`): the same actions as one horizontal row of
/// icon-only buttons — each keeps its tooltip + semantic label. With more
/// actions than fit, the row wraps to a second line of
/// icons rather than overflowing; it never becomes a tower of text buttons.
///
/// Owner ask 22-Aug-2026: Settings / CRM Settings device cards stacked four full-width
/// text buttons on mobile — this shared row is the single replacement for that pattern.
class AppActionRow extends StatelessWidget {
  const AppActionRow({
    super.key,
    required this.items,
    this.alignment = WrapAlignment.start,
  });

  final List<AppActionItem> items;
  final WrapAlignment alignment;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final compact = context.isCompact;
    return Wrap(
      alignment: alignment,
      spacing: compact ? AppSpacing.sm : AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        for (final item in items)
          AppButton(
            key: item.key,
            label: item.label,
            icon: item.icon,
            variant: item.variant,
            loading: item.loading,
            forceIconOnly: compact,
            keepLabelOnMobile: !compact,
            onPressed: item.onPressed,
          ),
      ],
    );
  }
}
