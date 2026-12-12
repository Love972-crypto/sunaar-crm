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

// Day 126 — WorkflowBuilderPage render smoke (list states + the structured builder form).
// Timed pump()s (BrandLoadingView animates → never pumpAndSettle). The conditional idle field +
// the conditions/actions rendering are exercised via the EDIT-prefill path (deterministic — it
// drives the same render branches as picking the event in the overlay, without overlay taps).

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

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

Automation _rule({
  String id = '1',
  String name = 'Auto-greet',
  String event = 'customer.created',
  Map<String, dynamic>? conditions,
  int? idle,
  List<AutomationAction>? actions,
}) {
  return Automation(
    id: id,
    name: name,
    enabled: true,
    priority: 10,
    eventType: event,
    conditions: conditions,
    idleMinutes: idle,
    actions:
        actions ??
        [
          AutomationAction(
            type: 'send_template',
            params: {'template_name': 'welcome', 'language': 'en'},
          ),
        ],
  );
}

void main() {
  testWidgets('list shows the empty state with a create CTA', (t) async {
    _size(t, 420, 900);
    await t.pumpWidget(_wrap(const WorkflowBuilderPage(), const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No automations yet'), findsOneWidget);
    expect(find.text('Create automation'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('list renders a rule card + the New automation FAB', (t) async {
    _size(t, 420, 900);
    await t.pumpWidget(
      _wrap(const WorkflowBuilderPage(), [_rule(name: 'Welcome WhatsApp')]),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Welcome WhatsApp'), findsOneWidget);
    expect(
      find.textContaining('Lead created'),
      findsOneWidget,
    ); // trigger label
    expect(find.text('New automation'), findsOneWidget); // FAB
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'builder (create) renders Trigger / Conditions / Actions sections',
    (t) async {
      _size(
        t,
        420,
        2200,
      ); // tall so the whole form (button at the bottom of the ListView) renders
      await t.pumpWidget(_wrap(const AutomationFormPage(), const []));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Trigger'), findsOneWidget);
      expect(find.textContaining('Conditions'), findsOneWidget);
      expect(find.text('Actions'), findsOneWidget);
      expect(find.text('Create automation'), findsOneWidget);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'builder shows the idle-minutes field for a customer.idle rule (edit prefill)',
    (t) async {
      _size(t, 420, 2200);
      final idleRule = _rule(
        id: '2',
        name: 'Idle nudge',
        event: 'customer.idle',
        idle: 1440,
        actions: [
          AutomationAction(type: 'escalate', params: {'note': 'Stale lead'}),
        ],
      );
      await t.pumpWidget(
        _wrap(AutomationFormPage(initial: idleRule), const []),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Idle for (minutes)'), findsOneWidget);
      expect(find.text('Save changes'), findsOneWidget); // edit mode
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'builder renders structured conditions + multiple actions with no overflow at 360px',
    (t) async {
      _size(
        t,
        360,
        2200,
      ); // narrow WIDTH (overflow check) but tall so all sections render
      final rule = _rule(
        id: '3',
        name: 'Hot WA lead',
        event: 'customer.created',
        conditions: {
          'and': [
            {
              '==': [
                {'var': 'source'},
                'whatsapp',
              ],
            },
            {
              '>': [
                {'var': 'score'},
                50,
              ],
            },
          ],
        },
        actions: [
          AutomationAction(type: 'tag_add', params: {'tag': 'hot'}),
          AutomationAction(
            type: 'create_task',
            params: {'title': 'Call now', 'due_in_minutes': 60},
          ),
        ],
      );
      await t.pumpWidget(_wrap(AutomationFormPage(initial: rule), const []));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Actions'), findsOneWidget);
      expect(
        t.takeException(),
        isNull,
        reason:
            'no overflow / no render exception at 360px with conditions + 2 actions',
      );
    },
  );

  testWidgets(
    'an unknown (future) action type renders read-only without crashing the list',
    (t) async {
      _size(t, 420, 900);
      final rule = _rule(
        id: '4',
        name: 'Future',
        actions: [
          AutomationAction(type: 'teleport_lead', params: {'x': 1}),
        ],
      );
      await t.pumpWidget(_wrap(const WorkflowBuilderPage(), [rule]));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Future'), findsOneWidget);
      expect(
        t.takeException(),
        isNull,
        reason:
            'forward-compat: an unknown action type must not crash the list',
      );
    },
  );

  // ── Day 127 — pre-built templates ──────────────────────────────────────────
  // Pumped DIRECTLY (no navigation) — the home:-only harness has no GoRouter, so the create-not-edit
  // invariant is asserted on the form widget itself, not on a nav tap (which would throw and assert nothing).

  testWidgets(
    'Day 127 — a TEMPLATE seed pre-fills the builder in CREATE mode (never edit)',
    (t) async {
      _size(t, 420, 2200);
      final autoGreet = automationTemplates().firstWhere(
        (x) => x.key == 'auto_greet',
      );
      await t.pumpWidget(_wrap(AutomationFormPage(seed: autoGreet), const []));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(
        find.text('New automation'),
        findsOneWidget,
      ); // AppShell title = create
      expect(
        find.text('Create automation'),
        findsOneWidget,
      ); // submit label = POST branch
      expect(
        find.text('Save changes'),
        findsNothing,
      ); // must NOT be edit mode (no PATCH)
      expect(
        find.text('Auto-greet new lead'),
        findsWidgets,
      ); // suggested name prefilled
      expect(
        find.textContaining('silently skipped'),
        findsOneWidget,
      ); // send_template runtime-block notice
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Day 127 — the 11-month idle template seeds idle_minutes 475200 (create mode)',
    (t) async {
      _size(t, 420, 2200);
      final idleTpl = automationTemplates().firstWhere(
        (x) => x.key == 'inactivity_11mo',
      );
      await t.pumpWidget(_wrap(AutomationFormPage(seed: idleTpl), const []));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(
        find.text('Idle for (minutes)'),
        findsOneWidget,
      ); // conditional field for customer.idle
      expect(
        find.text('475200'),
        findsOneWidget,
      ); // pinned value (NOT the 481800 typo)
      expect(
        find.text('Create automation'),
        findsOneWidget,
      ); // create, not edit
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'Day 127 — the list surfaces a “Start from a template” entry point',
    (t) async {
      _size(t, 420, 900);
      await t.pumpWidget(_wrap(const WorkflowBuilderPage(), const []));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(
        find.text('Start from a template'),
        findsWidgets,
      ); // empty-state secondary action
      expect(t.takeException(), isNull);
    },
  );
}
