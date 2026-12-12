import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../models/leave_type.dart';
import '../services/leave_type_api.dart';
import 'app_button.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';

/// Compact centered create/edit dialog for a tenant leave type (HR Config → Leave Types).
/// Host via [showAddLeaveTypeDialog] / [showEditLeaveTypeDialog]. Pops with a success message
/// (`null` on cancel) so the caller can snack + refresh.
///
/// Rules mirrored from the backend contract (routes/leaveTypes.js):
///   • `key` is create-only (immutable after — it's the stable identity reports render).
///   • 'Earned by attendance' (per_present_days) swaps the quota field for the N divisor.
///   • Type entitlement is a default for new effective-dated assignments. Existing
///     employee contracts remain immutable; amend them by ending and recreating.
Future<String?> showAddLeaveTypeDialog(BuildContext context) =>
    showAppFormDialog<String>(context, child: const LeaveTypeFormDialog());

Future<String?> showEditLeaveTypeDialog(
  BuildContext context,
  LeaveType initial,
) => showAppFormDialog<String>(
  context,
  child: LeaveTypeFormDialog(initial: initial),
);

class LeaveTypeFormDialog extends StatefulWidget {
  const LeaveTypeFormDialog({super.key, this.initial});

  final LeaveType? initial; // null = create

  @override
  State<LeaveTypeFormDialog> createState() => _LeaveTypeFormDialogState();
}

class _LeaveTypeFormDialogState extends State<LeaveTypeFormDialog> {
  static final _keyRe = RegExp(r'^[A-Za-z][A-Za-z0-9_]{0,19}$');

  late final TextEditingController _key;
  late final TextEditingController _name;
  late final TextEditingController _quota;
  late final TextEditingController _earnN;
  late final TextEditingController _minService;
  late final TextEditingController _docDays;
  late bool _isPaid;
  late bool _isFlexibleOff;
  late String _pattern;
  late String _gender; // '' = everyone
  bool _submitting = false;
  String? _error;
  String? _codeError;

  bool get _isEdit => widget.initial != null;
  bool get _isEarned => _pattern == 'per_present_days';

  @override
  void initState() {
    super.initState();
    final i = widget.initial;
    _key = TextEditingController(text: i?.key ?? '');
    _name = TextEditingController(text: i?.name ?? '');
    _quota = TextEditingController(
      text: i == null ? '0' : _num(i.defaultEntitlementAmount),
    );
    _earnN = TextEditingController(
      text: i?.accrualEveryNPresentDays?.toString() ?? '',
    );
    _minService = TextEditingController(
      text: (i?.minServiceMonths ?? 0).toString(),
    );
    _docDays = TextEditingController(
      text: i?.requiresDocAboveDays == null
          ? ''
          : _num(i!.requiresDocAboveDays!),
    );
    _isPaid = i?.isPaid ?? true;
    _isFlexibleOff = i?.isFlexibleOff ?? false;
    _pattern = i?.accrualPattern ?? 'annual';
    _gender = i?.genderRestriction ?? '';
  }

  @override
  void dispose() {
    _key.dispose();
    _name.dispose();
    _quota.dispose();
    _earnN.dispose();
    _minService.dispose();
    _docDays.dispose();
    super.dispose();
  }

  static String _num(double n) =>
      n == n.roundToDouble() ? n.toStringAsFixed(0) : n.toStringAsFixed(1);

  List<AppSearchableItem<String>> get _patternItems => [
    const AppSearchableItem('annual', 'Yearly — full quota at year start'),
    const AppSearchableItem('monthly', 'Monthly — direct days each month'),
    const AppSearchableItem('on_join', 'On joining — full quota immediately'),
    const AppSearchableItem(
      'per_present_days',
      'Earned by attendance — 1 per N present days',
    ),
    // Legacy comp-off rows keep their pattern selectable-in-place (never creatable anew;
    // an unchanged pattern is simply not sent on PATCH).
    if (widget.initial?.accrualPattern == 'on_earn')
      const AppSearchableItem('on_earn', 'Comp-off — earned from off-day work'),
  ];

  bool get _quotaMatters => !_isEarned && _pattern != 'on_earn';

  /// True when this edit changes the default used for future assignments.
  bool get _quotaEditNote {
    final i = widget.initial;
    if (i == null || !_quotaMatters) return false;
    return (double.tryParse(_quota.text.trim()) ??
            i.defaultEntitlementAmount) !=
        i.defaultEntitlementAmount;
  }

  Map<String, dynamic> _formValues() {
    final entitlement = _isEarned
        ? 1.0
        : (double.tryParse(_quota.text.trim()) ?? 0);
    return {
      'name': _name.text.trim(),
      'is_paid': _isPaid,
      // Keep the legacy annualized column coherent during migration rollout.
      'default_annual_quota': _pattern == 'monthly'
          ? entitlement * 12
          : entitlement,
      'default_entitlement_amount': entitlement,
      'is_flexible_off': _isFlexibleOff,
      'accrual_pattern': _pattern,
      'accrual_every_n_present_days': _isEarned
          ? int.tryParse(_earnN.text.trim())
          : null,
      'gender_restriction': _gender.isEmpty ? null : _gender,
      'min_service_months': int.tryParse(_minService.text.trim()) ?? 0,
      'requires_doc_above_days': _docDays.text.trim().isEmpty
          ? null
          : double.tryParse(_docDays.text.trim()),
    };
  }

  String? _validateCode() {
    if (_isEdit) return null;
    final key = _key.text.trim();
    if (key.isEmpty) return 'Give it a short code (e.g. CL).';
    if (!_keyRe.hasMatch(key)) {
      return 'Use letters, digits and _ only; start with a letter (max 20).';
    }
    final normalized = key.toUpperCase();
    if (normalized.startsWith('SYS_') || normalized == 'COMP_OFF') {
      return 'This code is reserved for an internal payroll policy.';
    }
    return null;
  }

  String? _validate() {
    if (_name.text.trim().isEmpty) return 'Give the leave type a name.';
    final codeError = _validateCode();
    if (codeError != null) return codeError;
    if (_isEarned) {
      final n = int.tryParse(_earnN.text.trim());
      if (n == null || n < 1 || n > 365) {
        return 'Present days per leave must be a whole number from 1 to 365.';
      }
    } else if (_pattern != 'on_earn') {
      final q = double.tryParse(_quota.text.trim());
      final maxEntitlement = _pattern == 'monthly' ? 31 : 365;
      if (q == null || q < 0 || q > maxEntitlement) {
        return '${_pattern == 'monthly' ? 'Monthly' : 'Cycle'} entitlement must be from 0 to $maxEntitlement.';
      }
    }
    if (_isFlexibleOff && (!_isPaid || _pattern != 'monthly')) {
      return 'A payroll flexible off must be paid and credited monthly.';
    }
    final ms = int.tryParse(_minService.text.trim());
    if (ms == null || ms < 0 || ms > 600) {
      return 'Minimum service must be 0–600 months.';
    }
    if (_docDays.text.trim().isNotEmpty &&
        double.tryParse(_docDays.text.trim()) == null) {
      return 'Document-required-above must be a number of days.';
    }
    return null;
  }

  Future<void> _submit() async {
    if (_submitting) return;
    final codeError = _validateCode();
    final v = _validate();
    if (v != null) {
      setState(() {
        _codeError = codeError;
        _error = v == codeError ? null : v;
      });
      return;
    }
    setState(() {
      _submitting = true;
      _error = null;
      _codeError = null;
    });
    final api = context.read<LeaveTypeApi>();
    try {
      if (!_isEdit) {
        final created = await api.create({
          'key': _key.text.trim().toUpperCase(),
          ..._formValues(),
        });
        if (!mounted) return;
        Navigator.of(context).pop('“${created.name}” added.');
        return;
      }
      // PATCH only what changed (`key` never — immutable server-side too).
      final i = widget.initial!;
      final now = _formValues();
      final patch = <String, dynamic>{};
      if (now['name'] != i.name) patch['name'] = now['name'];
      if (now['is_paid'] != i.isPaid) patch['is_paid'] = now['is_paid'];
      if ((now['default_annual_quota'] as num).toDouble() !=
          i.defaultAnnualQuota) {
        patch['default_annual_quota'] = now['default_annual_quota'];
      }
      if ((now['default_entitlement_amount'] as num).toDouble() !=
          i.defaultEntitlementAmount) {
        patch['default_entitlement_amount'] = now['default_entitlement_amount'];
      }
      if (now['is_flexible_off'] != i.isFlexibleOff) {
        patch['is_flexible_off'] = now['is_flexible_off'];
      }
      if (now['accrual_pattern'] != i.accrualPattern) {
        patch['accrual_pattern'] = now['accrual_pattern'];
      }
      if (now['accrual_every_n_present_days'] != i.accrualEveryNPresentDays) {
        patch['accrual_every_n_present_days'] =
            now['accrual_every_n_present_days'];
      }
      if (now['gender_restriction'] != i.genderRestriction) {
        patch['gender_restriction'] = now['gender_restriction'];
      }
      if (now['min_service_months'] != i.minServiceMonths) {
        patch['min_service_months'] = now['min_service_months'];
      }
      final docNow = now['requires_doc_above_days'] as double?;
      if (docNow != i.requiresDocAboveDays) {
        patch['requires_doc_above_days'] = docNow;
      }
      if (patch.isEmpty) {
        if (!mounted) return;
        Navigator.of(context).pop();
        return;
      }
      final (updated, adjusted) = await api.update(i.id, patch);
      if (!mounted) return;
      Navigator.of(context).pop(
        adjusted > 0
            ? '“${updated.name}” saved — $adjusted employee balance${adjusted == 1 ? '' : 's'} adjusted.'
            : '“${updated.name}” saved.',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      final message = _friendlyError(e);
      final reservedKey = _errorCode(e) == 'reserved_key';
      setState(() {
        _submitting = false;
        _codeError = reservedKey ? message : null;
        _error = reservedKey ? null : message;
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
    final code = _errorCode(e);
    switch (code) {
      case 'duplicate_key':
        return 'A leave type with that code already exists.';
      case 'reserved_key':
        return 'This code is reserved for an internal payroll policy.';
      case 'leave_policy_not_migrated':
        return 'Leave setup is being updated. Please contact support and try again later.';
      case 'invalid_body':
        return 'Some values are invalid — check the fields and try again.';
      default:
        return e.type == DioExceptionType.connectionError
            ? 'No connection — check your network and try again.'
            : 'Could not save. Please try again.';
    }
  }

  String? _errorCode(DioException error) {
    final data = error.response?.data;
    return data is Map ? data['error']?.toString() : null;
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final colorScheme = Theme.of(context).colorScheme;
    final errorSurface = colorScheme.errorContainer;
    final errorInk = colorScheme.onErrorContainer;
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
                  color: iconSurface,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(Icons.event_note_rounded, color: iconInk, size: 21),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  _isEdit ? 'Edit leave type' : 'Add leave type',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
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
          AppTextField(
            controller: _name,
            label: 'Name',
            hint: 'e.g. Casual Leave',
            icon: Icons.badge_outlined,
            textCapitalization: TextCapitalization.words,
          ),
          const SizedBox(height: AppSpacing.md),
          if (_isEdit)
            _readOnlyKeyRow(colors)
          else
            AppTextField(
              controller: _key,
              label: 'Code',
              hint: 'Short code, e.g. CL (can’t change later)',
              icon: Icons.tag_rounded,
              errorText: _codeError,
              onChanged: (_) {
                if (_codeError == null) return;
                setState(() => _codeError = null);
              },
              textCapitalization: TextCapitalization.characters,
              inputFormatters: [
                FilteringTextInputFormatter.allow(RegExp(r'[A-Za-z0-9_]')),
                LengthLimitingTextInputFormatter(20),
              ],
            ),
          const SizedBox(height: AppSpacing.md),
          AppSearchableSelect<String>(
            value: _pattern,
            label: 'How is it given?',
            icon: Icons.autorenew_rounded,
            items: _patternItems,
            onChanged: (v) => setState(() {
              _pattern = v ?? 'annual';
              if (_pattern != 'monthly') _isFlexibleOff = false;
              _error = null;
            }),
          ),
          const SizedBox(height: AppSpacing.md),
          if (_isEarned) ...[
            AppTextField(
              controller: _earnN,
              label: 'Present days per leave',
              hint: 'e.g. 20 — every 20 present days earn 1 leave',
              icon: Icons.event_repeat_rounded,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            ),
            const SizedBox(height: AppSpacing.xs),
            _hint(
              colors,
              'Counted from the start of the leave year and settled monthly — '
              'leftover days carry into the next month.',
            ),
          ] else if (_quotaMatters) ...[
            AppTextField(
              controller: _quota,
              label: switch (_pattern) {
                'monthly' => 'Days per month',
                'on_join' => 'Days on joining',
                _ => 'Days per year',
              },
              hint: _pattern == 'monthly'
                  ? 'e.g. 4 — credited every month'
                  : 'e.g. 12',
              icon: Icons.confirmation_number_outlined,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              // Rebuild per keystroke so the immediate-adjust hint below appears
              // the moment the quota diverges from the stored value (the primary
              // "edit only the quota" flow has no other setState to piggyback on).
              onChanged: (_) => setState(() {}),
            ),
            if (_quotaEditNote) ...[
              const SizedBox(height: AppSpacing.xs),
              _hint(
                colors,
                'Default for new assignments only. Existing employee assignments keep their recorded entitlement.',
              ),
            ],
          ],
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Switch(
                value: _isPaid,
                activeTrackColor: AppColors.primary,
                onChanged: _submitting
                    ? null
                    : (v) => setState(() {
                        _isPaid = v;
                        if (!v) _isFlexibleOff = false;
                      }),
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  _isPaid ? 'Paid leave' : 'Unpaid (LWP)',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          if (!_isPaid) ...[
            const SizedBox(height: AppSpacing.xs),
            _hint(
              colors,
              'No balance limit — approved days reduce salary in payroll instead.',
            ),
          ],
          if (_pattern == 'monthly' && _isPaid) ...[
            const SizedBox(height: AppSpacing.md),
            Row(
              children: [
                Switch(
                  value: _isFlexibleOff,
                  activeTrackColor: AppColors.primary,
                  onChanged: _submitting
                      ? null
                      : (v) => setState(() => _isFlexibleOff = v),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    'Use as payroll flexible off',
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            if (_isFlexibleOff) ...[
              const SizedBox(height: AppSpacing.xs),
              _hint(
                colors,
                'Payroll may subtract this assigned monthly entitlement from the salary divisor and apply the group\'s unused-off rule.',
              ),
            ],
          ],
          const SizedBox(height: AppSpacing.md),
          AppSearchableSelect<String>(
            value: _gender,
            label: 'Who can take it?',
            icon: Icons.people_outline_rounded,
            items: const [
              AppSearchableItem('', 'Everyone'),
              AppSearchableItem('female', 'Female employees only'),
              AppSearchableItem('male', 'Male employees only'),
            ],
            onChanged: (v) => setState(() => _gender = v ?? ''),
          ),
          const SizedBox(height: AppSpacing.md),
          Row(
            children: [
              Expanded(
                child: AppTextField(
                  controller: _minService,
                  label: 'Min service (months)',
                  hint: '0',
                  icon: Icons.hourglass_bottom_rounded,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppTextField(
                  controller: _docDays,
                  label: 'Doc needed above (days)',
                  hint: 'Optional, e.g. 2',
                  icon: Icons.description_outlined,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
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
                color: errorSurface,
                borderRadius: BorderRadius.circular(AppRadius.sm),
                border: Border.all(color: errorInk.withValues(alpha: 0.35)),
              ),
              child: Row(
                children: [
                  Icon(Icons.error_outline_rounded, size: 16, color: errorInk),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: errorInk,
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
                  icon: Icons.check_rounded,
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

  Widget _readOnlyKeyRow(AppPalette colors) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: colors.fieldFill,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: Row(
        children: [
          Icon(Icons.tag_rounded, size: 16, color: colors.fieldIconIdle),
          const SizedBox(width: 6),
          Text(
            widget.initial!.key,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'Code can’t be changed after creation',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: colors.hintText, fontSize: 11.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _hint(AppPalette colors, String text) => Padding(
    padding: const EdgeInsets.only(left: 4),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline_rounded, size: 14, color: colors.hintText),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              color: colors.hintText,
              fontSize: 11.5,
              height: 1.3,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    ),
  );
}
