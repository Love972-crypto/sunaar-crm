import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/theme.dart';
import '../../../models/hr_report.dart';
import '../../../services/reports_api.dart';
import '../../../widgets/app_searchable_select.dart';
import 'hr_report_scaffold.dart';
import '../../../widgets/app_inline_notice.dart';

/// The page-level title inset. Carries `context.workforceHeaderPadding` — the
/// contract gutter on both sides, the body's top pad above the title and the
/// body's section gap below it. The band test measures the rectangle this key
/// names, and where the title content actually lands inside it, not the getter
/// it was built from.
const Key correctionsHeaderKey = ValueKey<String>('corrections-header');

/// Everything under the title — toolbar, totals card and the row surface — at
/// the SAME gutter (`context.workforceBodyPadding`). The title already spent
/// the top pad, so this block opens at zero and closes on the bottom pad. Its
/// top edge must meet the title block's bottom edge exactly: no spacer sits
/// between them, and the test pins that seam.
const Key correctionsBodyKey = ValueKey<String>('corrections-body');

/// Outcome roll-up grouped by reason category. Category is the only row-level
/// funnel; branch and period remain attached report-scope controls because this
/// aggregate intentionally has no per-row Branch/Date field.
///
/// Page geometry follows the measured body contract (`D-401`): one gutter
/// shared by the title and the body, banded by `anvBandFor` on the contract's
/// 320–599 / 600–1023 / 1024+ edges. The scaffold's own default bands on
/// `Responsive`'s 900 instead, which hands a 700px window a phone's inset and a
/// 1000px window a desktop's — so this screen opts out of it explicitly.
class CorrectionReportPage extends StatelessWidget {
  const CorrectionReportPage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = context.read<ReportsApi>();
    return HrReportScaffold<CorrectionReportRow>(
      adoptedPageGutter: true,
      headerKey: correctionsHeaderKey,
      bodyKey: correctionsBodyKey,
      notice: const AppInlineNotice(
        title: 'This report counts only days that have an attendance record.',
        message:
            'An employee with no record in the range does not appear at all, '
            'and neither does an employee with no branch assigned.',
      ),
      surface: 'corrections',
      title: 'Corrections',
      icon: Icons.rule_rounded,
      subtitle:
          'Attendance corrections grouped by reason, with their outcomes.',
      searchHint: 'Search reason category...',
      fetch:
          ({
            required from,
            required to,
            required page,
            required limit,
            branchId,
            search,
            required filters,
          }) => api.corrections(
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
              api.correctionsCsv(
                from: from,
                to: to,
                branchId: branchId,
                search: search,
                filters: filters,
              ),
      filterOrder: const ['reason_category', 'branch', 'date'],
      filters: const [
        HrReportFilterDefinition(
          keyName: 'reason_category',
          label: 'Reason category',
          allLabel: 'All reason categories',
          icon: Icons.rule_folder_outlined,
          options: [
            AppSearchableItem<String?>('forgot_punch', 'Forgot to punch'),
            AppSearchableItem<String?>('wrong_time', 'Wrong time recorded'),
            AppSearchableItem<String?>('on_duty', 'On duty / field work'),
            AppSearchableItem<String?>('network_issue', 'Network issue'),
            AppSearchableItem<String?>('other', 'Other'),
          ],
        ),
      ],
      columns: [
        HrReportColumn<CorrectionReportRow>(
          label: 'Reason category',
          filterKey: 'reason_category',
          cellBuilder: (context, row) =>
              hrText(context, row.reasonCategoryLabel, strong: true),
        ),
        HrReportColumn<CorrectionReportRow>(
          label: 'Total',
          numeric: true,
          cellBuilder: (context, row) => hrText(context, '${row.total}'),
        ),
        HrReportColumn<CorrectionReportRow>(
          label: 'Approved',
          numeric: true,
          cellBuilder: (context, row) =>
              _count(context, row.applied, AppColors.success),
        ),
        HrReportColumn<CorrectionReportRow>(
          label: 'Pending',
          numeric: true,
          cellBuilder: (context, row) =>
              _count(context, row.pending, AppColors.warning),
        ),
        HrReportColumn<CorrectionReportRow>(
          label: 'Rejected',
          numeric: true,
          cellBuilder: (context, row) =>
              _count(context, row.rejected, AppColors.error),
        ),
      ],
      summaryBuilder: (context, page) {
        final totals = CorrectionReportTotals.fromJson(
          (page.metadata['totals'] as Map?)?.cast<String, dynamic>(),
        );
        return HrReportTotalsCard(
          fields: [
            HrReportTotal('Corrections', '${totals.total}'),
            HrReportTotal(
              'Approved',
              '${totals.applied}',
              color: AppColors.success,
            ),
            HrReportTotal(
              'Pending',
              '${totals.pending}',
              color: AppColors.warning,
            ),
            HrReportTotal(
              'Rejected',
              '${totals.rejected}',
              color: AppColors.error,
            ),
          ],
        );
      },
    );
  }

  static Widget _count(BuildContext context, int count, Color color) => Text(
    '$count',
    style: TextStyle(
      color: count == 0 ? context.colors.textTertiary : color,
      fontSize: 13,
      fontWeight: FontWeight.w700,
    ),
  );
}
