import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/payroll_run_line.dart';
import 'app_button.dart';
import 'app_confirm.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'form_section.dart';

class PayrollAdjustmentInput {
  const PayrollAdjustmentInput({
    required this.kind,
    required this.amount,
    required this.reason,
  });

  final String kind;
  final double amount;
  final String reason;

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'amount': amount,
    'reason': reason,
  };
}

Future<List<PayrollAdjustmentInput>?> showPayrollLineAdjustmentSheet(
  BuildContext context, {
  required PayrollRunLine line,
  required String employeeLabel,
}) => showAppSideSheet<List<PayrollAdjustmentInput>>(
  context,
  child: PayrollLineAdjustmentSheet(line: line, employeeLabel: employeeLabel),
);

class PayrollLineAdjustmentSheet extends StatefulWidget {
  const PayrollLineAdjustmentSheet({
    super.key,
    required this.line,
    required this.employeeLabel,
  });

  final PayrollRunLine line;
  final String employeeLabel;

  @override
  State<PayrollLineAdjustmentSheet> createState() =>
      _PayrollLineAdjustmentSheetState();
}

class _PayrollLineAdjustmentSheetState
    extends State<PayrollLineAdjustmentSheet> {
  static const _earningKinds = <String, String>{
    'incentive': 'Incentive',
    'other_earning': 'Other earning',
    'overtime_override': 'Overtime override',
    'arrears_override': 'Arrears override',
  };
  static const _deductionKinds = <String, String>{
    'manual_fine': 'Manual fine',
    'salary_deduction': 'Salary deduction',
    'other_deduction': 'Other deduction',
    'loan_recovery_override': 'Loan recovery override',
  };

  final Map<String, TextEditingController> _amounts = {};
  final TextEditingController _reason = TextEditingController();
  bool _hasExisting = false;

  @override
  void initState() {
    super.initState();
    for (final key in {..._earningKinds.keys, ..._deductionKinds.keys}) {
      _amounts[key] = TextEditingController();
    }
    final raw = widget.line.snapshot['adjustments'];
    if (raw is List) {
      for (final item in raw.whereType<Map>()) {
        final kind = item['kind']?.toString();
        final controller = kind == null ? null : _amounts[kind];
        if (controller == null) continue;
        final amount = item['amount'];
        controller.text = amount?.toString() ?? '';
        if (_reason.text.isEmpty) {
          _reason.text = item['reason']?.toString() ?? '';
        }
        _hasExisting = true;
      }
    }
  }

  @override
  void dispose() {
    for (final controller in _amounts.values) {
      controller.dispose();
    }
    _reason.dispose();
    super.dispose();
  }

  List<PayrollAdjustmentInput>? _values() {
    final reason = _reason.text.trim();
    final out = <PayrollAdjustmentInput>[];
    for (final entry in _amounts.entries) {
      final text = entry.value.text.trim();
      if (text.isEmpty) continue;
      final amount = double.tryParse(text);
      if (amount == null || amount < 0) {
        AppSnack.warning(context, 'Every entered amount must be zero or more.');
        return null;
      }
      if (amount == 0) continue;
      out.add(
        PayrollAdjustmentInput(kind: entry.key, amount: amount, reason: reason),
      );
    }
    if (out.isNotEmpty && reason.length < 3) {
      AppSnack.warning(context, 'Add a short reason for the adjustment.');
      return null;
    }
    return out;
  }

  void _save() {
    final values = _values();
    if (values == null) return;
    if (values.isEmpty && _hasExisting) {
      _clearAll();
      return;
    }
    if (values.isEmpty) {
      AppSnack.info(context, 'Enter at least one adjustment amount.');
      return;
    }
    Navigator.of(context).pop(values);
  }

  Future<void> _clearAll() async {
    final result = await showAppConfirm(
      context,
      title: 'Clear all adjustments?',
      message:
          'The draft will return to attendance and policy calculations after recompute. Finalized payroll is not affected.',
      confirmLabel: 'Clear adjustments',
      cancelLabel: 'Keep editing',
      danger: true,
      icon: Icons.layers_clear_outlined,
    );
    if (result.confirmed && mounted) {
      Navigator.of(context).pop(<PayrollAdjustmentInput>[]);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Adjust payroll line',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(
        child: ListView(
          keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
          padding: EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.xl + MediaQuery.viewInsetsOf(context).bottom,
          ),
          children: [
            HrmsClaySurface(
              padding: const EdgeInsets.all(AppSpacing.md),
              accent: AppColors.primary,
              compact: true,
              child: Text(
                widget.employeeLabel,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            const SizedBox(height: AppSpacing.lg),
            _section('Earnings', Icons.add_circle_outline, _earningKinds),
            const SizedBox(height: AppSpacing.lg),
            _section(
              'Deductions',
              Icons.remove_circle_outline,
              _deductionKinds,
            ),
            const SizedBox(height: AppSpacing.lg),
            FormSection(
              title: 'Audit reason',
              subtitle: 'Required whenever an amount is saved.',
              icon: Icons.fact_check_outlined,
              children: [
                AppTextField(
                  controller: _reason,
                  label: 'Reason *',
                  hint: 'e.g. Sales incentive approved by owner',
                  icon: Icons.notes_outlined,
                  maxLines: 3,
                ),
              ],
            ),
          ],
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: HrmsClayControlBar(
          padding: const EdgeInsets.all(AppSpacing.lg),
          fallbackBorderColor: context.colors.border,
          child: Row(
            children: [
              if (_hasExisting) ...[
                Expanded(
                  child: AppButton(
                    label: 'Clear all',
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    onPressed: _clearAll,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
              ],
              Expanded(
                child: AppButton(
                  label: 'Save adjustments',
                  icon: Icons.check_rounded,
                  keepLabelOnMobile: true,
                  onPressed: _save,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _section(String title, IconData icon, Map<String, String> fields) {
    return FormSection(
      title: title,
      subtitle: 'Leave a field blank to use the calculated value.',
      icon: icon,
      children: [
        for (final entry in fields.entries) ...[
          AppTextField(
            controller: _amounts[entry.key]!,
            label: '${entry.value} (₹)',
            icon: Icons.currency_rupee_rounded,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            inputFormatters: [
              FilteringTextInputFormatter.allow(RegExp(r'[0-9.]')),
            ],
          ),
          if (entry.key != fields.keys.last)
            const SizedBox(height: AppSpacing.md),
        ],
      ],
    );
  }
}
