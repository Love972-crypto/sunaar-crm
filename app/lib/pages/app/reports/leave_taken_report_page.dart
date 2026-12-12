import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/theme.dart';
import '../../../models/hr_report.dart';
import '../../../services/reports_api.dart';
import '../../../widgets/app_searchable_select.dart';
import 'hr_report_scaffold.dart';

/// The page-level title inset. Carries `context.workforceHeaderPadding` — the
/// contract gutter on both sides, the body's top pad above the title and the
/// body's section gap below it. The band test measures the rectangle this key
/// names, not the getter it was built from.
const Key leaveTakenHeaderKey = ValueKey<String>('leave-taken-header');

/// Everything under the title — toolbar, row surface and its attached control
/// band — at the SAME gutter (`context.workforceBodyPadding`). The title
/// already spent the top pad, so this block opens at zero and closes on the
/// bottom pad. Its top edge must meet the title block's bottom edge exactly:
/// no spacer sits between them, and the test pins that seam.
const Key leaveTakenBodyKey = ValueKey<String>('leave-taken-body');

/// Approved leave grouped by employee and leave type. Leave type and paid
/// policy are real decision dimensions; totals/request counts remain numeric.
///
/// Page geometry follows the measured body contract (`D-401`): one gutter
/// shared by the title and the body, banded by `anvBandFor` on the contract's
/// 320–599 / 600–1023 / 1024+ edges. Frames: Insight › Leave taken — Desktop
/// `508:2055` / DARK `508:2199`. The scaffold's own default bands on
/// `Responsive`'s 900 instead, which hands a 700px window a phone's inset and a
/// 1000px window a desktop's — so this screen opts out of it explicitly.
class LeaveTakenReportPage extends StatelessWidget {
  const LeaveTakenReportPage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = context.read<ReportsApi>();
    return HrReportScaffold<LeaveTakenRow>(
      adoptedPageGutter: true,
      headerKey: leaveTakenHeaderKey,
      bodyKey: leaveTakenBodyKey,
      surface: 'leave-taken',
      title: 'Leave taken',
      icon: Icons.beach_access_rounded,
      subtitle:
          'Approved leave by employee and leave type over the selected range.',
      fetch:
          ({
            required from,
            required to,
            required page,
            required limit,
            branchId,
            search,
            required filters,
          }) => api.leaveTaken(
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
              api.leaveTakenCsv(
                from: from,
                to: to,
                branchId: branchId,
                search: search,
                filters: filters,
              ),
      filterOrder: const ['branch', 'leave_type', 'paid', 'date'],
      filters: [
        HrReportFilterDefinition(
          keyName: 'leave_type',
          label: 'Leave type',
          allLabel: 'All leave types',
          icon: Icons.event_note_outlined,
          loadOptions: ({required from, required to, branchId}) async => [
            for (final name in await api.leaveTakenTypes(
              from: from,
              to: to,
              branchId: branchId,
            ))
              AppSearchableItem<String?>(name, name),
          ],
        ),
        const HrReportFilterDefinition(
          keyName: 'paid',
          label: 'Paid',
          allLabel: 'Paid and unpaid',
          icon: Icons.payments_outlined,
          options: [
            AppSearchableItem<String?>('true', 'Paid'),
            AppSearchableItem<String?>('false', 'Unpaid'),
          ],
        ),
      ],
      minTableWidth: 1080,
      columns: [
        HrReportColumn<LeaveTakenRow>(
          label: 'Emp code',
          cellBuilder: (context, row) => hrText(context, row.employeeCode),
        ),
        HrReportColumn<LeaveTakenRow>(
          label: 'Name',
          cellBuilder: (context, row) =>
              hrText(context, row.employeeName, strong: true),
        ),
        HrReportColumn<LeaveTakenRow>(
          label: 'Branch',
          filterKey: 'branch',
          cellBuilder: (context, row) => hrMuted(context, row.branch),
        ),
        HrReportColumn<LeaveTakenRow>(
          label: 'Leave type',
          filterKey: 'leave_type',
          cellBuilder: (context, row) => hrText(context, row.leaveType),
        ),
        HrReportColumn<LeaveTakenRow>(
          label: 'Paid',
          filterKey: 'paid',
          cellBuilder: (context, row) => _paidChip(context, row.isPaid),
        ),
        HrReportColumn<LeaveTakenRow>(
          label: 'Total days',
          numeric: true,
          cellBuilder: (context, row) => hrText(context, _days(row.totalDays)),
        ),
        HrReportColumn<LeaveTakenRow>(
          label: 'Requests',
          numeric: true,
          cellBuilder: (context, row) => hrText(context, '${row.requestCount}'),
        ),
      ],
    );
  }

  static Widget _paidChip(BuildContext context, bool paid) {
    final color = paid ? AppColors.success : context.colors.textSecondary;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        paid ? 'Paid' : 'Unpaid',
        style: TextStyle(
          color: color,
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  static String _days(double days) => days == days.roundToDouble()
      ? '${days.toInt()}'
      : days.toStringAsFixed(1);
}
