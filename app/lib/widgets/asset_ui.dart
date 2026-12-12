import 'package:flutter/material.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/inr_format.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'dynamic_schema_value.dart';

String assetStatusLabel(String status) => switch (status) {
  'pending_acknowledgement' => 'Pending acknowledgement',
  'active' => 'Active',
  'available' => 'Available',
  'partially_assigned' => 'Partially assigned',
  'fully_assigned' => 'Fully assigned',
  'assigned' => 'Assigned',
  'return_pending' => 'Return pending',
  'replacement_pending' => 'Replacement pending',
  'in_repair' || 'under_repair' => 'In repair',
  'lost' => 'Lost',
  'written_off' => 'Written off',
  'retired' => 'Retired',
  'closed' => 'Closed',
  'pending' => 'Pending',
  'approved' => 'Approved',
  'rejected' => 'Rejected',
  'fulfilled' => 'Fulfilled',
  'cancelled' => 'Cancelled',
  'proposed' => 'Proposed',
  'acknowledged' => 'Acknowledged',
  'disputed' => 'Disputed',
  'waived' => 'Waived',
  'partially_applied' => 'Partially applied',
  'settled' => 'Settled',
  _ => _titleCase(status),
};

String assetRequestTypeLabel(String type) => switch (type) {
  'return' => 'Return',
  'repair' => 'Repair',
  'replacement' => 'Replacement',
  'incident' => 'Incident',
  _ => _titleCase(type),
};

String assetEventLabel(String eventType) => switch (eventType) {
  'asset.created' => 'Asset created',
  'asset.updated' => 'Asset updated',
  'asset.stock_adjusted' => 'Stock adjusted',
  'asset.issued' => 'Asset issued',
  'asset.acknowledged' => 'Handover acknowledged',
  'asset.handover_disputed' => 'Handover disputed',
  'asset.request_created' => 'Request created',
  'asset.request_decided' => 'Request decided',
  'asset.request_cancelled' => 'Request cancelled',
  'asset.request_fulfilled' => 'Request fulfilled',
  'asset.returned' => 'Asset returned',
  'asset.replaced' => 'Asset replaced',
  'asset.transferred' => 'Custody transferred',
  'asset.recovery_proposed' => 'Recovery proposed',
  'asset.repair_completed' => 'Repair completed',
  'asset.retired' => 'Asset retired',
  _ => _titleCase(eventType.replaceFirst('asset.', '')),
};

AppChipVariant assetStatusVariant(String status) => switch (status) {
  'active' ||
  'available' ||
  'fully_assigned' ||
  'assigned' ||
  'approved' ||
  'fulfilled' ||
  'acknowledged' ||
  'settled' => AppChipVariant.success,
  'pending' ||
  'pending_acknowledgement' ||
  'partially_assigned' ||
  'return_pending' ||
  'replacement_pending' ||
  'in_repair' ||
  'under_repair' ||
  'proposed' ||
  'partially_applied' => AppChipVariant.warning,
  'rejected' ||
  'cancelled' ||
  'disputed' ||
  'lost' ||
  'written_off' => AppChipVariant.danger,
  _ => AppChipVariant.neutral,
};

IconData assetStatusIcon(String status) => switch (status) {
  'active' ||
  'available' ||
  'fully_assigned' ||
  'assigned' => Icons.check_circle_outline_rounded,
  'pending' || 'pending_acknowledgement' => Icons.schedule_rounded,
  'partially_assigned' => Icons.pie_chart_outline_rounded,
  'return_pending' => Icons.assignment_return_outlined,
  'replacement_pending' => Icons.swap_horiz_rounded,
  'in_repair' || 'under_repair' => Icons.build_outlined,
  'lost' => Icons.report_problem_outlined,
  'written_off' => Icons.delete_outline_rounded,
  'approved' || 'acknowledged' => Icons.verified_outlined,
  'fulfilled' || 'settled' => Icons.task_alt_rounded,
  'rejected' || 'cancelled' => Icons.cancel_outlined,
  'disputed' => Icons.report_problem_outlined,
  'retired' || 'closed' || 'waived' => Icons.archive_outlined,
  _ => Icons.info_outline_rounded,
};

class AssetWorkspaceSwitcher extends StatelessWidget {
  const AssetWorkspaceSwitcher({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final AssetWorkspace value;
  final List<AssetWorkspace> options;
  final ValueChanged<AssetWorkspace> onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (final option in options) ...[
            if (option != options.first) const SizedBox(width: AppSpacing.sm),
            _WorkspaceItem(
              option: option,
              selected: value == option,
              onTap: () => onChanged(option),
            ),
          ],
          SizedBox(width: colors.isDark ? AppSpacing.xs : 0),
        ],
      ),
    );
  }
}

class AssetSectionOption<T> {
  const AssetSectionOption({
    required this.value,
    required this.label,
    required this.icon,
  });

  final T value;
  final String label;
  final IconData icon;
}

/// Generic lifecycle view switcher for My Assets and detail sheets. This is a
/// view selector, never a data filter, so a compact segmented treatment is
/// appropriate and stays horizontally scrollable on narrow screens.
class AssetSectionSwitcher<T> extends StatelessWidget {
  const AssetSectionSwitcher({
    super.key,
    required this.value,
    required this.options,
    required this.onChanged,
  });

  final T value;
  final List<AssetSectionOption<T>> options;
  final ValueChanged<T> onChanged;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        children: [
          for (var index = 0; index < options.length; index++) ...[
            if (index > 0) const SizedBox(width: AppSpacing.sm),
            _AssetSectionItem<T>(
              option: options[index],
              selected: value == options[index].value,
              onTap: () => onChanged(options[index].value),
            ),
          ],
        ],
      ),
    );
  }
}

class _AssetSectionItem<T> extends StatelessWidget {
  const _AssetSectionItem({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final AssetSectionOption<T> option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final surface = context.isHrmsClay ? clay.recessed : colors.surface;
    final ink = selected
        ? (context.isHrmsClay
              ? clay.semanticInk(AppColors.primary, background: surface)
              : AppColors.primary)
        : colors.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: AnimatedContainer(
            duration: AppDuration.hover,
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: context.isHrmsClay
                ? clay.recessedDecoration(
                    focused: selected,
                    focusColor: ink,
                    radius: AppRadius.pill,
                  )
                : BoxDecoration(
                    color: selected
                        ? AppColors.primary.withValues(
                            alpha: colors.isDark ? 0.20 : 0.10,
                          )
                        : colors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: selected ? AppColors.primary : colors.border,
                    ),
                  ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(option.icon, size: 17, color: ink),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  option.label,
                  style: TextStyle(
                    color: ink,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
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

class _WorkspaceItem extends StatelessWidget {
  const _WorkspaceItem({
    required this.option,
    required this.selected,
    required this.onTap,
  });

  final AssetWorkspace option;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final accent = selected
        ? (context.isHrmsClay
              ? clay.semanticInk(AppColors.primary, background: clay.recessed)
              : AppColors.primary)
        : colors.textSecondary;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: AnimatedContainer(
            duration: AppDuration.hover,
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: context.isHrmsClay
                ? clay.recessedDecoration(
                    focused: selected,
                    focusColor: accent,
                    radius: AppRadius.pill,
                  )
                : BoxDecoration(
                    color: selected
                        ? AppColors.primary.withValues(
                            alpha: colors.isDark ? 0.20 : 0.10,
                          )
                        : colors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.pill),
                    border: Border.all(
                      color: selected ? AppColors.primary : colors.border,
                    ),
                  ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(_workspaceIcon(option), size: 17, color: accent),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  option.label,
                  style: TextStyle(
                    color: accent,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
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

class AssetRecordCard extends StatelessWidget {
  const AssetRecordCard({
    super.key,
    required this.record,
    required this.onOpen,
    this.customFields = const [],
  });

  final AssetRecord record;
  final VoidCallback onOpen;
  final List<AssetFieldDefinition> customFields;

  @override
  Widget build(BuildContext context) {
    return AssetDataCard(
      title: record.assetCode,
      leadingIcon: Icons.inventory_2_outlined,
      status: record.operationalStatus,
      onTap: onOpen,
      action: AppButton(
        label: 'View asset',
        icon: Icons.chevron_right_rounded,
        variant: AppButtonVariant.tertiary,
        forceIconOnly: true,
        onPressed: onOpen,
      ),
      values: [
        AssetLabelValue(label: 'Asset type', value: record.assetTypeName),
        AssetLabelValue(label: 'Branch', value: _value(record.branchName)),
        AssetLabelValue(
          label: 'Tracking mode',
          value: record.trackingMode.label,
        ),
        AssetLabelValue(
          label: 'On-hand',
          value: assetQuantity(record.onHandQuantity),
        ),
        AssetLabelValue(
          label: 'Assigned quantity',
          value: assetQuantity(record.assignedQuantity),
        ),
        AssetLabelValue(
          label: 'Availability',
          value: assetQuantity(record.availableQuantity),
        ),
        for (final field in customFields)
          AssetLabelValue(
            label: field.label,
            value: _registerFieldValue(field, record.fieldValues[field.id]),
          ),
        AssetLabelValue(label: 'Updated on', value: _date(record.updatedAt)),
      ],
    );
  }
}

String _registerFieldValue(AssetFieldDefinition field, Object? value) {
  if ((field.type == AssetFieldType.image ||
          field.type == AssetFieldType.privateDocument) &&
      value is Iterable) {
    final names = value
        .map(
          (item) =>
              item is Map ? item['file_name'] ?? item['name'] ?? '' : item,
        )
        .map((item) => item.toString().trim())
        .where((item) => item.isNotEmpty)
        .toList();
    return names.isEmpty ? '—' : names.join(', ');
  }
  return DynamicSchemaValueFormatter.display(field, value, empty: '—');
}

class AssetAssignmentCard extends StatelessWidget {
  const AssetAssignmentCard({
    super.key,
    required this.assignment,
    this.onOpen,
    this.primaryAction,
    this.secondaryAction,
  });

  final AssetAssignment assignment;
  final VoidCallback? onOpen;
  final Widget? primaryAction;
  final Widget? secondaryAction;

  @override
  Widget build(BuildContext context) {
    return AssetDataCard(
      title: assignment.assetCode,
      leadingIcon: Icons.assignment_ind_outlined,
      status: assignment.status,
      onTap: onOpen,
      values: [
        AssetLabelValue(label: 'Asset type', value: assignment.assetTypeName),
        AssetLabelValue(
          label: 'Employee code',
          value: _value(assignment.employeeCode),
        ),
        AssetLabelValue(label: 'Employee', value: assignment.employeeName),
        AssetLabelValue(label: 'Branch', value: _value(assignment.branchName)),
        AssetLabelValue(
          label: 'Quantity',
          value: assetQuantity(assignment.quantity),
        ),
        AssetLabelValue(
          label: 'Issue date',
          value: _date(assignment.issueDate),
        ),
        AssetLabelValue(
          label: 'Expected return',
          value: _date(assignment.expectedReturnDate),
        ),
      ],
      footer: primaryAction == null && secondaryAction == null
          ? null
          : Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: [?secondaryAction, ?primaryAction],
            ),
    );
  }
}

class AssetRequestCard extends StatelessWidget {
  const AssetRequestCard({
    super.key,
    required this.request,
    this.onOpen,
    this.actions = const [],
  });

  final AssetRequest request;
  final VoidCallback? onOpen;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    return AssetDataCard(
      title: assetRequestTypeLabel(request.requestType),
      leadingIcon: Icons.support_agent_outlined,
      status: request.status,
      onTap: onOpen,
      values: [
        AssetLabelValue(
          label: 'Employee code',
          value: _value(request.employeeCode),
        ),
        AssetLabelValue(label: 'Employee', value: request.employeeName),
        AssetLabelValue(label: 'Branch', value: _value(request.branchName)),
        AssetLabelValue(label: 'Asset code', value: _value(request.assetCode)),
        AssetLabelValue(
          label: 'Asset type',
          value: _value(request.assetTypeName),
        ),
        AssetLabelValue(label: 'Requested on', value: _date(request.createdAt)),
      ],
      footer: actions.isEmpty
          ? null
          : Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: actions,
            ),
    );
  }
}

class AssetRecoveryCard extends StatelessWidget {
  const AssetRecoveryCard({
    super.key,
    required this.recovery,
    this.onOpen,
    this.actions = const [],
  });

  final AssetRecovery recovery;
  final VoidCallback? onOpen;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final proposed = num.tryParse(recovery.proposedAmount ?? '');
    final outstanding = num.tryParse(recovery.outstandingAmount ?? '');
    return AssetDataCard(
      title: _value(recovery.assetCode, fallback: 'Asset recovery'),
      leadingIcon: Icons.currency_rupee_rounded,
      status: recovery.status,
      onTap: onOpen,
      values: [
        AssetLabelValue(
          label: 'Proposed amount',
          value: proposed == null ? 'Restricted' : '₹${inr(proposed)}',
        ),
        AssetLabelValue(
          label: 'Outstanding amount',
          value: outstanding == null ? 'Restricted' : '₹${inr(outstanding)}',
        ),
        AssetLabelValue(
          label: 'Reason',
          value: _value(recovery.reasonCategory),
        ),
        AssetLabelValue(
          label: 'Proposed on',
          value: _date(recovery.proposedAt),
        ),
      ],
      footer: actions.isEmpty
          ? null
          : Wrap(
              alignment: WrapAlignment.end,
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: actions,
            ),
    );
  }
}

class AssetTypeCard extends StatelessWidget {
  const AssetTypeCard({
    super.key,
    required this.type,
    required this.onEdit,
    this.onDuplicate,
    this.onToggleActive,
  });

  final AssetType type;
  final VoidCallback onEdit;
  final VoidCallback? onDuplicate;
  final VoidCallback? onToggleActive;

  @override
  Widget build(BuildContext context) {
    return AssetDataCard(
      title: type.name,
      leadingIcon: Icons.category_outlined,
      status: type.isActive ? 'active' : 'retired',
      onTap: onEdit,
      values: [
        AssetLabelValue(label: 'Type code', value: type.code),
        AssetLabelValue(label: 'Tracking mode', value: type.trackingMode.label),
        AssetLabelValue(label: 'Return policy', value: type.returnPolicy.label),
        AssetLabelValue(
          label: 'Published revision',
          value: type.currentPublishedRevision?.toString() ?? 'Not published',
        ),
        AssetLabelValue(label: 'Assets', value: '${type.assetCount}'),
        AssetLabelValue(
          label: 'Available quantity',
          value: assetQuantity(type.availableQuantity),
        ),
      ],
      footer: Wrap(
        alignment: WrapAlignment.end,
        spacing: AppSpacing.sm,
        runSpacing: AppSpacing.sm,
        children: [
          if (onDuplicate != null)
            AppButton(
              label: 'Duplicate',
              icon: Icons.copy_outlined,
              variant: AppButtonVariant.secondary,
              onPressed: onDuplicate,
            ),
          if (onToggleActive != null)
            AppButton(
              label: type.isActive ? 'Deactivate' : 'Activate',
              icon: type.isActive
                  ? Icons.toggle_off_outlined
                  : Icons.toggle_on_outlined,
              variant: type.isActive
                  ? AppButtonVariant.danger
                  : AppButtonVariant.secondary,
              onPressed: onToggleActive,
            ),
          AppButton(
            label: 'Edit draft',
            icon: Icons.edit_outlined,
            onPressed: onEdit,
          ),
        ],
      ),
    );
  }
}

/// Shared compact operational row-card used only below the data-table
/// breakpoint. Each business field remains an atomic label/value pair.
class AssetDataCard extends StatelessWidget {
  const AssetDataCard({
    super.key,
    required this.title,
    required this.leadingIcon,
    required this.status,
    required this.values,
    this.action,
    this.footer,
    this.onTap,
  });

  final String title;
  final IconData leadingIcon;
  final String status;
  final List<AssetLabelValue> values;
  final Widget? action;
  final Widget? footer;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final card = Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: context.isHrmsClay
          ? context.hrmsClay.raisedDecoration(compact: true)
          : BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.lg),
              border: Border.all(color: colors.border),
            ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(leadingIcon, size: 20, color: colors.textSecondary),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 150),
                child: AppChip(
                  label: assetStatusLabel(status),
                  variant: assetStatusVariant(status),
                  icon: assetStatusIcon(status),
                ),
              ),
              if (action != null) ...[
                const SizedBox(width: AppSpacing.xs),
                action!,
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 560;
              if (!wide) {
                return Column(
                  children: [
                    for (var index = 0; index < values.length; index++) ...[
                      values[index],
                      if (index < values.length - 1)
                        const SizedBox(height: AppSpacing.sm),
                    ],
                  ],
                );
              }
              return Wrap(
                spacing: AppSpacing.lg,
                runSpacing: AppSpacing.md,
                children: [
                  for (final value in values)
                    SizedBox(
                      width: (constraints.maxWidth - AppSpacing.lg) / 2,
                      child: value,
                    ),
                ],
              );
            },
          ),
          if (footer != null) ...[
            const SizedBox(height: AppSpacing.md),
            Divider(height: 1, color: colors.softBorder),
            const SizedBox(height: AppSpacing.md),
            footer!,
          ],
        ],
      ),
    );
    if (onTap == null) return card;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        child: card,
      ),
    );
  }
}

class AssetLabelValue extends StatelessWidget {
  const AssetLabelValue({super.key, required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 124,
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            value,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ],
    );
  }
}

IconData _workspaceIcon(AssetWorkspace workspace) => switch (workspace) {
  AssetWorkspace.register => Icons.inventory_2_outlined,
  AssetWorkspace.assignments => Icons.assignment_ind_outlined,
  AssetWorkspace.requests => Icons.support_agent_outlined,
  AssetWorkspace.types => Icons.schema_outlined,
};

String _date(Object? value) {
  final formatted = formatDate(value);
  return formatted.isEmpty ? '—' : formatted;
}

String _value(String? value, {String fallback = '—'}) {
  final text = value?.trim() ?? '';
  return text.isEmpty ? fallback : text;
}

String _titleCase(String value) => value
    .split('_')
    .where((part) => part.isNotEmpty)
    .map((part) => '${part[0].toUpperCase()}${part.substring(1)}')
    .join(' ');

/// Canonical stock/custody quantity display. PostgreSQL stores up to three
/// decimal places; whole units stay compact while fractional consumables are
/// never truncated or padded with meaningless zeroes.
String assetQuantity(num value) => value
    .toStringAsFixed(3)
    .replaceFirst(RegExp(r'0+$'), '')
    .replaceFirst(RegExp(r'\.$'), '');
