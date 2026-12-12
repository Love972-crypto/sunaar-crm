// Widget tests for the reusable EmptyState block (apptask Day-11 T4).
//
// These are deliberately network-free: EmptyState only reads theme + design
// tokens, so no backend or GoogleFonts fetch is involved. We avoid pumping the
// full app here because LoginPage fires a /health ping on first frame.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/widgets/empty_state.dart';

void main() {
  testWidgets('renders title, message and a tappable primary CTA', (
    WidgetTester tester,
  ) async {
    var taps = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EmptyState(
            title: 'No leads yet',
            message: 'Add your first lead or import from Excel.',
            icon: Icons.people_outline,
            actionLabel: 'Add lead',
            onAction: () => taps++,
          ),
        ),
      ),
    );

    expect(find.text('No leads yet'), findsOneWidget);
    expect(
      find.text('Add your first lead or import from Excel.'),
      findsOneWidget,
    );

    final cta = find.widgetWithText(FilledButton, 'Add lead');
    expect(cta, findsOneWidget);

    await tester.tap(cta);
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('omits CTAs when no handlers are given', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: EmptyState(title: 'Nothing here')),
      ),
    );

    expect(find.text('Nothing here'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
  });
}
