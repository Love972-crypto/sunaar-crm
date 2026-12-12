import 'package:anvatrix_crm/widgets/anv_record_card.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Contract tests for the Customer 360 record card.
///
/// Measured from Desktop `55:316` (*Details* `55:492`, *Consent* `55:532`),
/// Tablet `63:2791` and Mobile `65:1128` (`65:1157` / `65:1174`) — rows
/// `288:13799`…, label `288:13801`, value `288:13802`, score block `288:13819`.
void main() {
  Future<void> pump(
    WidgetTester tester,
    Widget child, {
    double width = 645,
    bool dark = false,
  }) async {
    await tester.pumpWidget(
      AnvPreview(
        brightness: dark ? Brightness.dark : Brightness.light,
        size: const Size(1280, 900),
        child: Center(
          child: SizedBox(width: width, child: child),
        ),
      ),
    );
    await tester.pump();
  }

  const List<Widget> rows = <Widget>[
    AnvRecordRowLine(
      icon: Icons.call_outlined,
      label: 'Phone',
      value: '+91 98450 33221',
    ),
    AnvRecordRowLine(
      icon: Icons.mail_outline,
      label: 'Email',
      value: 'kavitha.b@zephyrtech.in',
    ),
  ];

  testWidgets('the card is radius 12 with a 1px border/subtle edge', (
    tester,
  ) async {
    await pump(tester, const AnvRecordCard(rows: rows));

    final BoxDecoration d =
        tester
                .widget<DecoratedBox>(
                  find
                      .descendant(
                        of: find.byType(AnvRecordCard),
                        matching: find.byType(DecoratedBox),
                      )
                      .first,
                )
                .decoration
            as BoxDecoration;
    expect(d.borderRadius, BorderRadius.circular(12));
    expect((d.border! as Border).top.width, 1);
  });

  testWidgets('a row is 18 icon + 12 + 110 label + 12 + the rest', (
    tester,
  ) async {
    await pump(tester, const AnvRecordCard(rows: rows));

    final Rect row = tester.getRect(find.byType(AnvRecordRowLine).first);
    final Rect label = tester.getRect(find.text('Phone'));
    final Rect value = tester.getRect(find.text('+91 98450 33221'));

    // `288:13799` is 605 wide inside a 645 card: 18 + 12 + 110 + 12 + 453.
    expect(row.width, 605);
    expect(label.left - row.left, 18 + 12);
    expect(label.width, 110);
    expect(value.left - row.left, 18 + 12 + 110 + 12);
  });

  testWidgets('every value starts at the same x, whatever its label says', (
    tester,
  ) async {
    // The label column is FIXED at 110 for exactly this reason: "Temperature"
    // is nearly twice "City" and neither may move the value.
    await pump(
      tester,
      const AnvRecordCard(
        rows: <Widget>[
          AnvRecordRowLine(label: 'City', value: 'Bengaluru'),
          AnvRecordRowLine(label: 'Temperature', value: 'Hot'),
        ],
      ),
    );

    expect(
      tester.getRect(find.text('Bengaluru')).left,
      tester.getRect(find.text('Hot')).left,
    );
  });

  testWidgets('a row with no icon still lines up with the rows that have one', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvRecordCard(
        rows: <Widget>[
          AnvRecordRowLine(
            icon: Icons.call_outlined,
            label: 'Phone',
            value: '+91 98450 33221',
          ),
          AnvRecordRowLine(label: 'Interest', value: 'Attendance + payroll'),
        ],
      ),
    );

    // The slot keeps its 18 whether or not an icon draws in it. Collapsing it
    // would shift a whole row left by 30 and break the label column.
    expect(
      tester.getRect(find.text('Interest')).left,
      tester.getRect(find.text('Phone')).left,
    );
  });

  testWidgets('the label and the value carry DIFFERENT type', (tester) async {
    await pump(tester, const AnvRecordCard(rows: rows));

    final TextStyle label = tester.widget<Text>(find.text('Phone')).style!;
    final TextStyle value = tester
        .widget<Text>(find.text('+91 98450 33221'))
        .style!;

    // `body/sm` 13/18 Regular against `label/sm` 13/16 Medium. Two line heights
    // on one row, measured on `288:13801` / `288:13802` rather than levelled.
    expect(label.fontSize, 13);
    expect(label.fontWeight, FontWeight.w400);
    expect(label.height, 18 / 13);
    expect(value.fontSize, 13);
    expect(value.fontWeight, FontWeight.w500);
    expect(value.height, 16 / 13);
  });

  testWidgets('the label is text/tertiary and the value text/primary', (
    tester,
  ) async {
    for (final bool dark in <bool>[false, true]) {
      await pump(tester, const AnvRecordCard(rows: rows), dark: dark);
      final AnvColors c = tester.element(find.byType(AnvRecordCard)).anv.colors;
      expect(
        tester.widget<Text>(find.text('Phone')).style!.color,
        c.textTertiary,
      );
      expect(
        tester.widget<Text>(find.text('+91 98450 33221')).style!.color,
        c.textPrimary,
      );
    }
  });

  testWidgets('rows are 12 apart on the wide bands and 8 on mobile', (
    tester,
  ) async {
    await pump(tester, const AnvRecordCard(rows: rows));
    Rect a = tester.getRect(find.byType(AnvRecordRowLine).at(0));
    Rect b = tester.getRect(find.byType(AnvRecordRowLine).at(1));
    expect(b.top - a.bottom, 12);

    await pump(
      tester,
      const AnvRecordCard(rows: rows, compact: true),
      width: 358,
    );
    a = tester.getRect(find.byType(AnvRecordRowLine).at(0));
    b = tester.getRect(find.byType(AnvRecordRowLine).at(1));
    expect(b.top - a.bottom, 8);
  });

  testWidgets('a titleless card draws NO header row', (tester) async {
    await pump(tester, const AnvRecordCard(rows: rows));

    // `55:492` *Details* has only a `b`. A widget that always drew a header
    // would put an empty 48-tall band above every Details card in the app.
    final Rect card = tester.getRect(find.byType(AnvRecordCard));
    final Rect first = tester.getRect(find.byType(AnvRecordRowLine).first);
    expect(first.top - card.top, 16, reason: 'the body pad, and nothing else');
  });

  testWidgets('a titled card puts its title in a 20/14 header row', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvRecordCard(title: 'Consent', rows: rows),
      width: 323,
    );

    final Rect card = tester.getRect(find.byType(AnvRecordCard));
    final Rect title = tester.getRect(find.text('Consent'));
    expect(title.left - card.left, 20);
    expect(title.top - card.top, 14);
  });

  testWidgets('the title is 14/Semi Bold on text/primary', (tester) async {
    await pump(tester, const AnvRecordCard(title: 'Consent', rows: rows));
    final TextStyle s = tester.widget<Text>(find.text('Consent')).style!;
    expect(s.fontSize, 14);
    expect(s.fontWeight, FontWeight.w600);
    expect(
      s.color,
      tester.element(find.byType(AnvRecordCard)).anv.colors.textPrimary,
    );
  });

  testWidgets('the action sits at the far end of the title row', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvRecordCard(
        title: 'Consent',
        action: Text('Manage consent'),
        rows: rows,
      ),
      width: 323,
    );

    final Rect card = tester.getRect(find.byType(AnvRecordCard));
    final Rect action = tester.getRect(find.text('Manage consent'));
    expect(card.right - action.right, 20);
  });

  testWidgets('the MOBILE card pads twice — 32 to a row, not 20', (
    tester,
  ) async {
    // `65:1157` pads 16 and its `b` pads another 16 inside it. All three mobile
    // cards do it. If this ever becomes 20 that is a FRAME change, not a widget
    // tidying itself up.
    await pump(
      tester,
      const AnvRecordCard(rows: rows, compact: true),
      width: 358,
    );

    final Rect card = tester.getRect(find.byType(AnvRecordCard));
    final Rect row = tester.getRect(find.byType(AnvRecordRowLine).first);
    expect(row.left - card.left, 32);
    expect(row.top - card.top, 16 + 12);
  });

  testWidgets('the score explainer hangs under the LABEL, not the icon', (
    tester,
  ) async {
    await pump(
      tester,
      const AnvRecordCard(
        rows: <Widget>[
          AnvRecordRowLine(icon: Icons.speed, label: 'Lead score', value: '72'),
          AnvRecordWhy(
            title: 'Why this score?',
            lines: <String>['• Recent contact  +20'],
          ),
        ],
      ),
    );

    final Rect row = tester.getRect(find.byType(AnvRecordRowLine).first);
    final Rect why = tester.getRect(find.text('Why this score?'));
    // `288:13819` indents 34 — past the 18 slot and its 12 gap, so the
    // explainer starts where the label does plus its own 4.
    expect(why.left - row.left, 34);
  });

  testWidgets(
    'the explainer heading is 12/Semi Bold and its lines 12/Regular',
    (tester) async {
      await pump(
        tester,
        const AnvRecordCard(
          rows: <Widget>[
            AnvRecordWhy(
              title: 'Why this score?',
              lines: <String>['• Source  +14'],
            ),
          ],
        ),
      );

      final TextStyle head = tester
          .widget<Text>(find.text('Why this score?'))
          .style!;
      final TextStyle line = tester
          .widget<Text>(find.text('• Source  +14'))
          .style!;
      expect(head.fontSize, 12);
      expect(head.fontWeight, FontWeight.w600);
      expect(line.fontSize, 12);
      expect(line.fontWeight, FontWeight.w400);
      expect(
        line.color,
        tester.element(find.byType(AnvRecordCard)).anv.colors.textTertiary,
      );
    },
  );

  testWidgets('the card fills bg/surface in both modes', (tester) async {
    for (final bool dark in <bool>[false, true]) {
      await pump(tester, const AnvRecordCard(rows: rows), dark: dark);
      final BoxDecoration d =
          tester
                  .widget<DecoratedBox>(
                    find
                        .descendant(
                          of: find.byType(AnvRecordCard),
                          matching: find.byType(DecoratedBox),
                        )
                        .first,
                  )
                  .decoration
              as BoxDecoration;
      expect(
        d.color,
        tester.element(find.byType(AnvRecordCard)).anv.colors.bgSurface,
      );
    }
  });
}
