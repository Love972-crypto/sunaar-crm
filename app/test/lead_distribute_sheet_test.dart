import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/lead_distribute_sheet.dart';

// Owner ruling 14-Sep-2026: a person whose "Receives new leads" is OFF (a manager, accounts, the
// owner) is left out of the Distribute sheet entirely — not offered as a target, and not listed or
// pre-selected under "Whose leads" either, even when they are the one holding the most.

class _FakeCustomerApi extends CustomerApi {
  _FakeCustomerApi(super.client, this.summary);

  final LeadAssignmentSummary summary;

  @override
  Future<LeadAssignmentSummary> assignmentSummary() async => summary;
}

LeadAssignmentSummary _book({required bool managerReceivesLeads}) =>
    LeadAssignmentSummary(
      unassigned: 4,
      agents: [
        LeadAssignmentAgent(
          id: 'm1',
          name: 'Meera Manager',
          role: 'manager',
          receivesLeads: managerReceivesLeads,
          leads: 90,
        ),
        const LeadAssignmentAgent(
          id: 'u2',
          name: 'Gurjot Kaur',
          leads: 3,
          onDuty: true,
        ),
        const LeadAssignmentAgent(id: 'u3', name: 'Vidya Rani', leads: 2),
      ],
    );

Future<void> _openSheet(WidgetTester tester, LeadAssignmentSummary book) async {
  await tester.binding.setSurfaceSize(const Size(1300, 900));
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() => tester.binding.setSurfaceSize(null));
  addTearDown(tester.view.resetDevicePixelRatio);

  final appState = AppState();
  await tester.pumpWidget(
    MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        Provider<CustomerApi>.value(
          value: _FakeCustomerApi(ApiClient(appState), book),
        ),
        ChangeNotifierProvider<ThemeController>(
          create: (_) => ThemeController.initial(),
        ),
      ],
      child: MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const ValueKey('open-distribute'),
                onPressed: () => showLeadDistributeSheet(context),
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.byKey(const ValueKey('open-distribute')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _openWhoseLeads(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('lead-distribute-source')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  // Proves the menu really opened: the unassigned pile is only visible as a menu row here.
  expect(find.text('Unassigned leads (4)'), findsOneWidget);
}

void main() {
  testWidgets(
    'a person with "Receives new leads" OFF is neither pre-selected nor listed under Whose leads',
    (tester) async {
      await _openSheet(tester, _book(managerReceivesLeads: false));

      // The busiest person SHOWN is picked — not the manager holding 90.
      expect(find.textContaining('3 leads → 1 people'), findsOneWidget);

      await _openWhoseLeads(tester);
      expect(find.textContaining('Gurjot Kaur (3)'), findsWidgets);
      expect(find.textContaining('Meera Manager'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'the same person with it ON is listed and, holding the most, is where the sheet starts',
    (tester) async {
      await _openSheet(tester, _book(managerReceivesLeads: true));

      expect(find.textContaining('90 leads → 2 people'), findsOneWidget);

      await _openWhoseLeads(tester);
      expect(find.textContaining('Meera Manager (90)'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );
}
