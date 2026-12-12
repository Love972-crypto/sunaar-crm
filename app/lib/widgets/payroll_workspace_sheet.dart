import 'package:flutter/material.dart';

import '../core/theme.dart';
import 'app_side_sheet.dart';
import 'settings_list.dart';

/// Central payroll map. It keeps the app shell/navigation frozen while giving
/// an admin one predictable place to reach every setup and closing surface.
Future<String?> showPayrollWorkspaceSheet(BuildContext context) =>
    showAppSideSheet<String>(context, child: const PayrollWorkspaceSheet());

class PayrollWorkspaceSheet extends StatelessWidget {
  const PayrollWorkspaceSheet({super.key});

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Payroll workspace',
      onClose: () => Navigator.of(context).maybePop(),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(AppSpacing.lg),
          children: [
            SettingsListSection(
              title: 'Set up once',
              subtitle: 'Follow these in order before the first payroll run.',
              icon: Icons.tune_rounded,
              children: [
                _link(
                  context,
                  route: '/app/users?source=payroll',
                  icon: Icons.badge_outlined,
                  title: '1. Employee pay',
                  subtitle:
                      'Open an employee → Compensation to set the effective monthly salary or daily rate.',
                ),
                _link(
                  context,
                  route: '/app/payroll-groups?source=payroll',
                  icon: Icons.account_tree_outlined,
                  title: '2. Payroll policy',
                  subtitle:
                      'Set divisor, off-day treatment, wage heads and statutory rules; then assign employees or branches.',
                ),
                _link(
                  context,
                  route: '/app/leave-types?source=payroll',
                  icon: Icons.event_repeat_outlined,
                  title: '3. Leave & flexible offs',
                  subtitle:
                      'Create monthly leave/off entitlement and assign it to one employee or in bulk.',
                ),
              ],
            ),
            const SizedBox(height: AppSpacing.lg),
            SettingsListSection(
              title: 'Adjust & close',
              icon: Icons.fact_check_outlined,
              children: [
                _link(
                  context,
                  route: '/app/loan-advance?source=payroll',
                  icon: Icons.account_balance_wallet_outlined,
                  title: 'Loans & advances',
                  subtitle: 'Review recoveries that payroll will deduct.',
                ),
                _link(
                  context,
                  route: '/app/arrears?source=payroll',
                  icon: Icons.trending_up_rounded,
                  title: 'Arrears',
                  subtitle: 'Review approved back-pay that payroll will add.',
                ),
                _link(
                  context,
                  route: '/app/fnf?source=payroll',
                  icon: Icons.person_off_outlined,
                  title: 'Full & final',
                  subtitle: 'Prepare and close employee exit settlements.',
                ),
                _link(
                  context,
                  route: '/app/payroll/finalized?source=payroll',
                  icon: Icons.lock_clock_outlined,
                  title: 'Finalized payroll',
                  subtitle:
                      'Open frozen run history, payout files and payslips.',
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _link(
    BuildContext context, {
    required String route,
    required IconData icon,
    required String title,
    required String subtitle,
  }) {
    return Semantics(
      button: true,
      label: title,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => Navigator.of(context).pop(route),
          child: Stack(
            alignment: Alignment.centerRight,
            children: [
              Padding(
                padding: const EdgeInsets.only(right: AppSpacing.xl),
                child: SettingsListInfoRow(
                  icon: icon,
                  title: title,
                  subtitle: subtitle,
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(right: AppSpacing.md),
                child: Icon(
                  Icons.chevron_right_rounded,
                  size: 20,
                  color: context.colors.textTertiary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
