import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../models/leave_type.dart';
import 'app_button.dart';
import 'app_chip.dart';

/// Shared card + archived disclosure for the bounded Leave Types catalogue.
/// The page owns data/loading/mutations; this widget owns the one consistent,
/// overflow-safe visual/action treatment in light and dark themes.
class LeaveTypeCatalogCard extends StatefulWidget {
  const LeaveTypeCatalogCard({
    super.key,
    required this.type,
    this.onEdit,
    this.onArchive,
    this.onRestore,
    this.onDelete,
    this.onManageAssignments,
    this.canWrite = false,
  });

  final LeaveType type;
  final VoidCallback? onEdit;
  final VoidCallback? onArchive;
  final VoidCallback? onRestore;
  final VoidCallback? onDelete;
  final VoidCallback? onManageAssignments;
  final bool canWrite;

  @override
  State<LeaveTypeCatalogCard> createState() => _LeaveTypeCatalogCardState();
}

class _LeaveTypeCatalogCardState extends State<LeaveTypeCatalogCard> {
  bool _hover = false;

  bool get _isSystemType => widget.type.key.toUpperCase() == 'COMP_OFF';

  static String _num(double n) =>
      n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(1);

  String get _ruleLabel {
    final t = widget.type;
    return switch (t.accrualPattern) {
      'monthly' => '${_num(t.defaultEntitlementAmount)}/month · recurring',
      'annual' => '${_num(t.defaultAnnualQuota)}/yr · full at year start',
      'on_join' => '${_num(t.defaultAnnualQuota)} days · on joining',
      'per_present_days' =>
        'Earns 1 per ${t.accrualEveryNPresentDays ?? '?'} present days',
      'on_earn' => 'Earned from off-day work (comp-off)',
      _ => t.accrualPattern,
    };
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.type;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final iconSurface = clayEnabled
        ? clay.semanticSurface(AppColors.primary, strong: true)
        : AppColors.primary.withValues(alpha: 0.10);
    final activeIconInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: iconSurface)
        : AppColors.primary;

    return MouseRegion(
      cursor: widget.onEdit != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: AnimatedContainer(
        duration: AppDuration.hover,
        curve: AppCurve.standard,
        transform: _hover
            ? Matrix4.translationValues(0, -2, 0)
            : Matrix4.identity(),
        decoration: clayEnabled
            ? clay.raisedDecoration(hovered: _hover)
            : BoxDecoration(
                color: context.colors.surface,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(
                  color: _hover ? AppBorders.cardHover : context.colors.border,
                ),
                boxShadow: _hover ? AppShadow.cardHover : AppShadow.cardRest,
              ),
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: InkWell(
            onTap: widget.onEdit,
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.lg),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 44,
                    height: 44,
                    alignment: Alignment.center,
                    decoration: clayEnabled
                        ? BoxDecoration(
                            color: iconSurface,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                            border: Border.all(
                              color: clay.semanticBorder(AppColors.primary),
                            ),
                          )
                        : BoxDecoration(
                            color: iconSurface,
                            borderRadius: BorderRadius.circular(AppRadius.md),
                          ),
                    child: Icon(
                      t.isActive
                          ? Icons.event_note_rounded
                          : Icons.archive_outlined,
                      color: t.isActive
                          ? activeIconInk
                          : context.colors.textSecondary,
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.xs,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              t.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: context.colors.textPrimary,
                                fontWeight: FontWeight.w700,
                                fontSize: 15,
                              ),
                            ),
                            AppChip(
                              label: t.key,
                              variant: AppChipVariant.neutral,
                              dense: true,
                            ),
                            if (!t.isActive)
                              const AppChip(
                                label: 'Archived',
                                variant: AppChipVariant.neutral,
                                dense: true,
                              ),
                          ],
                        ),
                        const SizedBox(height: AppSpacing.xs),
                        Text(
                          _ruleLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.colors.textSecondary,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: AppSpacing.sm),
                        Wrap(
                          spacing: AppSpacing.sm,
                          runSpacing: AppSpacing.xs,
                          children: [
                            AppChip(
                              label: t.isPaid ? 'Paid' : 'Unpaid (LWP)',
                              icon: t.isPaid
                                  ? Icons.currency_rupee_rounded
                                  : Icons.money_off_csred_rounded,
                              variant: t.isPaid
                                  ? AppChipVariant.success
                                  : AppChipVariant.warning,
                              dense: true,
                            ),
                            if (t.genderRestriction != null)
                              AppChip(
                                label: t.genderRestriction == 'female'
                                    ? 'Female only'
                                    : 'Male only',
                                icon: Icons.person_outline_rounded,
                                variant: AppChipVariant.neutral,
                                dense: true,
                              ),
                            if (t.requestsCount > 0)
                              AppChip(
                                label:
                                    '${t.requestsCount} request${t.requestsCount == 1 ? '' : 's'}'
                                    '${t.pendingCount > 0 ? ' · ${t.pendingCount} pending' : ''}',
                                icon: Icons.history_rounded,
                                variant: AppChipVariant.neutral,
                                dense: true,
                              ),
                            AppChip(
                              label: '${t.assignedCount} assigned',
                              icon: Icons.group_outlined,
                              variant: AppChipVariant.neutral,
                              dense: true,
                            ),
                            if (_isSystemType)
                              const AppChip(
                                label: 'Payroll system',
                                icon: Icons.lock_outline_rounded,
                                variant: AppChipVariant.info,
                                dense: true,
                              ),
                            if (t.isFlexibleOff)
                              const AppChip(
                                label: 'Payroll flexible off',
                                icon: Icons.calculate_outlined,
                                variant: AppChipVariant.info,
                                dense: true,
                              ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (widget.canWrite) ...[
                    const SizedBox(width: AppSpacing.xs),
                    _actions(context),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _actions(BuildContext context) {
    final t = widget.type;
    final deleteUnavailableLabel = _isSystemType
        ? 'Payroll system policy'
        : 'Permanent delete unavailable';
    return PopupMenuButton<String>(
      tooltip: 'Actions for ${t.name}',
      icon: Icon(Icons.more_vert_rounded, color: context.colors.textSecondary),
      position: PopupMenuPosition.under,
      onSelected: (value) {
        switch (value) {
          case 'assign':
            widget.onManageAssignments?.call();
            break;
          case 'edit':
            widget.onEdit?.call();
            break;
          case 'archive':
            widget.onArchive?.call();
            break;
          case 'restore':
            widget.onRestore?.call();
            break;
          case 'delete':
            widget.onDelete?.call();
            break;
        }
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          value: 'assign',
          child: _LeaveTypeMenuRow(
            icon: Icons.group_add_outlined,
            label: 'Manage assignments',
          ),
        ),
        if (widget.onEdit != null)
          const PopupMenuItem(
            value: 'edit',
            child: _LeaveTypeMenuRow(icon: Icons.edit_outlined, label: 'Edit'),
          ),
        if (t.isActive && widget.onArchive != null)
          const PopupMenuItem(
            value: 'archive',
            child: _LeaveTypeMenuRow(
              icon: Icons.archive_outlined,
              label: 'Archive',
            ),
          ),
        if (t.isActive && widget.onArchive == null && _isSystemType)
          const PopupMenuItem(
            enabled: false,
            child: _LeaveTypeMenuRow(
              icon: Icons.lock_outline_rounded,
              label: 'Payroll system policy',
            ),
          ),
        if (!t.isActive) ...[
          const PopupMenuItem(
            value: 'restore',
            child: _LeaveTypeMenuRow(
              icon: Icons.unarchive_outlined,
              label: 'Restore',
            ),
          ),
          if (t.canDelete && !_isSystemType)
            const PopupMenuItem(
              value: 'delete',
              child: _LeaveTypeMenuRow(
                icon: Icons.delete_forever_outlined,
                label: 'Delete permanently',
              ),
            )
          else
            PopupMenuItem(
              enabled: false,
              child: _LeaveTypeMenuRow(
                icon: Icons.lock_outline_rounded,
                label: deleteUnavailableLabel,
              ),
            ),
        ],
      ],
    );
  }
}

class _LeaveTypeMenuRow extends StatelessWidget {
  const _LeaveTypeMenuRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      Icon(icon, size: 18, color: context.colors.textPrimary),
      const SizedBox(width: AppSpacing.sm),
      Flexible(
        child: Text(
          label,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: context.colors.textPrimary),
        ),
      ),
    ],
  );
}

/// Full-width collapsed owner for archived policies. Keeping this separate from
/// the active list prevents starter/history rows from filling the company UI.
class LeaveTypeArchiveDisclosure extends StatelessWidget {
  const LeaveTypeArchiveDisclosure({
    super.key,
    required this.count,
    required this.expanded,
    required this.onToggle,
    required this.children,
  });

  final int count;
  final bool expanded;
  final VoidCallback onToggle;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AppButton(
        label: expanded ? 'Hide archived ($count)' : 'Archived ($count)',
        icon: expanded
            ? Icons.keyboard_arrow_up_rounded
            : Icons.archive_outlined,
        variant: AppButtonVariant.secondary,
        fullWidth: true,
        keepLabelOnMobile: true,
        onPressed: onToggle,
      ),
      if (expanded) ...[
        const SizedBox(height: AppSpacing.md),
        for (var index = 0; index < children.length; index++) ...[
          children[index],
          if (index != children.length - 1)
            const SizedBox(height: AppSpacing.md),
        ],
      ],
    ],
  );
}
