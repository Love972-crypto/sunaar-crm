import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/inr_format.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/incentive_api.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'form_section.dart';

// ============================================================================
// Incentive rules (20-Dec-2026, owner request) — the owner's own numbers.
//
//   • Big bill: "a customer whose purchase reaches ₹X counts as N bills" — one line per level
//     (default ₹15,00,000 → 2 bills, ₹25,00,000 → 3 bills). Levels can be added and removed.
//   • Slab rates: the rupees paid per bill for each bill range of the month.
// Saved for the whole workspace; the incentive is re-worked from these the moment they change.
// ============================================================================

/// Opens the editor. Returns the saved rules, or null when closed without saving.
Future<IncentiveRules?> showIncentiveRulesSheet(
  BuildContext context, {
  required IncentiveRules rules,
}) => showAppSideSheet<IncentiveRules>(
  context,
  child: _IncentiveRulesSheet(rules: rules),
);

/// Why a rule set cannot be saved yet — null when it can. Pure, so it is testable.
@visibleForTesting
String? incentiveRulesProblem({
  required List<({String amount, String bills})> tiers,
  required List<String> rates,
}) {
  final parsed = <({double amount, int bills})>[];
  for (final t in tiers) {
    final amount = double.tryParse(t.amount.trim());
    final bills = int.tryParse(t.bills.trim());
    if (amount == null || amount <= 0) {
      return 'Enter the amount for every big-bill level.';
    }
    if (bills == null || bills < 2 || bills > 20) {
      return 'A big bill must count as 2 to 20 bills.';
    }
    parsed.add((amount: amount, bills: bills));
  }
  parsed.sort((a, b) => a.amount.compareTo(b.amount));
  for (var i = 1; i < parsed.length; i++) {
    if (parsed[i].amount == parsed[i - 1].amount) {
      return 'Two big-bill levels have the same amount.';
    }
    if (parsed[i].bills <= parsed[i - 1].bills) {
      return 'A bigger amount must count as more bills than a smaller one.';
    }
  }
  for (final r in rates) {
    final rate = double.tryParse(r.trim());
    if (rate == null || rate < 0) return 'Enter the rate for every slab.';
  }
  return null;
}

class _TierRow {
  _TierRow(BigBillTier? t)
    : amount = TextEditingController(text: t == null ? '' : _plain(t.amount)),
      bills = TextEditingController(text: t == null ? '' : '${t.bills}');
  final TextEditingController amount;
  final TextEditingController bills;
  void dispose() {
    amount.dispose();
    bills.dispose();
  }
}

String _plain(double v) =>
    v == v.roundToDouble() ? v.toStringAsFixed(0) : v.toStringAsFixed(2);

class _IncentiveRulesSheet extends StatefulWidget {
  const _IncentiveRulesSheet({required this.rules});

  final IncentiveRules rules;

  @override
  State<_IncentiveRulesSheet> createState() => _IncentiveRulesSheetState();
}

class _IncentiveRulesSheetState extends State<_IncentiveRulesSheet> {
  static const _maxTiers = 5;
  static final _amountFormat = [
    FilteringTextInputFormatter.allow(RegExp(r'^\d{0,12}(\.\d{0,2})?')),
  ];
  static final _countFormat = [
    FilteringTextInputFormatter.digitsOnly,
    LengthLimitingTextInputFormatter(2),
  ];

  late final List<_TierRow> _tiers = [
    for (final t in widget.rules.bigBillTiers) _TierRow(t),
  ];
  late final List<TextEditingController> _rates = [
    for (final s in widget.rules.slabs)
      TextEditingController(text: _plain(s.rate)),
  ];
  bool _working = false;

  @override
  void dispose() {
    for (final t in _tiers) {
      t.dispose();
    }
    for (final r in _rates) {
      r.dispose();
    }
    super.dispose();
  }

  String? get _problem => incentiveRulesProblem(
    tiers: [
      for (final t in _tiers) (amount: t.amount.text, bills: t.bills.text),
    ],
    rates: [for (final r in _rates) r.text],
  );

  Future<void> _save() async {
    if (_problem != null || _working) return;
    final api = context.read<IncentiveApi>();
    final next = IncentiveRules(
      slabs: [
        for (var i = 0; i < widget.rules.slabs.length; i++)
          IncentiveSlab(
            from: widget.rules.slabs[i].from,
            rate: double.parse(_rates[i].text.trim()),
          ),
      ],
      bigBillTiers: [
        for (final t in _tiers)
          BigBillTier(
            amount: double.parse(t.amount.text.trim()),
            bills: int.parse(t.bills.text.trim()),
          ),
      ],
      splitWindowDays: widget.rules.splitWindowDays,
    );
    setState(() => _working = true);
    try {
      final saved = await api.saveRules(next);
      if (!mounted) return;
      AppSnack.success(context, 'Incentive rules saved.');
      Navigator.of(context).pop(saved);
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _working = false);
      final forbidden = e.response?.statusCode == 403;
      AppSnack.error(
        context,
        forbidden
            ? 'Only the owner can change the incentive rules.'
            : 'Could not save the rules. Check the numbers and try again.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _working = false);
      AppSnack.error(context, 'Could not save the rules. Please try again.');
    }
  }

  Widget _tier(int i) {
    final t = _tiers[i];
    final amount = double.tryParse(t.amount.text.trim());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Level ${i + 1}',
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontWeight: FontWeight.w700,
                  fontSize: 12.5,
                ),
              ),
            ),
            IconButton(
              key: ValueKey('incentive-tier-remove-$i'),
              tooltip: 'Remove this level',
              icon: const Icon(Icons.delete_outline),
              color: context.colors.textSecondary,
              onPressed: () => setState(() => _tiers.removeAt(i).dispose()),
            ),
          ],
        ),
        AppTextField(
          key: ValueKey('incentive-tier-amount-$i'),
          controller: t.amount,
          label: 'Purchase of (₹) or more',
          icon: Icons.currency_rupee_rounded,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          inputFormatters: _amountFormat,
          onChanged: (_) => setState(() {}),
        ),
        // The amount read back with commas (15,00,000) — a row of zeros is easy to mistype.
        if (amount != null && amount > 0)
          Padding(
            padding: const EdgeInsets.only(top: 4, left: 4),
            child: Text(
              '₹${inr(amount)}',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          key: ValueKey('incentive-tier-bills-$i'),
          controller: t.bills,
          label: 'Counts as how many bills',
          icon: Icons.receipt_long_outlined,
          keyboardType: TextInputType.number,
          inputFormatters: _countFormat,
          onChanged: (_) => setState(() {}),
        ),
        const SizedBox(height: AppSpacing.md),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final problem = _problem;
    return AppSideSheetScaffold(
      title: 'Incentive rules',
      onClose: () => Navigator.of(context).pop(),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (problem != null)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                child: Text(
                  problem,
                  key: const ValueKey('incentive-rules-problem'),
                  style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
                ),
              ),
            AppButton(
              key: const ValueKey('incentive-rules-save'),
              label: _working ? 'Saving...' : 'Save rules',
              icon: Icons.check_rounded,
              fullWidth: true,
              keepLabelOnMobile: true,
              loading: _working,
              onPressed: problem != null || _working ? null : _save,
            ),
          ],
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          FormSection(
            title: 'Big bill',
            icon: Icons.diamond_outlined,
            subtitle:
                'A customer whose purchase reaches the amount counts as that many bills. '
                'Bills split on the same day or within '
                '${widget.rules.splitWindowDays} days are added together first.',
            embedded: true,
            children: [
              for (var i = 0; i < _tiers.length; i++) _tier(i),
              if (_tiers.isEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.md),
                  child: Text(
                    'No big-bill level: every customer counts as 1 bill.',
                    style: TextStyle(color: colors.textSecondary),
                  ),
                ),
              if (_tiers.length < _maxTiers)
                Align(
                  alignment: Alignment.centerLeft,
                  child: AppButton(
                    key: const ValueKey('incentive-tier-add'),
                    label: 'Add a level',
                    icon: Icons.add,
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    onPressed: () => setState(() => _tiers.add(_TierRow(null))),
                  ),
                ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          FormSection(
            title: 'Rate per bill',
            icon: Icons.stairs_outlined,
            subtitle:
                'The month\'s bill count picks one rate, and every bill of that month is paid at it.',
            embedded: true,
            children: [
              for (var i = 0; i < _rates.length; i++) ...[
                AppTextField(
                  key: ValueKey('incentive-slab-rate-$i'),
                  controller: _rates[i],
                  label: '${widget.rules.slabRange(i)} bills — ₹ per bill',
                  icon: Icons.currency_rupee_rounded,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  inputFormatters: _amountFormat,
                  onChanged: (_) => setState(() {}),
                ),
                if (i + 1 < _rates.length)
                  const SizedBox(height: AppSpacing.md),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
