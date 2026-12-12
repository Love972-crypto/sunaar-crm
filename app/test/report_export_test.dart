import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/report_export.dart';

// Day 178 — the shared report export. CSV math + injection guard is pure; the PDF path loads the
// bundled Inter font (declared under assets/fonts/) and must produce a valid, non-empty PDF that
// renders the ₹ glyph (the reason we theme with Inter rather than the base Helvetica).

void main() {
  test(
    'reportCsv: title/subtitle/headers/rows/footer + Excel formula-injection guard + quote doubling',
    () {
      final csv = reportCsv(
        const ReportTable(
          title: 'Funnel report',
          subtitle: '2026-04-01 to 2026-06-29',
          headers: ['Stage', 'Reached'],
          rows: [
            ['Lead', '100'],
            ['=cmd|calc', '5'], // a formula-injection attempt
            ['HQ "Main"', '3'], // an embedded double-quote
          ],
          footer: ['Total', '108'],
        ),
      );
      expect(csv, contains('"Funnel report"'));
      expect(csv, contains('"2026-04-01 to 2026-06-29"'));
      expect(csv, contains('"Stage","Reached"'));
      expect(csv, contains('"Lead","100"'));
      expect(
        csv,
        contains('"\'=cmd|calc"'),
      ); // leading '=' neutered with a leading quote
      expect(csv, contains('"HQ ""Main"""')); // embedded quote doubled
      expect(csv, contains('"Total","108"'));
    },
  );

  testWidgets(
    'reportPdf: a valid, non-empty PDF (loads bundled Inter; renders ₹)',
    (tester) async {
      Uint8List? bytes;
      await tester.runAsync(() async {
        bytes = await reportPdf(
          const ReportTable(
            title: 'Agent productivity',
            subtitle: 'with ₹ revenue',
            headers: ['Agent', 'Revenue'],
            rows: [
              ['Asha Rao', '₹1.5L'],
            ],
            footer: ['Total', '₹1.5L'],
          ),
        );
      });
      expect(bytes, isNotNull);
      expect(bytes!.length, greaterThan(800));
      expect(
        String.fromCharCodes(bytes!.take(5)),
        '%PDF-',
      ); // the PDF magic header
    },
  );

  testWidgets(
    'reportPdf: a 500-row report paginates without throwing (maxPages guard)',
    (tester) async {
      Uint8List? bytes;
      await tester.runAsync(() async {
        bytes = await reportPdf(
          ReportTable(
            title: 'SLA breach (large)',
            headers: const [
              'Lead',
              'Stage',
              'Agent',
              'Branch',
              'Over SLA',
              'Status',
            ],
            rows: [
              for (var i = 0; i < 500; i++)
                ['Lead $i', 'Lead', 'Agent $i', 'HQ', '+${i}h', 'pending'],
            ],
          ),
        );
      });
      expect(
        bytes,
        isNotNull,
      ); // would throw PdfTooBigPageException at the default 20-page cap
      expect(String.fromCharCodes(bytes!.take(5)), '%PDF-');
    },
  );
}
