import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/attendance_month.dart';
import 'package:anvatrix_crm/models/correction.dart';
import 'package:anvatrix_crm/widgets/correction_request_dialog.dart';

// The approved W4 banner on the correction request dialog.
//
// The monthly cap counts EVERY request including rejected ones — models/
// correction.dart:144 states it and adds "so the UI must say so to avoid a
// 'why am I penalised' moment". Before this, the dialog said nothing up front:
// the only mention of the cap was the reactive error "You've reached your
// monthly correction limit." (:156), which arrives after the slot is spent.
//
// The quota is spent on FILING, so the warning has to precede the form.

const _record = AttendanceRecord(
  id: '42',
  date: '2026-08-14',
  status: 'present',
);

Widget _wrap(Widget child, {double width = 420}) => MaterialApp(
  theme: buildAppTheme(),
  home: Scaffold(
    body: Center(
      child: SizedBox(width: width, child: child),
    ),
  ),
);

void main() {
  testWidgets(
    'warns how many requests are left, and that rejection still counts',
    (tester) async {
      await tester.pumpWidget(
        _wrap(
          const CorrectionRequestDialog(
            record: _record,
            cap: CorrectionCap(used: 3, max: 5),
          ),
        ),
      );
      await tester.pump();

      expect(
        find.textContaining('This will use 1 of your 2 remaining requests'),
        findsOneWidget,
      );
      expect(find.textContaining('even if it is rejected'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('singular when only one request is left', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const CorrectionRequestDialog(
          record: _record,
          cap: CorrectionCap(used: 4, max: 5),
        ),
      ),
    );
    await tester.pump();

    expect(
      find.textContaining('1 of your 1 remaining request this month'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('no warning when the caller has no cap in hand', (tester) async {
    await tester.pumpWidget(
      _wrap(const CorrectionRequestDialog(record: _record)),
    );
    await tester.pump();

    expect(find.textContaining('remaining request'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'no warning at the limit — that case has its own blocking message',
    (tester) async {
      await tester.pumpWidget(
        _wrap(
          const CorrectionRequestDialog(
            record: _record,
            cap: CorrectionCap(used: 5, max: 5),
          ),
        ),
      );
      await tester.pump();

      expect(find.textContaining('remaining request'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
