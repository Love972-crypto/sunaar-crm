import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';

String formatTimeOfDay12(TimeOfDay? value) {
  if (value == null) return '';
  final suffix = value.hour >= 12 ? 'PM' : 'AM';
  final hour12 = value.hour % 12 == 0 ? 12 : value.hour % 12;
  return '${hour12.toString().padLeft(2, '0')}:'
      '${value.minute.toString().padLeft(2, '0')} $suffix';
}

TimeOfDay? timeOfDayFromDateTime(DateTime? value) {
  if (value == null) return null;
  return TimeOfDay.fromDateTime(value.toLocal());
}

Future<TimeOfDay?> showBrandTimePicker(
  BuildContext context, {
  required TimeOfDay initialTime,
  String? helpText,
}) {
  return showTimePicker(
    context: context,
    initialTime: initialTime,
    helpText: helpText,
    initialEntryMode: TimePickerEntryMode.dialOnly,
    cancelText: 'Cancel',
    confirmText: 'Set time',
    builder: (ctx, child) {
      final theme = Theme.of(ctx);
      final clayEnabled = ctx.isHrmsClay;
      final clay = ctx.hrmsClay;
      return MediaQuery(
        data: MediaQuery.of(ctx).copyWith(alwaysUse24HourFormat: false),
        child: Theme(
          data: theme.copyWith(
            colorScheme: theme.colorScheme.copyWith(
              primary: AppColors.primary,
              onPrimary: AppColors.onPrimary,
              secondary: AppColors.secondary,
            ),
            dialogTheme: clayEnabled
                ? theme.dialogTheme.copyWith(shadowColor: clay.depthShadow)
                : theme.dialogTheme,
            timePickerTheme: theme.timePickerTheme.copyWith(
              backgroundColor: clayEnabled
                  ? clay.porcelain
                  : ctx.colors.surface,
              dialBackgroundColor: clayEnabled
                  ? clay.recessed
                  : ctx.colors.surfaceMuted,
              dialHandColor: AppColors.primary,
              hourMinuteColor: clayEnabled
                  ? clay.recessed
                  : ctx.colors.surfaceMuted,
              hourMinuteTextColor: ctx.colors.textPrimary,
              dayPeriodColor: clayEnabled
                  ? clay.recessed
                  : ctx.colors.surfaceMuted,
              dayPeriodTextColor: ctx.colors.textPrimary,
              elevation: clayEnabled
                  ? AppSpacing.sm
                  : theme.timePickerTheme.elevation,
              shape: clayEnabled
                  ? RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(AppRadius.lg),
                      side: BorderSide(color: clay.border),
                    )
                  : theme.timePickerTheme.shape,
              helpTextStyle: TextStyle(
                color: ctx.colors.textPrimary,
                fontSize: 14,
                fontWeight: FontWeight.w800,
                letterSpacing: 0,
              ),
            ),
          ),
          child: child!,
        ),
      );
    },
  );
}

class AppTimePickerField extends StatelessWidget {
  const AppTimePickerField({
    super.key,
    required this.value,
    required this.onChanged,
    this.enabled = true,
    this.helpText,
    this.placeholder = 'Set time',
    this.allowClear = true,
  });

  final TimeOfDay? value;
  final ValueChanged<TimeOfDay?> onChanged;
  final bool enabled;
  final String? helpText;
  final String placeholder;
  final bool allowClear;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final hasValue = value != null;
    final label = hasValue ? formatTimeOfDay12(value) : placeholder;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final activeInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.recessed)
        : AppColors.primary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? () => _pick(context) : null,
        borderRadius: BorderRadius.circular(AppRadius.sm),
        child: Container(
          constraints: const BoxConstraints(minHeight: 52),
          padding: EdgeInsets.only(
            left: AppSpacing.md,
            right: hasValue && allowClear ? AppSpacing.xs : AppSpacing.md,
            top: AppSpacing.sm,
            bottom: AppSpacing.sm,
          ),
          decoration: context.isHrmsClay
              ? context.hrmsClay.recessedDecoration(radius: AppRadius.sm)
              : BoxDecoration(
                  color: enabled ? colors.surface : colors.surfaceMuted,
                  borderRadius: BorderRadius.circular(AppRadius.sm),
                  border: Border.all(color: colors.border),
                ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: hasValue ? colors.textPrimary : colors.hintText,
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.xs),
              if (hasValue && allowClear)
                Tooltip(
                  message: 'Clear time',
                  child: IconButton(
                    onPressed: enabled ? () => onChanged(null) : null,
                    icon: const Icon(Icons.close_rounded, size: 18),
                    color: colors.textTertiary,
                    visualDensity: VisualDensity.compact,
                    constraints: const BoxConstraints(
                      minWidth: 34,
                      minHeight: 34,
                    ),
                    padding: EdgeInsets.zero,
                  ),
                )
              else
                Icon(
                  Icons.schedule_rounded,
                  size: 19,
                  color: enabled ? activeInk : colors.textTertiary,
                ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _pick(BuildContext context) async {
    final picked = await showBrandTimePicker(
      context,
      initialTime: value ?? TimeOfDay.now(),
      helpText: helpText,
    );
    if (picked != null) onChanged(picked);
  }
}
