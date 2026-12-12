import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/attendance_status.dart';
import '../../../core/date_format.dart';
import '../../../core/theme.dart';
import '../../../models/hr_report.dart';
import '../../../services/reports_api.dart';
import '../../../widgets/app_searchable_select.dart';
import 'hr_report_scaffold.dart';
import '../../../widgets/app_inline_notice.dart';

/// The page-level title inset. Carries `context.workforceHeaderPadding` — the
/// contract gutter on both sides, the body's top pad above the title and the
/// body's section gap below it. The band test measures the rectangle this key
/// names, not the getter it was built from.
const Key dailyPunchHeaderKey = ValueKey<String>('daily-punch-header');

/// Everything under the title — toolbar and the row surface — at the SAME
/// gutter (`context.workforceBodyPadding`). The title already spent the top
/// pad, so this block opens at zero and closes on the bottom pad. Its top edge
/// must meet the title block's bottom edge exactly: no spacer sits between
/// them, and the test pins that seam.
const Key dailyPunchBodyKey = ValueKey<String>('daily-punch-body');

/// One attendance record per employee/day. Identity stays search-owned; only
/// Branch, Date and Status are genuine categorical report filters.
///
/// Page geometry follows the measured body contract (`D-401`): one gutter
/// shared by the title and the body, banded by `anvBandFor` on the contract's
/// 320–599 / 600–1023 / 1024+ edges. The scaffold's own default bands on
/// `Responsive`'s 900 instead, which hands a 700px window a phone's inset and a
/// 1000px window a desktop's — so this screen opts out of it explicitly.
class DailyPunchReportPage extends StatelessWidget {
  const DailyPunchReportPage({super.key});

  @override
  Widget build(BuildContext context) {
    final api = context.read<ReportsApi>();
    return HrReportScaffold<DailyPunchRow>(
      adoptedPageGutter: true,
      headerKey: dailyPunchHeaderKey,
      bodyKey: dailyPunchBodyKey,
      notice: const AppInlineNotice(
        title: 'This report counts only days that have an attendance record.',
        message:
            'An employee with no record in the range does not appear at all, '
            'and neither does an employee with no branch assigned.',
      ),
      surface: 'daily-punch',
      title: 'Daily punch',
      icon: Icons.fingerprint_rounded,
      subtitle: 'First in / last out and worked hours per employee, per day.',
      fetch:
          ({
            required from,
            required to,
            required page,
            required limit,
            branchId,
            search,
            required filters,
          }) => api.dailyPunch(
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
              api.dailyPunchCsv(
                from: from,
                to: to,
                branchId: branchId,
                search: search,
                filters: filters,
              ),
      filterOrder: const ['branch', 'date', 'status'],
      filters: const [
        HrReportFilterDefinition(
          keyName: 'status',
          label: 'Status',
          allLabel: 'All statuses',
          icon: Icons.fact_check_outlined,
          options: [
            AppSearchableItem<String?>('present', 'Present'),
            AppSearchableItem<String?>('late', 'Late'),
            AppSearchableItem<String?>('late_fined', 'Late (fined)'),
            AppSearchableItem<String?>('half_day', 'Half day'),
            AppSearchableItem<String?>('absent', 'Absent'),
            AppSearchableItem<String?>('leave', 'On leave'),
            AppSearchableItem<String?>('holiday', 'Holiday'),
            AppSearchableItem<String?>('weekly_off', 'Weekly off'),
            AppSearchableItem<String?>(
              'missing_punch_out',
              'Missing punch-out',
            ),
          ],
        ),
      ],
      minTableWidth: 1380,
      columns: [
        HrReportColumn<DailyPunchRow>(
          label: 'Emp code',
          cellBuilder: (context, row) => hrText(context, row.employeeCode),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'Name',
          cellBuilder: (context, row) =>
              hrText(context, row.employeeName, strong: true),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'Branch',
          filterKey: 'branch',
          cellBuilder: (context, row) => hrMuted(context, row.branch),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'Date',
          filterKey: 'date',
          cellBuilder: (context, row) => hrMuted(context, formatDate(row.date)),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'Status',
          filterKey: 'status',
          cellBuilder: (context, row) => _status(context, row.status),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'First in',
          cellBuilder: (context, row) => hrMuted(context, _time(row.punchInAt)),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'Last out',
          cellBuilder: (context, row) =>
              hrMuted(context, _time(row.punchOutAt)),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'Worked h',
          numeric: true,
          cellBuilder: (context, row) =>
              hrText(context, row.workedHours.toStringAsFixed(1)),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'OT h',
          numeric: true,
          cellBuilder: (context, row) =>
              hrText(context, row.overtimeHours.toStringAsFixed(1)),
        ),
        HrReportColumn<DailyPunchRow>(
          label: 'Late min',
          numeric: true,
          cellBuilder: (context, row) => hrMuted(
            context,
            row.lateMinutes == 0 ? '—' : '${row.lateMinutes}',
          ),
        ),
      ],
    );
  }

  static Widget _status(BuildContext context, String status) {
    final style = AttendanceStatusStyle.of(status.isEmpty ? null : status);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: style.color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(AppRadius.pill),
      ),
      child: Text(
        style.label,
        style: TextStyle(
          color: style.color,
          fontSize: 11.5,
          fontWeight: FontWeight.w800,
        ),
      ),
    );
  }

  static String _time(String? iso) {
    final time = formatTime(iso);
    return time.isEmpty ? '—' : time;
  }
}
