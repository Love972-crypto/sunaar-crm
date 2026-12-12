import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../models/attendance_month.dart';
import '../models/correction.dart';
import '../services/attendance_api.dart';
import 'app_button.dart';
import 'app_inline_notice.dart';
import 'app_searchable_select.dart';
import 'app_text_field.dart';
import 'app_time_picker_field.dart';
import 'field_label.dart';

/// Compact centered dialog to file an attendance correction for ONE past day. Host it via
/// `showAppFormDialog(context, child: CorrectionRequestDialog(record: r))`. Pops with the
/// updated [CorrectionCap] on success (`null` on cancel).
///
/// Times are picked with [showTimePicker] (no free typing → no invalid input). The
/// corrected timestamp is built from the record's `attendance_date` STRING (parse
/// YYYY-MM-DD — never `DateTime.now()`); the API serializes it as UTC ISO-8601.
class CorrectionRequestDialog extends StatefulWidget {
  const CorrectionRequestDialog({super.key, required this.record, this.cap});

  /// Must carry a non-empty `id` + the `date` (YYYY-MM-DD) + the current punches.
  final AttendanceRecord record;

  /// The caller's current monthly cap, when it has one in hand. Used only to
  /// warn BEFORE filing that this request spends a slot even if it is rejected
  /// — `CorrectionCap` counts rejections too (`models/correction.dart:144`), and
  /// without the warning the page only says so once the limit is already hit.
  final CorrectionCap? cap;

  @override
  State<CorrectionRequestDialog> createState() =>
      _CorrectionRequestDialogState();
}

class _CorrectionRequestDialogState extends State<CorrectionRequestDialog> {
  late TimeOfDay? _inTime = _toTod(widget.record.punchInAt);
  late TimeOfDay? _outTime = _toTod(widget.record.punchOutAt);
  final _reason = TextEditingController();
  // Day-5 (B5): the required reason CATEGORY. Defaults to 'forgot_punch' (the most common,
  // and a non-'other' default so the conditional note isn't forced up front).
  String _category = 'forgot_punch';
  bool _submitting = false;
  String? _error;

  // The free-text note is REQUIRED only when the category is 'other' (mirrors the server refine).
  bool get _noteRequired => _category == 'other';

  static TimeOfDay? _toTod(DateTime? dt) =>
      dt == null ? null : TimeOfDay.fromDateTime(dt.toLocal());

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  (int, int, int) get _ymd {
    final p = widget.record.date.split('-');
    return (int.parse(p[0]), int.parse(p[1]), int.parse(p[2]));
  }

  DateTime? _combine(TimeOfDay? t) {
    if (t == null) return null;
    final (y, m, d) = _ymd;
    return DateTime(y, m, d, t.hour, t.minute);
  }

  void _applyTime(bool isIn, TimeOfDay? picked) {
    if (picked != null) {
      setState(() {
        if (isIn) {
          _inTime = picked;
        } else {
          _outTime = picked;
        }
        _error = null;
      });
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final inDt = _combine(_inTime);
    final outDt = _combine(_outTime);

    if (inDt == null && outDt == null) {
      setState(() => _error = 'Set at least one time to correct.');
      return;
    }
    if (inDt != null && outDt != null) {
      final span = outDt.difference(inDt);
      if (span <= Duration.zero || span >= const Duration(hours: 24)) {
        setState(
          () => _error = 'Punch-out must be after punch-in, on the same day.',
        );
        return;
      }
    }
    final reason = _reason.text.trim();
    if (_noteRequired && reason.length < 3) {
      setState(
        () => _error = "Add a short note (at least 3 characters) for 'Other'.",
      );
      return;
    }
    final recordId = int.tryParse(widget.record.id);
    if (recordId == null || recordId <= 0) {
      setState(
        () => _error = 'This day has no punch on record — contact your admin.',
      );
      return;
    }

    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final cap = await context.read<AttendanceApi>().requestCorrection(
        attendanceRecordId: recordId,
        requestedPunchInAt: inDt,
        requestedPunchOutAt: outDt,
        reasonCategory: _category,
        reason: reason.isEmpty ? null : reason,
      );
      if (!mounted) return;
      Navigator.of(context).pop(cap);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _friendlyError(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = 'Could not submit. Please try again.';
      });
    }
  }

  String _friendlyError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'open_correction_exists':
        return 'A correction is already open for this day.';
      case 'correction_limit_reached':
        return "You've reached your monthly correction limit.";
      case 'correction_window_exceeded':
        final oldest = data is Map ? data['oldest_allowed'] : null;
        return oldest != null
            ? 'Too old to correct — only days from $oldest onward are allowed.'
            : 'This day is outside the correction window.';
      case 'record_not_found':
        return 'This day has no punch on record — contact your admin.';
      default:
        return e.type == DioExceptionType.connectionError
            ? 'No connection — check your network and try again.'
            : 'Could not submit. Please try again.';
    }
  }

  /// Requests left this month, or null when the caller has no cap in hand or
  /// the limit is already reached (that case has its own blocking message).
  int? get _remainingRequests {
    final cap = widget.cap;
    if (cap == null || cap.max <= 0) return null;
    final left = cap.max - cap.used;
    return left > 0 ? left : null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final iconSurface = clayEnabled
        ? Color.alphaBlend(
            AppColors.primary.withValues(alpha: 0.12),
            clay.porcelain,
          )
        : AppColors.primary.withValues(alpha: 0.12);
    final iconInk = clayEnabled
        ? clay.semanticInk(AppColors.primary, background: iconSurface)
        : AppColors.primary;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: iconSurface,
                        borderRadius: BorderRadius.circular(AppRadius.md),
                      ),
                      child: Icon(
                        Icons.edit_calendar_rounded,
                        color: iconInk,
                        size: 21,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Request correction',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 16,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          Text(
                            widget.record.date,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      icon: const Icon(Icons.close_rounded),
                      color: colors.textSecondary,
                      onPressed: _submitting
                          ? null
                          : () => Navigator.of(context).pop(),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.lg),
                // Approved W4 banner. The quota is spent on FILING, not on
                // approval, so it has to be said before the form — the page
                // otherwise only mentions the cap once it is already reached.
                if (_remainingRequests != null) ...[
                  AppInlineNotice(
                    title:
                        'This will use 1 of your $_remainingRequests remaining '
                        '${_remainingRequests == 1 ? 'request' : 'requests'} this '
                        'month, even if it is rejected.',
                    tone: AppInlineNoticeTone.warning,
                    dense: true,
                  ),
                  const SizedBox(height: AppSpacing.lg),
                ],
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const FieldLabel('Punch in'),
                          const SizedBox(height: AppSpacing.xs),
                          AppTimePickerField(
                            value: _inTime,
                            enabled: !_submitting,
                            helpText: 'Corrected punch-in',
                            allowClear: false,
                            onChanged: (picked) => _applyTime(true, picked),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const FieldLabel('Punch out'),
                          const SizedBox(height: AppSpacing.xs),
                          AppTimePickerField(
                            value: _outTime,
                            enabled: !_submitting,
                            helpText: 'Corrected punch-out',
                            allowClear: false,
                            onChanged: (picked) => _applyTime(false, picked),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                AppSearchableSelect<String>(
                  value: _category,
                  label: 'Reason',
                  icon: Icons.category_outlined,
                  items: [
                    for (final k in kCorrectionReasonCategories)
                      AppSearchableItem<String>(
                        k,
                        correctionReasonCategoryLabel(k),
                      ),
                  ],
                  onChanged: (v) => setState(() {
                    _category = v ?? _category;
                    _error = null;
                  }),
                ),
                const SizedBox(height: AppSpacing.md),
                AppTextField(
                  controller: _reason,
                  label: _noteRequired ? 'Note (required)' : 'Note (optional)',
                  hint: _noteRequired
                      ? 'Tell your admin what happened'
                      : 'e.g. Forgot to punch out; left at 6 PM',
                  icon: Icons.notes_rounded,
                  maxLines: 2,
                  textCapitalization: TextCapitalization.sentences,
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(
                  children: [
                    Icon(
                      Icons.info_outline_rounded,
                      size: 14,
                      color: colors.hintText,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        'Times use your device clock; your branch admin sees them in branch time.',
                        style: TextStyle(
                          color: colors.hintText,
                          fontSize: 11.5,
                          height: 1.3,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Container(
                    padding: const EdgeInsets.all(AppSpacing.sm),
                    decoration: BoxDecoration(
                      color: AppColors.error.withValues(alpha: 0.08),
                      borderRadius: BorderRadius.circular(AppRadius.sm),
                      border: Border.all(
                        color: AppColors.error.withValues(alpha: 0.2),
                      ),
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.error_outline_rounded,
                          size: 16,
                          color: AppColors.error,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            _error!,
                            style: const TextStyle(
                              color: AppColors.error,
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
        HrmsClayControlBar(
          fallbackBorderColor: colors.border,
          padding: const EdgeInsets.all(AppSpacing.md),
          child: Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: _submitting
                      ? null
                      : () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Submit',
                  icon: Icons.send_rounded,
                  loading: _submitting,
                  keepLabelOnMobile: true,
                  onPressed: _submitting ? null : _submit,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
