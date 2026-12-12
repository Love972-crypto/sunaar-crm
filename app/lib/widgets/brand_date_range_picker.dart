import 'package:calendar_date_picker2/calendar_date_picker2.dart';
import 'package:flutter/material.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/theme.dart';
import 'app_button.dart';

Future<DateTimeRange?> showBrandDateRange(
  BuildContext context, {
  DateTimeRange? initial,
  DateTime? firstDate,
  DateTime? lastDate,
  String title = 'Select date range',
}) {
  return showDialog<DateTimeRange>(
    context: context,
    barrierColor: AppColors.scrim,
    builder: (_) => _BrandDateRangeDialog(
      initial: initial,
      firstDate: firstDate,
      lastDate: lastDate,
      title: title,
    ),
  );
}

class _BrandDateRangeDialog extends StatefulWidget {
  const _BrandDateRangeDialog({
    this.initial,
    this.firstDate,
    this.lastDate,
    required this.title,
  });

  final DateTimeRange? initial;
  final DateTime? firstDate;
  final DateTime? lastDate;
  final String title;

  @override
  State<_BrandDateRangeDialog> createState() => _BrandDateRangeDialogState();
}

class _BrandDateRangeDialogState extends State<_BrandDateRangeDialog> {
  late List<DateTime?> _dates;

  @override
  void initState() {
    super.initState();
    _dates = widget.initial != null
        ? [widget.initial!.start, widget.initial!.end]
        : <DateTime?>[];
  }

  bool get _complete =>
      _dates.length == 2 && _dates[0] != null && _dates[1] != null;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final todayInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.recessed)
        : AppColors.primary;
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final first = widget.firstDate ?? DateTime(now.year - 5);
    final last = widget.lastDate ?? today;

    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: context.isHrmsClay ? 0 : null,
      insetPadding: const EdgeInsets.all(AppSpacing.md),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: context.isHrmsClay
            ? context.hrmsClay.raisedDecoration()
            : BoxDecoration(
                gradient: colors.isDark ? null : AppGradients.surfaceSheen,
                color: colors.isDark ? colors.surface : null,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(color: colors.softBorder),
                boxShadow: AppShadow.md,
              ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(
                height: 4,
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: AppGradients.action),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        gradient: AppGradients.action,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      child: const Icon(
                        Icons.date_range_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _complete
                                ? '${formatDate(_dates[0])} - ${formatDate(_dates[1])}'
                                : 'Tap a start date, then an end date.',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: DecoratedBox(
                  decoration: context.isHrmsClay
                      ? context.hrmsClay.recessedDecoration()
                      : BoxDecoration(
                          color: colors.surfaceMuted.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          border: Border.all(color: colors.softBorder),
                        ),
                  child: CalendarDatePicker2(
                    config: CalendarDatePicker2Config(
                      calendarType: CalendarDatePicker2Type.range,
                      firstDate: first,
                      lastDate: last,
                      selectedDayHighlightColor: AppColors.primary,
                      centerAlignModePicker: true,
                      useAbbrLabelForMonthModePicker: true,
                      dayTextStyle: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                      selectedDayTextStyle: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                      todayTextStyle: TextStyle(
                        color: todayInk,
                        fontWeight: FontWeight.w800,
                      ),
                      weekdayLabelTextStyle: TextStyle(
                        color: colors.hintText,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                      controlsTextStyle: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                      ),
                      disabledDayTextStyle: TextStyle(color: colors.hintText),
                    ),
                    value: _dates,
                    onValueChanged: (dates) => setState(() => _dates = dates),
                  ),
                ),
              ),
              Divider(height: AppSpacing.lg, color: colors.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                child: Row(
                  children: [
                    const Spacer(),
                    AppButton(
                      label: 'Cancel',
                      variant: AppButtonVariant.tertiary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    AppButton(
                      label: 'Apply',
                      onPressed: _complete
                          ? () => Navigator.of(context).pop(
                              DateTimeRange(start: _dates[0]!, end: _dates[1]!),
                            )
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<DateTime?> showBrandDatePicker(
  BuildContext context, {
  DateTime? initial,
  DateTime? firstDate,
  DateTime? lastDate,
  String title = 'Select date',
}) {
  return showDialog<DateTime>(
    context: context,
    barrierColor: AppColors.scrim,
    builder: (_) => _BrandDatePickerDialog(
      initial: initial,
      firstDate: firstDate,
      lastDate: lastDate,
      title: title,
    ),
  );
}

class _BrandDatePickerDialog extends StatefulWidget {
  const _BrandDatePickerDialog({
    this.initial,
    this.firstDate,
    this.lastDate,
    required this.title,
  });

  final DateTime? initial;
  final DateTime? firstDate;
  final DateTime? lastDate;
  final String title;

  @override
  State<_BrandDatePickerDialog> createState() => _BrandDatePickerDialogState();
}

class _BrandDatePickerDialogState extends State<_BrandDatePickerDialog> {
  late List<DateTime?> _dates;

  @override
  void initState() {
    super.initState();
    _dates = widget.initial != null
        ? [_dateOnly(widget.initial!)]
        : <DateTime?>[];
  }

  DateTime? get _picked => _dates.isNotEmpty ? _dates.first : null;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final todayInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: clay.recessed)
        : AppColors.primary;
    final now = DateTime.now();
    final first = widget.firstDate ?? DateTime(now.year - 80);
    final last = widget.lastDate ?? DateTime(now.year + 5, 12, 31);

    return Dialog(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: context.isHrmsClay ? 0 : null,
      insetPadding: const EdgeInsets.all(AppSpacing.md),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppRadius.lg),
      ),
      child: Container(
        clipBehavior: Clip.antiAlias,
        decoration: context.isHrmsClay
            ? context.hrmsClay.raisedDecoration()
            : BoxDecoration(
                gradient: colors.isDark ? null : AppGradients.surfaceSheen,
                color: colors.isDark ? colors.surface : null,
                borderRadius: BorderRadius.circular(AppRadius.lg),
                border: Border.all(color: colors.softBorder),
                boxShadow: AppShadow.md,
              ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const SizedBox(
                height: 4,
                child: DecoratedBox(
                  decoration: BoxDecoration(gradient: AppGradients.action),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.lg,
                  AppSpacing.md,
                  AppSpacing.sm,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        gradient: AppGradients.action,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      child: const Icon(
                        Icons.calendar_today_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            widget.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Text(
                            _picked != null
                                ? formatDate(_picked)
                                : 'Pick a date.',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12.5,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.sm),
                child: DecoratedBox(
                  decoration: context.isHrmsClay
                      ? context.hrmsClay.recessedDecoration()
                      : BoxDecoration(
                          color: colors.surfaceMuted.withValues(alpha: 0.72),
                          borderRadius: BorderRadius.circular(AppRadius.md),
                          border: Border.all(color: colors.softBorder),
                        ),
                  child: CalendarDatePicker2(
                    config: CalendarDatePicker2Config(
                      calendarType: CalendarDatePicker2Type.single,
                      firstDate: first,
                      lastDate: last,
                      selectedDayHighlightColor: AppColors.primary,
                      centerAlignModePicker: true,
                      useAbbrLabelForMonthModePicker: true,
                      dayTextStyle: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w600,
                      ),
                      selectedDayTextStyle: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                      todayTextStyle: TextStyle(
                        color: todayInk,
                        fontWeight: FontWeight.w800,
                      ),
                      weekdayLabelTextStyle: TextStyle(
                        color: colors.hintText,
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                      ),
                      controlsTextStyle: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                      ),
                      disabledDayTextStyle: TextStyle(color: colors.hintText),
                    ),
                    value: _dates,
                    onValueChanged: (dates) => setState(() => _dates = dates),
                  ),
                ),
              ),
              Divider(height: AppSpacing.lg, color: colors.border),
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  0,
                  AppSpacing.md,
                  AppSpacing.md,
                ),
                child: Row(
                  children: [
                    const Spacer(),
                    AppButton(
                      label: 'Cancel',
                      variant: AppButtonVariant.tertiary,
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    AppButton(
                      label: 'Apply',
                      onPressed: _picked != null
                          ? () => Navigator.of(context).pop(_picked)
                          : null,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static DateTime _dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);
}
