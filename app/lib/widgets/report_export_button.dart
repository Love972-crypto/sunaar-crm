import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/report_export.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';

/// A shared header pill that exports the current report to CSV or PDF (Day 178). [buildTable] is called
/// when a format is picked, so it always exports the data on screen at that moment; [filenameBase] is
/// the download name (no extension). Reused by every CRM report page so the export affordance + the
/// CSV-injection guard + the PDF theming never drift.
class ReportExportButton extends StatefulWidget {
  const ReportExportButton({
    super.key,
    required this.buildTable,
    required this.filenameBase,
  });

  final ReportTable Function() buildTable;
  final String filenameBase;

  @override
  State<ReportExportButton> createState() => _ReportExportButtonState();
}

class _ReportExportButtonState extends State<ReportExportButton> {
  bool _busy = false;

  Future<void> _export(ReportExportFormat format) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await saveReport(
        table: widget.buildTable(),
        format: format,
        filename: widget.filenameBase,
      );
      if (mounted) AppSnack.success(context, 'Exported ${format.label}.');
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not export. Please try again.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final exportInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: colors.surface,
          )
        : AppColors.primary;
    return PopupMenuButton<ReportExportFormat>(
      borderRadius: BorderRadius.circular(
        AppRadius.pill,
      ), // pill-clip the tap/hover ink, like the sibling pills
      enabled: !_busy,
      tooltip: 'Export',
      onSelected: _export,
      itemBuilder: (context) => const [
        PopupMenuItem<ReportExportFormat>(
          value: ReportExportFormat.csv,
          child: Row(
            children: [
              Icon(Icons.table_chart_outlined, size: 18),
              SizedBox(width: 10),
              Text('CSV (Excel · Sheets)'),
            ],
          ),
        ),
        PopupMenuItem<ReportExportFormat>(
          value: ReportExportFormat.pdf,
          child: Row(
            children: [
              Icon(Icons.picture_as_pdf_outlined, size: 18),
              SizedBox(width: 10),
              Text('PDF'),
            ],
          ),
        ),
      ],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
        decoration: BoxDecoration(
          color: colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.pill),
          border: Border.all(color: colors.border),
          boxShadow: colors.isDark ? null : AppShadow.sm,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              _busy ? Icons.hourglass_top_rounded : Icons.download_rounded,
              size: 16,
              color: exportInk,
            ),
            const SizedBox(width: 8),
            Text(
              _busy ? 'Exporting…' : 'Export',
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(width: 4),
            Icon(
              Icons.expand_more_rounded,
              size: 16,
              color: colors.textTertiary,
            ),
          ],
        ),
      ),
    );
  }
}
