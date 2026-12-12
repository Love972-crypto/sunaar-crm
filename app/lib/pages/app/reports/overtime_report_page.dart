import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/hrms_clay.dart';
import '../../../core/inr_format.dart';
import '../../../core/theme.dart';
import '../../../models/hr_report.dart';
import '../../../services/reports_api.dart';
import 'hr_report_scaffold.dart';
import '../../../widgets/app_inline_notice.dart';

/// The page-level title inset — `context.workforceHeaderPadding`: the contract
/// gutter on both sides, the body's top pad above the title and the body's
/// section gap below it. The band test measures the rectangle this key names,
/// not the getter it was built from.
const Key overtimeHeaderKey = ValueKey<String>('overtime-header');

/// Everything under the title — toolbar, totals card and the row surface — at
/// the SAME gutter (`context.workforceBodyPadding`). The title already spent the
/// top pad, so this block opens at zero and closes on the bottom pad, and its
/// top edge must meet the title block's bottom edge exactly.
const Key overtimeBodyKey = ValueKey<String>('overtime-body');

/// Employee overtime roll-up. Branch is categorical; numeric OT/day/cost
/// columns stay readable metrics instead of arbitrary range funnels.
///
/// Page geometry follows the measured body contract (`D-401`): one gutter shared
/// by the title and the body, banded by `anvBandFor` on the contract's
/// 320-599 / 600-1023 / 1024+ edges. The scaffold's own default bands on
/// `Responsive`'s 900 instead, which hands a 700px window a phone's inset and a
/// 1000px window a desktop's, so this screen opts out of it explicitly.
///
/// Adopted 14-Sep-2026. A previous agent reported this conversion as BLOCKED on
/// the scaffold lacking the hooks — it had read the file with `git show HEAD:`
/// while a concurrent session was adding them to the working tree. The blocker
/// was a fact about a stale copy, not about the code.
class OvertimeReportPage extends StatelessWidget {
  const OvertimeReportPage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = context.read<ReportsApi>();
    return HrReportScaffold<OvertimeRow>(
      adoptedPageGutter: true,
      headerKey: overtimeHeaderKey,
      bodyKey: overtimeBodyKey,
      notice: const AppInlineNotice(
        title: 'Overtime here is recorded, not approved.',
        message:
            'Hours worked past shift end, after a 30-minute grace — a day with '
            'no shift assigned records none. Whether they are paid is a payroll '
            'decision, made in the run — this report does not authorise anything.',
        tone: AppInlineNoticeTone.warning,
      ),
      surface: 'overtime',
      title: 'Overtime hours',
      icon: Icons.more_time_rounded,
      subtitle: 'Overtime hours per employee over the selected range.',
      fetch:
          ({
            required from,
            required to,
            required page,
            required limit,
            branchId,
            search,
            required filters,
          }) => api.overtime(
            from: from,
            to: to,
            branchId: branchId,
            search: search,
            page: page,
            limit: limit,
            filters: filters,
          ),
      exportCsv:
          ({required from, required to, branchId, search, required filters}) =>
              api.overtimeCsv(
                from: from,
                to: to,
                branchId: branchId,
                search: search,
                filters: filters,
              ),
      filterOrder: const ['branch', 'date'],
      columns: [
        HrReportColumn<OvertimeRow>(
          label: 'Emp code',
          cellBuilder: (context, row) => hrText(context, row.employeeCode),
        ),
        HrReportColumn<OvertimeRow>(
          label: 'Name',
          cellBuilder: (context, row) =>
              hrText(context, row.employeeName, strong: true),
        ),
        HrReportColumn<OvertimeRow>(
          label: 'Branch',
          filterKey: 'branch',
          cellBuilder: (context, row) => hrMuted(context, row.branch),
        ),
        HrReportColumn<OvertimeRow>(
          label: 'OT hours',
          numeric: true,
          cellBuilder: (context, row) =>
              hrText(context, row.overtimeHours.toStringAsFixed(1)),
        ),
        HrReportColumn<OvertimeRow>(
          label: 'Days with OT',
          numeric: true,
          cellBuilder: (context, row) =>
              hrText(context, '${row.daysWithOvertime}'),
        ),
        HrReportColumn<OvertimeRow>(
          label: 'Cost',
          numeric: true,
          cellBuilder: (context, row) =>
              _cost(context, row.cost, row.cost != null),
        ),
      ],
      infoBuilder: (context, page) => page.metadata['cost_available'] == true
          ? const SizedBox.shrink()
          : _costGatedNote(context),
      summaryBuilder: (context, page) {
        final totals = (page.metadata['totals'] as Map?)
            ?.cast<String, dynamic>();
        final hours =
            (totals?['overtime_hours'] as num?)?.toDouble() ??
            double.tryParse('${totals?['overtime_hours'] ?? ''}') ??
            0;
        return HrReportTotalsCard(
          fields: [HrReportTotal('Overtime hours', hours.toStringAsFixed(1))],
        );
      },
    );
  }

  static Widget _cost(BuildContext context, double? cost, bool available) {
    if (!available || cost == null) return hrMuted(context, '—');
    return hrText(context, inr(cost));
  }

  static Widget _costGatedNote(BuildContext context) {
    final colors = context.colors;
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(Icons.info_outline_rounded, size: 18, color: colors.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            'The cost column is available once OT payout is configured.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.3,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
    if (context.isHrmsClay) {
      return HrmsClaySurface(
        padding: const EdgeInsets.all(AppSpacing.md),
        tone: HrmsClayTone.lilac,
        compact: true,
        radius: AppRadius.md,
        child: content,
      );
    }
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfaceMuted.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: colors.softBorder),
      ),
      child: content,
    );
  }
}
