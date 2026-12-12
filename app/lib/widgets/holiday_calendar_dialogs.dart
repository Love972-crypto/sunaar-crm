import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/attendance_status.dart';
import '../core/date_format.dart';
import '../core/theme.dart';
import '../models/branch.dart';
import '../services/holiday_api.dart';
import 'app_button.dart';
import 'app_searchable_select.dart';
import 'app_text_field.dart';
import 'brand_date_range_picker.dart';

/// Compact centered form to add or edit a holiday. Host via
/// `showAppFormDialog(context, child: HolidayFormDialog(...))`. Pops with the created/updated
/// [Holiday] on success (`null` on cancel). Mirrors [LeaveRequestDialog]'s shape: a local
/// `_submitting` + `_error` + `_friendlyError`, AppButton/AppTextField/AppSearchableSelect.
///
/// On EDIT ([existing] non-null) the DATE field is DISABLED (immutable server-side) and the
/// branch picker is hidden (branch is fixed). A manager NEVER sees the branch picker
/// (locked to their branch) — a read-only "Your branch" line is shown instead.
class HolidayFormDialog extends StatefulWidget {
  const HolidayFormDialog({
    super.key,
    required this.branches,
    required this.isManager,
    this.lockedBranchId,
    this.existing,
  });

  final List<Branch> branches;
  final bool isManager;
  final String? lockedBranchId;
  final Holiday? existing;

  @override
  State<HolidayFormDialog> createState() => _HolidayFormDialogState();
}

class _HolidayFormDialogState extends State<HolidayFormDialog> {
  // The sentinel value standing in for "company-wide" (null branch_id) in the picker.
  static const _company = '__company';

  late final TextEditingController _name;
  DateTime? _date;
  String _type = 'gazetted';
  bool _isPaid = true;
  late String _branch; // a branch id, or _company

  bool _submitting = false;
  String? _error;

  bool get _isEdit => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final h = widget.existing;
    _name = TextEditingController(text: h?.name ?? '');
    _type = h?.type ?? 'gazetted';
    _isPaid = h?.isPaid ?? true;
    if (h != null) {
      _date = _parse(h.date);
      _branch = h.branchId ?? _company;
    } else if (widget.isManager) {
      // A manager's new holiday is locked to their own branch.
      _branch = widget.lockedBranchId ?? _company;
    } else {
      _branch = _company; // admin default: company-wide
    }
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  static DateTime? _parse(String ymd) {
    final p = ymd.split('-');
    if (p.length != 3) return null;
    final y = int.tryParse(p[0]);
    final m = int.tryParse(p[1]);
    final d = int.tryParse(p[2]);
    if (y == null || m == null || d == null) return null;
    return DateTime(y, m, d);
  }

  static String _fmt(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  static String _fmtLong(DateTime d) => formatDate(d);

  Future<void> _pickDate() async {
    final now = DateTime.now();
    // Holidays are entered for the PAST and the FUTURE alike (e.g. backfilling last year's
    // Diwali, or planning next year's) — so BOTH bounds are wide open (today ± 5 years).
    // DO NOT clamp firstDate to today; that would make past holidays un-enterable.
    final first = DateTime(now.year - 5, 1, 1);
    final last = DateTime(now.year + 5, 12, 31);
    final picked = await showBrandDatePicker(
      context,
      initial: _date,
      firstDate: first,
      lastDate: last,
      title: 'Holiday date',
    );
    if (picked != null) {
      setState(() {
        _date = picked;
        _error = null;
      });
    }
  }

  Future<void> _submit() async {
    if (_submitting) return;
    if (!_isEdit && _date == null) {
      setState(() => _error = 'Pick a date.');
      return;
    }
    if (_name.text.trim().isEmpty) {
      setState(() => _error = 'Enter a holiday name.');
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
    });
    final api = context.read<HolidayApi>();
    try {
      final Holiday result;
      if (_isEdit) {
        result = await api.update(
          widget.existing!.id,
          name: _name.text,
          type: _type,
          isPaid: _isPaid,
        );
      } else {
        result = await api.create(
          date: _fmt(_date!),
          name: _name.text,
          type: _type,
          isPaid: _isPaid,
          branchId: _branch == _company ? null : _branch,
        );
      }
      if (!mounted) return;
      Navigator.of(context).pop(result);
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
        _error = 'Could not save. Please try again.';
      });
    }
  }

  String _friendlyError(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'holiday_already_exists':
        return 'A holiday already exists for that date.';
      case 'no_branch_assigned':
        return 'You are not assigned to a branch yet. Contact your admin.';
      default:
        return e.type == DioExceptionType.connectionError
            ? 'No connection — check your network and try again.'
            : 'Could not save. Please try again.';
    }
  }

  @override
  Widget build(BuildContext context) {
    // The branch picker is shown ONLY when creating as an admin (a manager is locked; on edit
    // the branch is immutable).
    final showBranchPicker = !_isEdit && !widget.isManager;
    final managerBranchName = _branchName(widget.lockedBranchId);

    return SingleChildScrollView(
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
                  color: AttendanceStatusStyle.of(
                    'holiday',
                  ).color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(
                  Icons.celebration_rounded,
                  color: AttendanceStatusStyle.of('holiday').color,
                  size: 21,
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  _isEdit ? 'Edit holiday' : 'Add holiday',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded),
                color: context.colors.textSecondary,
                onPressed: _submitting
                    ? null
                    : () => Navigator.of(context).pop(),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          _dateField(),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _name,
            label: 'Holiday name',
            hint: 'e.g. Diwali',
            icon: Icons.celebration_outlined,
            textCapitalization: TextCapitalization.words,
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: AppSpacing.md),
          AppSearchableSelect<String>(
            value: _type,
            label: 'Type',
            icon: Icons.label_outline_rounded,
            items: const [
              AppSearchableItem('gazetted', 'Gazetted'),
              AppSearchableItem('restricted', 'Restricted'),
              AppSearchableItem('optional', 'Optional'),
            ],
            onChanged: (v) => setState(() => _type = v ?? 'gazetted'),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6, left: 4),
            child: Text(
              'Recorded for reference; quota rules arrive with payroll.',
              style: TextStyle(
                color: context.colors.hintText,
                fontSize: 11.5,
                height: 1.3,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          if (showBranchPicker)
            AppSearchableSelect<String>(
              value: _branch,
              label: 'Applies to',
              icon: Icons.apartment_outlined,
              items: [
                const AppSearchableItem(_company, 'Company-wide'),
                for (final b in widget.branches)
                  AppSearchableItem(b.id, b.name),
              ],
              onChanged: (v) => setState(() => _branch = v ?? _company),
            )
          else if (widget.isManager && !_isEdit)
            _readOnlyLine('Your branch', managerBranchName ?? 'Your branch')
          else if (_isEdit)
            _readOnlyLine(
              'Applies to',
              widget.existing!.isCompanyWide
                  ? 'Company-wide'
                  : (_branchName(widget.existing!.branchId) ?? 'This branch'),
            ),
          const SizedBox(height: AppSpacing.md),
          _paidToggle(),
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
          const SizedBox(height: AppSpacing.lg),
          Row(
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
                  label: _isEdit ? 'Save' : 'Add',
                  icon: _isEdit ? Icons.check_rounded : Icons.add_rounded,
                  loading: _submitting,
                  keepLabelOnMobile: true,
                  onPressed: _submitting ? null : _submit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  String? _branchName(String? id) {
    if (id == null) return null;
    for (final b in widget.branches) {
      if (b.id == id) return b.name;
    }
    return null;
  }

  // A field-styled date row. On edit it's DISABLED (the date is immutable server-side).
  Widget _dateField() {
    final has = _date != null;
    final label = has ? _fmtLong(_date!) : 'Tap to pick a date';
    return Opacity(
      opacity: _isEdit ? 0.6 : 1,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: (_submitting || _isEdit) ? null : _pickDate,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: context.colors.fieldFill,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.colors.softBorder),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Text(
                      'Date',
                      style: TextStyle(
                        color: context.colors.textSecondary,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (_isEdit) ...[
                      const SizedBox(width: 6),
                      Icon(
                        Icons.lock_outline_rounded,
                        size: 12,
                        color: context.colors.hintText,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 3),
                Row(
                  children: [
                    Icon(
                      Icons.event_rounded,
                      size: 16,
                      color: has
                          ? AppColors.primary
                          : context.colors.fieldIconIdle,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: has
                              ? context.colors.textPrimary
                              : context.colors.hintText,
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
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

  Widget _readOnlyLine(String label, String value) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
    decoration: BoxDecoration(
      color: context.colors.fieldFill,
      borderRadius: BorderRadius.circular(AppRadius.md),
      border: Border.all(color: context.colors.softBorder),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            color: context.colors.textSecondary,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 3),
        Row(
          children: [
            Icon(
              Icons.apartment_outlined,
              size: 16,
              color: context.colors.fieldIconIdle,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: 14.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Widget _paidToggle() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
      decoration: BoxDecoration(
        color: context.colors.fieldFill,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.softBorder),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'Paid holiday',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 1),
                Text(
                  'A paid day off for eligible employees.',
                  style: TextStyle(
                    color: context.colors.textSecondary,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
          Switch(
            value: _isPaid,
            activeTrackColor: AppColors.primary,
            onChanged: _submitting ? null : (v) => setState(() => _isPaid = v),
          ),
        ],
      ),
    );
  }
}

class HolidayDeleteDialog extends StatelessWidget {
  const HolidayDeleteDialog({
    super.key,
    required this.name,
    required this.date,
  });

  final String name;
  final String date;

  @override
  Widget build(BuildContext context) {
    final warningInk = context.colors.isDark
        ? Color.lerp(AppColors.warning, Colors.white, 0.42)!
        : Color.lerp(AppColors.warning, Colors.black, 0.55)!;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Delete this holiday?',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            '$name - $date',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Container(
            padding: const EdgeInsets.all(AppSpacing.sm),
            decoration: BoxDecoration(
              color: AppColors.warning.withValues(alpha: 0.08),
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: AppColors.warning.withValues(alpha: 0.20),
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline_rounded, size: 16, color: warningInk),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Employees with no punch that day lose their holiday mark.',
                    style: TextStyle(
                      color: warningInk,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      height: 1.3,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Keep',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Delete',
                  icon: Icons.delete_outline_rounded,
                  variant: AppButtonVariant.danger,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(true),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
