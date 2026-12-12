import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/legal/dpa_page.dart';
import 'package:anvatrix_crm/pages/legal/grievance_page.dart';
import 'package:anvatrix_crm/pages/legal/privacy_page.dart';
import 'package:anvatrix_crm/pages/legal/security_page.dart';
import 'package:anvatrix_crm/pages/legal/terms_page.dart';

/// Day-44 T1/T5 — the two NEW legal pages render through LegalScaffold. Timed
/// `pump(500ms)` (not pumpAndSettle) because LegalScaffold runs a 450ms fadeIn that
/// leaves a ticker. Bare MaterialApp — the page is public + provider-free.
void main() {
  testWidgets(
    'DpaPage renders with the dual-role + Singapore data-residency copy',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 2200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: const DpaPage()),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500)); // 450ms fadeIn

      expect(find.text('Data Processing Agreement'), findsOneWidget);
      expect(
        find.textContaining('Processor'),
        findsWidgets,
        reason: 'the dual Processor/Fiduciary role must be stated',
      );
      expect(
        find.textContaining('Singapore'),
        findsWidgets,
        reason: 'the locked decision: disclose Neon/Singapore hosting',
      );
      expect(
        find.textContaining('contractual'),
        findsWidgets,
        reason: 'the 24h breach SLA is labelled contractual, not regulatory',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('GrievancePage renders + a tappable grievance-email button', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(), home: const GrievancePage()),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.text('Grievance Redressal'), findsOneWidget);
    expect(
      find.text('Email admin@anvatrix.org'),
      findsOneWidget,
      reason: 'the officer address is published as a tappable mailto button',
    );
    expect(tester.takeException(), isNull);
  });

  // DPDP §10.11 — every legal page exposes an EN/हिंदी toggle and switches its
  // body copy to Hindi. Asserted via the Hindi title appearing after the tap
  // (the marketing footer stays English by design, so we don't assert the EN
  // title disappears — that would collide with footer links like "Security").
  final pages = <({Widget page, String en, String hi})>[
    (page: const PrivacyPage(), en: 'Privacy Policy', hi: 'गोपनीयता नीति'),
    (page: const TermsPage(), en: 'Terms of Service', hi: 'सेवा की शर्तें'),
    (
      page: const DpaPage(),
      en: 'Data Processing Agreement',
      hi: 'डेटा प्रोसेसिंग समझौता',
    ),
    (page: const SecurityPage(), en: 'Security', hi: 'सुरक्षा'),
    (
      page: const GrievancePage(),
      en: 'Grievance Redressal',
      hi: 'शिकायत निवारण',
    ),
  ];

  for (final p in pages) {
    testWidgets('${p.en} → हिंदी toggle switches the body copy', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(1100, 2600));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        MaterialApp(theme: buildAppTheme(), home: p.page),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500)); // 450ms fadeIn

      // English by default; the Hindi title is not shown yet.
      expect(find.text(p.en), findsWidgets);
      expect(find.text(p.hi), findsNothing);

      // Tap हिंदी → the Hindi title renders.
      await tester.tap(find.text('हिंदी'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));

      expect(
        find.text(p.hi),
        findsOneWidget,
        reason: 'tapping हिंदी must switch ${p.en} to Hindi',
      );
      expect(tester.takeException(), isNull);
    });
  }
}
