import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../models/hr_report.dart';
import '../../../services/reports_api.dart';
import 'hr_report_scaffold.dart';
import '../../../widgets/app_inline_notice.dart';

/// The page-level title inset. Carries `context.workforceHeaderPadding` — the
/// contract gutter on both sides, the body's top pad above the title and the
/// body's section gap below it. The band test measures the rectangle this key
/// names, not the getter it was built from.
const Key workingHoursHeaderKey = ValueKey<String>('working-hours-header');

/// Everything under the title — toolbar, totals card and the row surface — at
/// the SAME gutter (`context.workforceBodyPadding`). The title already spent
/// the top pad, so this block opens at zero and closes on the bottom pad. Its
/// top edge must meet the title block's bottom edge exactly: no spacer sits
/// between them, and the test pins that seam.
const Key workingHoursBodyKey = ValueKey<String>('working-hours-body');

/// Employee-level period roll-up. The three numeric KPI fields stay plain;
/// Branch is the only row dimension that benefits from a funnel.
///
/// Page geometry follows the measured body contract (`D-401`): one gutter
/// shared by the title and the body, banded by `anvBandFor` on the contract's
/// 320–599 / 600–1023 / 1024+ edges. The scaffold's own default bands on
/// `Responsive`'s 900 instead, which hands a 700px window a phone's inset and a
/// 1000px window a desktop's — so this screen opts out of it explicitly.
class WorkingHoursReportPage extends StatelessWidget {
  const WorkingHoursReportPage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = context.read<ReportsApi>();
    return HrReportScaffold<WorkingHoursRow>(
      adoptedPageGutter: true,
      headerKey: workingHoursHeaderKey,
      bodyKey: workingHoursBodyKey,
      notice: const AppInlineNotice(
        title: 'This report counts only days that have an attendance record.',
        message:
            'An employee with no record in the range does not appear at all, '
            'and neither does an employee with no branch assigned.',
      ),
      surface: 'working-hours',
      title: 'Working hours',
      icon: Icons.timelapse_rounded,
      subtitle:
          'Worked and overtime hours per employee over the selected range.',
      fetch:
          ({
            required from,
            required to,
            required page,
            required limit,
            branchId,
            search,
            required filters,
          }) => api.workingHours(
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
              api.workingHoursCsv(
                from: from,
                to: to,
                branchId: branchId,
                search: search,
                filters: filters,
              ),
      filterOrder: const ['branch', 'date'],
      columns: [
        HrReportColumn<WorkingHoursRow>(
          label: 'Emp code',
          cellBuilder: (context, row) => hrText(context, row.employeeCode),
        ),
        HrReportColumn<WorkingHoursRow>(
          label: 'Name',
          cellBuilder: (context, row) =>
              hrText(context, row.employeeName, strong: true),
        ),
        HrReportColumn<WorkingHoursRow>(
          label: 'Branch',
          filterKey: 'branch',
          cellBuilder: (context, row) => hrMuted(context, row.branch),
        ),
        HrReportColumn<WorkingHoursRow>(
          label: 'Days present',
          numeric: true,
          cellBuilder: (context, row) => hrText(context, '${row.daysPresent}'),
        ),
        HrReportColumn<WorkingHoursRow>(
          label: 'Worked h',
          numeric: true,
          cellBuilder: (context, row) =>
              hrText(context, row.workedHours.toStringAsFixed(1)),
        ),
        HrReportColumn<WorkingHoursRow>(
          label: 'OT h',
          numeric: true,
          cellBuilder: (context, row) =>
              hrText(context, row.overtimeHours.toStringAsFixed(1)),
        ),
      ],
      summaryBuilder: (context, page) {
        final totals = WorkingHoursTotals.fromJson(
          (page.metadata['totals'] as Map?)?.cast<String, dynamic>(),
        );
        return HrReportTotalsCard(
          fields: [
            HrReportTotal('Days present', '${totals.daysPresent}'),
            HrReportTotal(
              'Worked hours',
              totals.workedHours.toStringAsFixed(1),
            ),
            HrReportTotal(
              'Overtime hours',
              totals.overtimeHours.toStringAsFixed(1),
            ),
          ],
        );
      },
    );
  }
}
