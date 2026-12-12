import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/widgets/office_sim_sheet.dart';

// Day-109 shared widget: OfficeSimSheet — the office-SIM radio picker shared by Settings and the
// Call-logs auto-prompt (so the two can never diverge on copy/behaviour). It controls which SIM's
// calls are tracked — a privacy boundary — so its contract is locked here: the current SIM shows
// checked, every SIM renders, tapping a row pops that SimInfo, and the no-SIMs branch shows the
// empty line. Labels are read off SimInfo.label so the test never hard-codes the middot glyph.

SimInfo _sim({required int slot, required String carrier, String? iccid}) =>
    SimInfo(
      subscriptionId: slot + 1,
      slotIndex: slot,
      carrierName: carrier,
      displayName: carrier,
      iccid: iccid,
    );

Widget _wrap(Widget child, {ThemeMode themeMode = ThemeMode.light}) =>
    MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: HrmsClayScope(child: Scaffold(body: child)),
    );

void _size(WidgetTester tester, double width, {double height = 900}) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetViewInsets();
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets(
    'OfficeSimSheet — renders every SIM with the current one checked',
    (tester) async {
      _size(tester, 420);
      final airtel = _sim(slot: 0, carrier: 'Airtel', iccid: '111');
      final jio = _sim(slot: 1, carrier: 'Jio', iccid: '222');
      await tester.pumpWidget(
        _wrap(
          OfficeSimSheet(
            sims: [airtel, jio],
            currentFingerprint: airtel.fingerprint,
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Choose your office SIM'), findsOneWidget);
      expect(find.text(airtel.label), findsOneWidget);
      expect(find.text(jio.label), findsOneWidget);
      // Exactly the current SIM is checked; the other is unchecked.
      expect(find.byIcon(Icons.radio_button_checked), findsOneWidget);
      expect(find.byIcon(Icons.radio_button_unchecked), findsOneWidget);
    },
  );

  for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
    for (final width in const [320.0, 1024.0]) {
      testWidgets(
        'office SIM dialog returns SimInfo at ${width.toInt()} in ${mode.name}',
        (tester) async {
          _size(tester, width, height: 720);
          final airtel = _sim(slot: 0, carrier: 'Airtel', iccid: '111');
          final jio = _sim(slot: 1, carrier: 'Jio', iccid: '222');
          SimInfo? picked;
          await tester.pumpWidget(
            _wrap(
              Builder(
                builder: (context) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      picked = await showOfficeSimPicker(
                        context: context,
                        sims: [airtel, jio],
                        currentFingerprint: airtel.fingerprint,
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
              ),
              themeMode: mode,
            ),
          );
          await tester.tap(find.text('open'));
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsNothing);
          expect(find.text(jio.label), findsOneWidget);
          expect(tester.takeException(), isNull);

          if (width == 320) {
            tester.view.viewInsets = const FakeViewPadding(bottom: 240);
            tester.binding.handleMetricsChanged();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 220));
            expect(
              tester.getRect(find.text(jio.label)).bottom,
              lessThanOrEqualTo(720 - 240),
            );
            expect(tester.takeException(), isNull);
            tester.view.viewInsets = const FakeViewPadding();
            tester.binding.handleMetricsChanged();
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 220));
          }

          await tester.tap(find.text(jio.label));
          await tester.pumpAndSettle();
          expect(picked?.fingerprint, jio.fingerprint);
          expect(find.text('Choose your office SIM'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('OfficeSimSheet — empty SIM list shows the no-SIMs line', (
    tester,
  ) async {
    _size(tester, 420);
    await tester.pumpWidget(
      _wrap(const OfficeSimSheet(sims: [], currentFingerprint: null)),
    );
    await tester.pump();

    expect(find.text('No SIMs detected.'), findsOneWidget);
  });
}
