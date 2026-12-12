import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/workflow_builder_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/automation_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// W5 body contract (`D-401`) — Automations `/app/settings/automations`.
//
// The page-level block carries `context.workforceHeaderPadding`, banded by
// `anvBandFor` on the contract's 320-599 / 600-1023 / 1024+ edges:
//
//   320, 390, 599                        -> (16, 16, 16, 12)
//   600, 700, 834, 1000, 1023, 1024, 1280 -> (28, 24, 28, 16)
//
// The edge that moves is 599 -> 600. 700 and 1000 are the decisive pair: the
// page used to hand a const `fromLTRB(16, 16, 16, 96)` at every width, and the
// `Responsive` switches this app reaches for elsewhere (`isCompact`,
// `useMobileNav`, `pageHeaderPadding`) all break at 900 — so neither the old
// constant nor a 900-banded replacement can be right at both 700 and 1000.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAutomationApi extends AutomationApi {
  _FakeAutomationApi(this._rules) : super(_DummyClient());
  final List<Automation> _rules;
  @override
  Future<List<Automation>> list() async => _rules;
}

Widget _wrap(Widget page, List<Automation> rules) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AutomationApi>.value(value: _FakeAutomationApi(rules)),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: page),
  );
}

Automation _rule(String name) => Automation(
  id: name,
  name: name,
  enabled: true,
  priority: 10,
  eventType: 'customer.created',
  conditions: null,
  idleMinutes: null,
  actions: [
    AutomationAction(
      type: 'send_template',
      params: const {'template_name': 'welcome', 'language': 'en'},
    ),
  ],
);

const _mobile = EdgeInsets.fromLTRB(16, 16, 16, 12);
const _wide = EdgeInsets.fromLTRB(28, 24, 28, 16);

const _cases = <(double, EdgeInsets)>[
  (320, _mobile),
  (390, _mobile),
  (599, _mobile),
  (600, _wide),
  (700, _wide),
  (834, _wide),
  (1000, _wide),
  (1023, _wide),
  (1024, _wide),
  (1280, _wide),
];

void main() {
  for (final (width, expected) in _cases) {
    testWidgets('Automations page block pads $expected at ${width}px', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _wrap(const WorkflowBuilderPage(), [_rule('Welcome WhatsApp')]),
      );
      // BrandLoadingView animates, so pumpAndSettle would never return.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      // Non-vacuity: the rule row really is on screen, so the padding read
      // below comes from the LOADED list and not from a spinner or an error.
      expect(
        find.text('Welcome WhatsApp'),
        findsOneWidget,
        reason: 'list did not load at ${width}px',
      );

      expect(
        tester.widget<Padding>(find.byKey(workflowBuilderHeaderKey)).padding,
        expected,
        reason: 'page-level block inset at ${width}px',
      );

      expect(tester.takeException(), isNull);
    });
  }
}
