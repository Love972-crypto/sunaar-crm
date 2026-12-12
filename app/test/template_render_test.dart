import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/whatsapp_template.dart';
import 'package:anvatrix_crm/pages/app/template_management_page.dart';
import 'package:anvatrix_crm/pages/app/submit_template_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/whatsapp_connect_api.dart';
import 'package:anvatrix_crm/services/whatsapp_template_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// WhatsApp templates (§7.6 Day 73-74) render smoke — the list (status badge + category chip), the
// empty state, the on-brand composer (FormSection cards), and the LIVE preview reacting to input.
// Timed pump()s let async readiness/list requests complete without pumpAndSettle.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeTemplateApi extends WhatsAppTemplateApi {
  _FakeTemplateApi(this._items) : super(_DummyClient());
  final List<WhatsAppTemplate> _items;
  @override
  Future<List<WhatsAppTemplate>> list({bool sync = false}) async => _items;
}

const _readyConnection = WaConnection(
  connected: true,
  phoneNumberId: 'phone-1',
  wabaId: 'waba-1',
  accessTokenSet: true,
  webhookConfigured: true,
  webhookVerifyTokenSet: true,
  appSecretSet: true,
  webhookUrl: 'https://example.test/webhook',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: 'app-1',
  embeddedSignupConfigId: 'config-1',
  graphApiVersion: 'v26.0',
);

const _disconnectedConnection = WaConnection(
  connected: false,
  phoneNumberId: null,
  wabaId: null,
  accessTokenSet: false,
  webhookConfigured: false,
  webhookVerifyTokenSet: false,
  appSecretSet: false,
  webhookUrl: null,
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: 'app-1',
  embeddedSignupConfigId: 'config-1',
  graphApiVersion: 'v26.0',
);

class _FakeConnectApi extends WhatsAppConnectApi {
  _FakeConnectApi(this.connection, {this.fail = false}) : super(_DummyClient());

  final WaConnection connection;
  final bool fail;

  @override
  Future<WaConnection> get() async {
    if (fail) throw StateError('connection check failed');
    return connection;
  }
}

Widget _wrap(
  Widget home,
  List<WhatsAppTemplate> items, {
  WaConnection connection = _readyConnection,
  bool connectionError = false,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<WhatsAppTemplateApi>.value(value: _FakeTemplateApi(items)),
      Provider<WhatsAppConnectApi>.value(
        value: _FakeConnectApi(connection, fail: connectionError),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: home,
    ),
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

void main() {
  testWidgets('list renders templates with status badge + category chip', (
    t,
  ) async {
    _size(t, 420, 900);
    await t.pumpWidget(
      _wrap(const TemplateManagementPage(), const [
        WhatsAppTemplate(
          id: '1',
          name: 'order_ready',
          language: 'en',
          category: 'UTILITY',
          body: 'Hi {{1}}, your order is ready.',
          status: WaTemplateStatus.approved,
        ),
        WhatsAppTemplate(
          id: '2',
          name: 'promo_offer',
          language: 'hi',
          category: 'MARKETING',
          body: 'Big sale!',
          status: WaTemplateStatus.pending,
        ),
      ]),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('order_ready'), findsOneWidget);
    expect(find.text('promo_offer'), findsOneWidget);
    // KPI labels and card status chips intentionally repeat these operational states.
    expect(find.text('Approved'), findsWidgets);
    expect(find.text('Pending review'), findsWidgets);
    expect(find.text('UTILITY'), findsOneWidget); // category chip
    expect(
      find.byTooltip('New template'),
      findsOneWidget,
    ); // compact header action
    expect(find.text('Total'), findsOneWidget);
    expect(find.text('Needs attention'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('empty state when there are no templates', (t) async {
    _size(t, 420, 900);
    await t.pumpWidget(_wrap(const TemplateManagementPage(), const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.textContaining('No templates yet'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      'template list stays overflow-safe at required widths in ${mode.name}',
      (t) async {
        for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
          t.view.physicalSize = Size(width, 1000);
          t.view.devicePixelRatio = 1;
          await t.pumpWidget(
            _wrap(const TemplateManagementPage(), const [
              WhatsAppTemplate(
                id: 'matrix-1',
                name: 'customer_order_ready_update',
                language: 'en',
                category: 'UTILITY',
                body: 'Hi {{1}}, your order is ready for collection.',
                status: WaTemplateStatus.approved,
              ),
            ], themeMode: mode),
          );
          await t.pump();
          await t.pump(const Duration(milliseconds: 300));

          expect(find.text('WhatsApp templates'), findsOneWidget);
          expect(find.text('customer_order_ready_update'), findsOneWidget);
          expect(
            t.takeException(),
            isNull,
            reason: 'width $width, ${mode.name}',
          );
        }
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      },
    );
  }

  testWidgets('composer renders the on-brand sections + live preview', (
    t,
  ) async {
    _size(t, 480, 2200);
    await t.pumpWidget(_wrap(const SubmitTemplatePage(), const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    expect(find.text('Create WhatsApp template'), findsOneWidget);
    expect(find.text('WhatsApp readiness'), findsOneWidget);
    expect(find.text('Template details'), findsOneWidget); // FormSection
    expect(find.text('Message'), findsOneWidget);
    expect(find.text('Buttons'), findsOneWidget);
    expect(find.text('Live preview'), findsOneWidget);
    expect(find.text('Language'), findsWidgets);
    expect(find.text('Category'), findsWidgets);
    expect(find.textContaining('Message body'), findsWidgets);
    expect(find.text('Add button'), findsOneWidget);
    expect(find.text('Submit for review'), findsOneWidget);
    // Empty body → the preview shows its placeholder.
    expect(
      find.textContaining('Your message will appear here'),
      findsOneWidget,
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('composer blocks editing when WhatsApp is disconnected', (
    t,
  ) async {
    _size(t, 320, 900);
    await t.pumpWidget(
      _wrap(
        const SubmitTemplatePage(),
        const [],
        connection: _disconnectedConnection,
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    expect(
      find.text('Connect WhatsApp before creating a template'),
      findsOneWidget,
    );
    // Compact: the action row collapses to icon buttons (tooltip keeps the label).
    expect(
      find.byKey(const ValueKey('tpl-open-whatsapp-setup')),
      findsOneWidget,
    );
    expect(find.byTooltip('Open WhatsApp setup'), findsOneWidget);
    expect(find.text('Template details'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('composer exposes readiness check failures with retry', (
    t,
  ) async {
    _size(t, 390, 900);
    await t.pumpWidget(
      _wrap(const SubmitTemplatePage(), const [], connectionError: true),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    expect(find.text('Could not check WhatsApp readiness'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(find.text('Template details'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('composer shows inline required-field validation', (t) async {
    _size(t, 390, 1000);
    await t.pumpWidget(_wrap(const SubmitTemplatePage(), const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));

    await t.ensureVisible(find.text('Submit for review'));
    await t.pump();
    await t.tap(find.text('Submit for review'));
    await t.pump();

    expect(find.text('Template name is required.'), findsOneWidget);
    expect(find.text('Message body is required.'), findsOneWidget);
    expect(find.byKey(const Key('template_submission_error')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    testWidgets(
      'composer stays overflow-safe at required widths in ${mode.name}',
      (t) async {
        for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
          t.view.physicalSize = Size(width, 900);
          t.view.devicePixelRatio = 1;
          await t.pumpWidget(
            _wrap(const SubmitTemplatePage(), const [], themeMode: mode),
          );
          await t.pump();
          await t.pump(const Duration(milliseconds: 100));

          expect(find.text('Create WhatsApp template'), findsOneWidget);
          expect(
            t.takeException(),
            isNull,
            reason: 'width $width, ${mode.name}',
          );
        }
        t.view.resetPhysicalSize();
        t.view.resetDevicePixelRatio();
      },
    );
  }

  testWidgets('preview updates live as the body is typed', (t) async {
    _size(t, 480, 2200);
    await t.pumpWidget(_wrap(const SubmitTemplatePage(), const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 800));

    expect(
      find.textContaining('Your message will appear here'),
      findsOneWidget,
    );
    await t.enterText(
      find.byKey(const Key('tpl_body')),
      'Your parcel has shipped',
    );
    await t.pump();

    expect(
      find.textContaining('Your message will appear here'),
      findsNothing,
    ); // placeholder gone
    expect(
      find.textContaining('Your parcel has shipped'),
      findsWidgets,
    ); // field + preview bubble
    expect(t.takeException(), isNull);
  });

  testWidgets('insert variable adds {{1}} then {{2}} and shows binding rows', (
    t,
  ) async {
    _size(t, 480, 2600);
    await t.pumpWidget(_wrap(const SubmitTemplatePage(), const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 800));

    await t.enterText(find.byKey(const Key('tpl_body')), 'Hi');
    await t.pump();
    final insert = find.byKey(const ValueKey('tpl-insert-body-variable'));
    await t.ensureVisible(insert);
    await t.tap(insert);
    await t.pump();
    await t.tap(insert);
    await t.pump();

    final body = t.widget<TextField>(
      find.descendant(
        of: find.byKey(const Key('tpl_body')),
        matching: find.byType(TextField),
      ),
    );
    expect(body.controller!.text, 'Hi {{1}} {{2}}');
    expect(find.text('Variables'), findsOneWidget);
    expect(find.byKey(const ValueKey('tpl-binding-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('tpl-binding-2')), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'named style: a suggestion inserts {{first_name}} and auto-binds it',
    (t) async {
      _size(t, 480, 2600);
      await t.pumpWidget(_wrap(const SubmitTemplatePage(), const []));
      await t.pump();
      await t.pump(const Duration(milliseconds: 800));

      // Switch the variable type to Name via the searchable select.
      final style = find.byKey(const ValueKey('tpl-variable-style'));
      await t.ensureVisible(style);
      await t.tap(style);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Name — {{first_name}}').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      final insert = find.byKey(const ValueKey('tpl-insert-body-variable'));
      await t.ensureVisible(insert);
      await t.tap(insert);
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Name this variable'), findsOneWidget);
      await t.tap(
        find.byKey(const ValueKey('tpl-variable-suggestion-first_name')),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));

      final body = t.widget<TextField>(
        find.descendant(
          of: find.byKey(const Key('tpl_body')),
          matching: find.byType(TextField),
        ),
      );
      expect(body.controller!.text, '{{first_name}}');
      expect(
        find.byKey(const ValueKey('tpl-binding-first_name')),
        findsOneWidget,
      );
      expect(
        find.text('First name'),
        findsWidgets,
      ); // auto-bound to the contact field
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'location header explains the send-time pin and previews a map card',
    (t) async {
      _size(t, 480, 2600);
      await t.pumpWidget(_wrap(const SubmitTemplatePage(), const []));
      await t.pump();
      await t.pump(const Duration(milliseconds: 800));

      final header = find.byKey(const ValueKey('tpl-header-type'));
      await t.ensureVisible(header);
      await t.tap(header);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.tap(find.text('Location').last);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      expect(find.textContaining('map pin'), findsOneWidget);
      expect(
        find.text('Pin is set when you send'),
        findsOneWidget,
      ); // preview location card
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('add button reveals a button card + bumps the counter', (
    t,
  ) async {
    _size(t, 480, 2600);
    await t.pumpWidget(_wrap(const SubmitTemplatePage(), const []));
    await t.pump();
    await t.pump(const Duration(milliseconds: 800));

    expect(find.text('Button 1'), findsNothing);
    expect(find.textContaining('0 of 3 added'), findsWidgets);

    await t.ensureVisible(find.text('Add button'));
    await t.pump();
    await t.tap(find.text('Add button'));
    await t.pump();

    expect(find.text('Button 1'), findsOneWidget);
    expect(find.textContaining('1 of 3 added'), findsWidgets);
    expect(t.takeException(), isNull);
  });
}
