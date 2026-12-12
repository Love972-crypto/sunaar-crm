import 'dart:typed_data';

import 'package:anvatrix_crm/core/save_bytes.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../core/snackbars.dart';
import '../core/theme.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'form_section.dart';

Future<void> showAssetManagementGuide(BuildContext context) async {
  await showAppSideSheet<void>(
    context,
    child: AppSideSheetScaffold(
      title: 'Asset Management guide',
      onClose: () => Navigator.of(context).maybePop(),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          const FormSection(
            title: 'Register',
            icon: Icons.inventory_2_outlined,
            children: [
              _GuideText(
                'Create serialized units or quantity-based stock against a published asset type. Search, filters and exports always use the full server-scoped register.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          const FormSection(
            title: 'Assignments and acknowledgement',
            icon: Icons.assignment_ind_outlined,
            children: [
              _GuideText(
                'Issue one or more asset lines to an employee. Custody starts in Pending acknowledgement when the type requires handover acknowledgement.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          const FormSection(
            title: 'Returns, incidents and replacement',
            icon: Icons.swap_horiz_rounded,
            children: [
              _GuideText(
                'Review employee requests, record inspection values and fulfil approved work. Replacement closes old custody and creates the new handover atomically.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          const FormSection(
            title: 'Types and fields',
            icon: Icons.schema_outlined,
            children: [
              _GuideText(
                'Admins define lifecycle fields in a draft, review publish impact and publish an immutable version. Used fields and options are retired instead of erased.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          const FormSection(
            title: 'Recovery and clearance',
            icon: Icons.currency_rupee_rounded,
            children: [
              _GuideText(
                'A recovery proposal needs employee acknowledgement before admin approval. FnF clearance uses approved outstanding recoveries and preserves any unapplied balance.',
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          AppButton(
            label: 'Download Asset Custody & Clearance guide',
            icon: Icons.picture_as_pdf_outlined,
            fullWidth: true,
            keepLabelOnMobile: true,
            onPressed: () => downloadAssetCustodyClearanceGuide(context),
          ),
        ],
      ),
    ),
  );
}

Future<void> showMyAssetsGuide(BuildContext context) async {
  await showAppSideSheet<void>(
    context,
    child: AppSideSheetScaffold(
      title: 'My Assets guide',
      onClose: () => Navigator.of(context).maybePop(),
      body: ListView(
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: const [
          FormSection(
            title: 'Your custody',
            icon: Icons.badge_outlined,
            children: [
              _GuideText(
                'Review active and historical assignments, including issue dates, expected returns and employee-visible asset details.',
              ),
            ],
          ),
          SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Respond and request',
            icon: Icons.task_alt_outlined,
            children: [
              _GuideText(
                'Acknowledge a correct handover, report an incorrect or damaged handover, and raise return, repair or replacement requests from the assignment action.',
              ),
            ],
          ),
          SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Recovery proposals',
            icon: Icons.currency_rupee_rounded,
            children: [
              _GuideText(
                'Review the amount and reason before acknowledging. Choose Dispute when the amount or incident details are incorrect and provide a reason.',
              ),
            ],
          ),
        ],
      ),
    ),
  );
}

Future<void> downloadAssetCustodyClearanceGuide(BuildContext context) async {
  try {
    final bytes = await _assetGuidePdf();
    await saveBytes(
      name: 'Anvatrix-Asset-Custody-and-Clearance-Guide',
      bytes: bytes,
      ext: 'pdf',
      mime: 'application/pdf',
    );
    if (context.mounted) {
      AppSnack.success(context, 'Asset guide downloaded.');
    }
  } catch (_) {
    if (context.mounted) {
      AppSnack.error(context, 'Could not download the asset guide. Try again.');
    }
  }
}

Future<Uint8List> _assetGuidePdf() async {
  final regular = pw.Font.ttf(
    await rootBundle.load('assets/fonts/Inter-Regular.ttf'),
  );
  final bold = pw.Font.ttf(
    await rootBundle.load('assets/fonts/Inter-Bold.ttf'),
  );
  final document = pw.Document(
    theme: pw.ThemeData.withFont(base: regular, bold: bold),
  );
  document.addPage(
    pw.MultiPage(
      pageFormat: PdfPageFormat.a4,
      margin: const pw.EdgeInsets.all(36),
      build: (_) => [
        pw.Text(
          'Asset Custody & Clearance Guide',
          style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold),
        ),
        pw.SizedBox(height: 8),
        pw.Text(
          'Anvatrix AI CRM',
          style: const pw.TextStyle(fontSize: 10, color: PdfColors.grey700),
        ),
        pw.SizedBox(height: 20),
        _pdfSection('1. Configure asset types', [
          'Choose serialized tracking for individually identifiable units and quantity tracking for stock issued in units.',
          'Set return policy, acknowledgement policy and code prefix before defining lifecycle fields.',
          'Save a draft, review impact and publish. A published version is immutable.',
        ]),
        _pdfSection('2. Add stock and issue custody', [
          'Create or import stock only against a published asset type.',
          'Batch issue multiple lines to one employee. Stock and assignment events commit together.',
          'The employee acknowledges each configured handover. Incorrect handovers are reported instead of accepted.',
        ]),
        _pdfSection('3. Return, repair and replacement', [
          'Employees raise return, repair, incident or replacement requests from My Assets.',
          'Approval records a decision; fulfilment remains separate when stock or inspection is pending.',
          'Replacement records the old-item outcome, closes old custody and creates the new handover in one transaction.',
        ]),
        _pdfSection('4. Recovery control', [
          'Record a proposed recovery amount and reason category against the affected assignment.',
          'Employee acknowledgement is required before normal admin approval. A dispute stays unresolved.',
          'Only a super admin may override an unacknowledged or disputed recovery, with a mandatory documented reason.',
        ]),
        _pdfSection('5. FnF clearance', [
          'Required-return assignments must be returned, resolved as lost or written off with an approved recovery, or waived with a reason.',
          'Approved outstanding recovery is a separate Asset recovery line and uses only the remaining non-negative settlement amount.',
          'Any unapplied balance remains visible in the asset recovery ledger after FnF payment.',
        ]),
        _pdfSection('6. Audit and privacy', [
          'Use the custody timeline as the authoritative history of stock and assignment transitions.',
          'Private images and documents use short-lived authenticated downloads.',
          'QR labels identify a record but never grant access. Normal authentication and role scope always apply.',
        ]),
      ],
      footer: (context) => pw.Align(
        alignment: pw.Alignment.centerRight,
        child: pw.Text(
          'Page ${context.pageNumber} of ${context.pagesCount}',
          style: const pw.TextStyle(fontSize: 8, color: PdfColors.grey600),
        ),
      ),
    ),
  );
  return document.save();
}

pw.Widget _pdfSection(String title, List<String> points) => pw.Padding(
  padding: const pw.EdgeInsets.only(bottom: 16),
  child: pw.Column(
    crossAxisAlignment: pw.CrossAxisAlignment.start,
    children: [
      pw.Text(
        title,
        style: pw.TextStyle(fontSize: 13, fontWeight: pw.FontWeight.bold),
      ),
      pw.SizedBox(height: 6),
      for (final point in points)
        pw.Padding(
          padding: const pw.EdgeInsets.only(bottom: 4),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text('•  '),
              pw.Expanded(
                child: pw.Text(point, style: const pw.TextStyle(fontSize: 10)),
              ),
            ],
          ),
        ),
    ],
  ),
);

class _GuideText extends StatelessWidget {
  const _GuideText(this.text);

  final String text;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: context.colors.textPrimary,
      fontSize: 13,
      height: 1.45,
    ),
  );
}
