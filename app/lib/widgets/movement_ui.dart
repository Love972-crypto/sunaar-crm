import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../state/app_state.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_navigation_visual.dart';
import 'app_side_sheet.dart';
import 'app_time_picker_field.dart';
import 'brand_date_range_picker.dart';
import 'page_header.dart';

/// The Live Tracking visual language: restrained clay depth in light mode and
/// a flat bordered surface in dark mode. It deliberately reuses the shipped
/// [HrmsClayTokens] recipe—no blur, translucent glass, or low-contrast
/// neumorphism.
BoxDecoration movementClayDecoration(
  BuildContext context, {
  Color accent = AppColors.primary,
  double radius = AppRadius.lg,
  bool active = false,
}) {
  final colors = context.colors;
  if (context.isHrmsClay) {
    return context.hrmsClay.raisedDecoration(
      accent: accent,
      compact: radius == AppRadius.pill,
      radius: radius,
    );
  }
  return BoxDecoration(
    color: colors.surface,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(
      color: active
          ? accent.withValues(alpha: colors.isDark ? 0.48 : 0.28)
          : colors.softBorder,
    ),
  );
}

/// Shared raised surface for every Live Tracking card/panel.
class MovementClayCard extends StatelessWidget {
  const MovementClayCard({
    super.key,
    required this.child,
    this.accent = AppColors.primary,
    this.padding = const EdgeInsets.all(AppSpacing.lg),
    this.onTap,
    this.active = false,
    this.clipBehavior = Clip.antiAlias,
  });

  final Widget child;
  final Color accent;
  final EdgeInsetsGeometry padding;
  final VoidCallback? onTap;
  final bool active;
  final Clip clipBehavior;

  @override
  Widget build(BuildContext context) {
    final content = Container(
      clipBehavior: clipBehavior,
      padding: padding,
      decoration: movementClayDecoration(
        context,
        accent: accent,
        active: active,
      ),
      child: child,
    );
    if (onTap == null) return content;
    return Semantics(
      button: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          child: content,
        ),
      ),
    );
  }
}

/// Compact, rule-compliant page header for every tracking route. Explanatory
/// copy lives in the workflow/guide panels rather than as a decorative subtitle.
class MovementPageHeader extends StatelessWidget {
  const MovementPageHeader({
    super.key,
    required this.title,
    required this.icon,
    this.countLabel,
    this.actions = const [],
    this.showGuide = true,
  });

  final String title;
  final IconData icon;
  final String? countLabel;
  final List<Widget> actions;
  final bool showGuide;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final guide = showGuide
        ? IconButton(
            tooltip: 'Live Tracking guide',
            onPressed: () => showMovementGuide(context),
            icon: const Icon(Icons.help_outline_rounded),
          )
        : null;
    Widget titleRow({double iconSize = 42}) => Row(
      children: [
        AppNavIconBadge(
          fallbackIcon: icon,
          fallbackHue: AppColors.accentBlue,
          size: iconSize,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: context.pageTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
        ),
        if (countLabel != null) ...[
          const SizedBox(width: AppSpacing.sm),
          AppChip(label: countLabel!, variant: AppChipVariant.info),
        ],
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 520) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: titleRow(iconSize: 38)),
                  if (guide != null) ...[
                    const SizedBox(width: AppSpacing.xs),
                    guide,
                  ],
                ],
              ),
              if (actions.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                Wrap(
                  alignment: WrapAlignment.end,
                  spacing: AppSpacing.sm,
                  runSpacing: AppSpacing.sm,
                  children: actions,
                ),
              ],
            ],
          );
        }
        return PageHeaderRow(
          title: titleRow(),
          actions: [...actions, ?guide],
          showPageVisual: false,
        );
      },
    );
  }
}

class _MovementNavItem {
  const _MovementNavItem(
    this.id,
    this.label,
    this.icon,
    this.route,
    this.roles,
  );

  final String id;
  final String label;
  final IconData icon;
  final String route;
  final Set<String> roles;
}

const _movementNavItems = <_MovementNavItem>[
  _MovementNavItem(
    'movement-my',
    'My trips',
    Icons.directions_walk_outlined,
    '/app/movement/my',
    {'admin', 'manager', 'user'},
  ),
  _MovementNavItem(
    'movement-queue',
    'Approvals',
    Icons.where_to_vote_outlined,
    '/app/movement/queue',
    {'super_admin', 'admin', 'manager'},
  ),
  _MovementNavItem(
    'movement-live',
    'Live map',
    Icons.my_location_rounded,
    '/app/movement/live',
    {'super_admin', 'admin', 'manager'},
  ),
  _MovementNavItem(
    'movement-reports',
    'Trip reports',
    Icons.route_outlined,
    '/app/movement/history',
    {'super_admin', 'admin', 'manager'},
  ),
  _MovementNavItem(
    'movement-settings',
    'Settings',
    Icons.tune_outlined,
    '/app/movement/settings',
    {'super_admin', 'admin'},
  ),
];

/// Local workspace switcher. It is intentionally redundant with the desktop
/// rail because on mobile the full hierarchy lives behind More; users should
/// never need to remember where Approvals, Live, Reports, or Settings were filed.
class MovementWorkspaceNav extends StatelessWidget {
  const MovementWorkspaceNav({super.key, required this.active});

  final String active;

  @override
  Widget build(BuildContext context) {
    final role = context.watch<AppState>().currentUser?.role ?? '';
    final items = _movementNavItems
        .where((item) => item.roles.contains(role))
        .toList();
    if (items.length <= 1) return const SizedBox.shrink();
    final colors = context.colors;
    return Semantics(
      label: 'Live Tracking sections',
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Row(
          children: [
            for (var i = 0; i < items.length; i++) ...[
              if (i > 0) const SizedBox(width: AppSpacing.sm),
              _MovementNavPill(
                item: items[i],
                selected: items[i].id == active,
                colors: colors,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _MovementNavPill extends StatelessWidget {
  const _MovementNavPill({
    required this.item,
    required this.selected,
    required this.colors,
  });

  final _MovementNavItem item;
  final bool selected;
  final AppPalette colors;

  @override
  Widget build(BuildContext context) {
    final accent = selected ? AppColors.primary : AppColors.accentBlue;
    final iconInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            accent,
            background: context.hrmsClay.semanticSurface(accent),
          )
        : accent;
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: selected ? null : () => context.go(item.route),
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: AnimatedContainer(
            duration: AppDuration.hover,
            height: 44,
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            decoration: movementClayDecoration(
              context,
              accent: accent,
              radius: AppRadius.pill,
              active: selected,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(item.icon, size: 18, color: iconInk),
                const SizedBox(width: AppSpacing.sm),
                Text(
                  item.label,
                  style: TextStyle(
                    color: selected
                        ? AppNavColors.activeInk(colors, AppColors.primary)
                        : colors.textSecondary,
                    fontSize: 12.5,
                    fontWeight: selected ? FontWeight.w800 : FontWeight.w700,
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

/// Makes the employee journey visible: request, approval, phone tracking, done.
class MovementWorkflowStrip extends StatelessWidget {
  const MovementWorkflowStrip({
    super.key,
    required this.currentStep,
    this.failed = false,
  });

  final int currentStep;
  final bool failed;

  static const _labels = ['Request', 'Approval', 'Track on phone', 'Complete'];
  static const _icons = [
    Icons.edit_note_rounded,
    Icons.fact_check_outlined,
    Icons.location_searching_rounded,
    Icons.flag_outlined,
  ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth < 560 ? 2 : 4;
        const gap = AppSpacing.sm;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < _labels.length; i++)
              SizedBox(
                width: width,
                child: _WorkflowStep(
                  number: i + 1,
                  label: _labels[i],
                  icon: _icons[i],
                  active: i == currentStep,
                  complete: i < currentStep,
                  failed: failed && i == currentStep,
                ),
              ),
          ],
        );
      },
    );
  }
}

class _WorkflowStep extends StatelessWidget {
  const _WorkflowStep({
    required this.number,
    required this.label,
    required this.icon,
    required this.active,
    required this.complete,
    required this.failed,
  });

  final int number;
  final String label;
  final IconData icon;
  final bool active;
  final bool complete;
  final bool failed;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = failed
        ? AppColors.error
        : complete
        ? AppColors.success
        : active
        ? AppColors.primary
        : colors.textTertiary;
    final iconInk = context.isHrmsClay && (active || complete || failed)
        ? context.hrmsClay.semanticInk(
            accent,
            background: Color.alphaBlend(
              accent.withValues(alpha: context.hrmsClay.isDark ? 0.20 : 0.10),
              context.hrmsClay.semanticSurface(accent),
            ),
          )
        : accent;
    return Container(
      constraints: const BoxConstraints(minHeight: 70),
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: movementClayDecoration(
        context,
        accent: accent,
        radius: AppRadius.md,
        active: active || complete || failed,
      ),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: colors.isDark ? 0.20 : 0.10),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(
              complete ? Icons.check_rounded : icon,
              size: 17,
              color: iconInk,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Step $number',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    height: 1.15,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Status-specific instruction panel. Pages pass the one action that is useful
/// now; no dead or speculative buttons are rendered.
class MovementNextAction extends StatelessWidget {
  const MovementNextAction({
    super.key,
    required this.title,
    required this.message,
    required this.icon,
    this.accent = AppColors.primary,
    this.action,
  });

  final String title;
  final String message;
  final IconData icon;
  final Color accent;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return MovementClayCard(
      accent: accent,
      active: true,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 540;
          final copy = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: colors.isDark ? 0.20 : 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(icon, color: accent, size: 20),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: AppSpacing.xs),
                    Text(
                      message,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          if (action == null) return copy;
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                copy,
                const SizedBox(height: AppSpacing.md),
                action!,
              ],
            );
          }
          return Row(
            children: [
              Expanded(child: copy),
              const SizedBox(width: AppSpacing.lg),
              action!,
            ],
          );
        },
      ),
    );
  }
}

/// A clear date + time control for the request form. Both pickers use the app's
/// canonical branded components and the value is emitted as one local DateTime.
class MovementDateTimeField extends StatelessWidget {
  const MovementDateTimeField({
    super.key,
    required this.label,
    required this.value,
    required this.onChanged,
    this.helper,
  });

  final String label;
  final DateTime? value;
  final ValueChanged<DateTime?> onChanged;
  final String? helper;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          label,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (helper != null) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            helper!,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              height: 1.3,
            ),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        LayoutBuilder(
          builder: (context, constraints) {
            final date = _dateButton(context);
            final time = AppTimePickerField(
              value: value == null ? null : TimeOfDay.fromDateTime(value!),
              placeholder: 'Set time',
              helpText: label,
              onChanged: (picked) {
                if (picked == null) {
                  onChanged(null);
                  return;
                }
                final base = value ?? DateTime.now();
                onChanged(
                  DateTime(
                    base.year,
                    base.month,
                    base.day,
                    picked.hour,
                    picked.minute,
                  ),
                );
              },
            );
            if (constraints.maxWidth < 360) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  date,
                  const SizedBox(height: AppSpacing.sm),
                  time,
                ],
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: date),
                const SizedBox(width: AppSpacing.sm),
                Expanded(child: time),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _dateButton(BuildContext context) {
    final colors = context.colors;
    final emptyInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: colors.surface,
          )
        : AppColors.primary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () async {
          final now = DateTime.now();
          final picked = await showBrandDatePicker(
            context,
            initial: value ?? now,
            firstDate: DateTime(now.year, now.month, now.day),
            lastDate: DateTime(now.year + 1, 12, 31),
            title: label,
          );
          if (picked == null) return;
          final time = value == null
              ? TimeOfDay.now()
              : TimeOfDay.fromDateTime(value!);
          onChanged(
            DateTime(
              picked.year,
              picked.month,
              picked.day,
              time.hour,
              time.minute,
            ),
          );
        },
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          decoration: BoxDecoration(
            color: colors.surface,
            borderRadius: BorderRadius.circular(AppRadius.sm),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  value == null ? 'Set date' : formatDate(value!),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: value == null ? colors.hintText : colors.textPrimary,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              Icon(
                Icons.calendar_month_outlined,
                size: 19,
                color: value == null ? emptyInk : colors.textSecondary,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One centralized request/session status recipe so cards, detail and reports
/// cannot drift in wording, icon, or chip variant.
class MovementStatusVisual {
  const MovementStatusVisual({
    required this.label,
    required this.color,
    required this.variant,
    required this.icon,
  });

  final String label;
  final Color color;
  final AppChipVariant variant;
  final IconData icon;

  static MovementStatusVisual of(String? status, AppPalette colors) {
    switch (status) {
      case 'pending':
        return const MovementStatusVisual(
          label: 'Pending approval',
          color: AppColors.warning,
          variant: AppChipVariant.warning,
          icon: Icons.hourglass_top_rounded,
        );
      case 'approved':
        return const MovementStatusVisual(
          label: 'Approved',
          color: AppColors.success,
          variant: AppChipVariant.success,
          icon: Icons.check_circle_outline_rounded,
        );
      case 'active':
        return const MovementStatusVisual(
          label: 'Tracking live',
          color: AppColors.accentBlue,
          variant: AppChipVariant.info,
          icon: Icons.location_searching_rounded,
        );
      case 'completed':
      case 'auto_completed':
        return const MovementStatusVisual(
          label: 'Completed',
          color: AppColors.success,
          variant: AppChipVariant.success,
          icon: Icons.flag_outlined,
        );
      case 'review_required':
        return const MovementStatusVisual(
          label: 'Awaiting review',
          color: AppColors.warning,
          variant: AppChipVariant.warning,
          icon: Icons.rate_review_outlined,
        );
      case 'rejected':
        return const MovementStatusVisual(
          label: 'Rejected',
          color: AppColors.error,
          variant: AppChipVariant.danger,
          icon: Icons.cancel_outlined,
        );
      case 'force_stopped':
        return const MovementStatusVisual(
          label: 'Force-stopped',
          color: AppColors.error,
          variant: AppChipVariant.danger,
          icon: Icons.stop_circle_outlined,
        );
      case 'cancelled':
        return MovementStatusVisual(
          label: 'Cancelled',
          color: colors.textSecondary,
          variant: AppChipVariant.neutral,
          icon: Icons.block_outlined,
        );
      default:
        return MovementStatusVisual(
          label: 'Not started',
          color: colors.textSecondary,
          variant: AppChipVariant.neutral,
          icon: Icons.radio_button_unchecked_rounded,
        );
    }
  }
}

Future<void> showMovementGuide(BuildContext context) async {
  await showAppFormDialog<void>(context, child: const _MovementGuideDialog());
}

class _MovementGuideDialog extends StatelessWidget {
  const _MovementGuideDialog();

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                alignment: Alignment.center,
                decoration: movementClayDecoration(
                  context,
                  accent: AppColors.accentBlue,
                  radius: AppRadius.md,
                  active: true,
                ),
                child: const Icon(
                  Icons.route_rounded,
                  color: AppColors.accentBlue,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  'How Live Tracking works',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: context.sectionTitleSize,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close guide',
                onPressed: () => Navigator.of(context).maybePop(),
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          const MovementWorkflowStrip(currentStep: 0),
          const SizedBox(height: AppSpacing.lg),
          _guideRow(
            context,
            '1. Request',
            'Add the work purpose, destination, and planned time. Your manager receives it for approval.',
          ),
          _guideRow(
            context,
            '2. Approval',
            'Wait for approval. A rejection always includes the manager\'s reason.',
          ),
          _guideRow(
            context,
            '3. Start on Android',
            'Punch in first, open the approved trip on Android, allow precise location and notifications, then tap Start trip on phone. The app confirms the foreground collector and keeps a persistent indicator visible.',
          ),
          _guideRow(
            context,
            '4. Complete',
            'Tap Complete when the field visit ends. GPS stops immediately; if your tenant requires review, the trip stays Awaiting review until a manager verifies it.',
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            'Privacy: location is collected only during an active approved trip. Collection continues while the Android app is backgrounded, with a visible foreground notification, until the trip is completed, force-stopped, or consent is revoked.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              height: 1.4,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppButton(
            label: 'Got it',
            fullWidth: true,
            keepLabelOnMobile: true,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ],
      ),
    );
  }

  Widget _guideRow(BuildContext context, String title, String body) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 13,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            body,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
        ],
      ),
    );
  }
}
