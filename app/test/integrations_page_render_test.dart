import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/integrations_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/integration_status_controller.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/brand_loading_view.dart';
import 'package:anvatrix_crm/widgets/integration_card.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

Widget _host({
  IntegrationStatusController? status,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Ada Admin',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final client = _DummyClient();
  final notifApi = NotificationApi(client);
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<ApiClient>.value(value: client),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      if (status != null)
        ChangeNotifierProvider<IntegrationStatusController>.value(
          value: status,
        ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: const IntegrationsPage(),
    ),
  );
}

IntegrationStatusController _connectedStatus() =>
    IntegrationStatusController.test(
      whatsAppConnected: true,
      facebookConnected: true,
      instagramConnected: true,
      googleSheetsConnected: true,
      websiteConnected: true,
      webhookConnected: true,
    );

Future<void> _pumpAt(
  WidgetTester tester,
  Size size, {
  IntegrationStatusController? status,
  ThemeMode themeMode = ThemeMode.light,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(_host(status: status, themeMode: themeMode));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 100));
}

void main() {
  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'Integration hub has no overflow at ${width.toInt()} ${mode.name}',
        (tester) async {
          final status = _connectedStatus();
          addTearDown(status.dispose);
          await _pumpAt(
            tester,
            Size(width, width < 600 ? 844 : 900),
            status: status,
            themeMode: mode,
          );

          expect(tester.takeException(), isNull);
          expect(find.text('Integration'), findsOneWidget);
          expect(find.byType(IntegrationCard), findsNWidgets(8));
          expect(find.text('Connector setup and status'), findsNothing);
          expect(find.text('Coming soon'), findsNothing);
          expect(
            tester.element(find.text('WhatsApp').first).isHrmsClay,
            isTrue,
          );
        },
      );
    }
  }

  testWidgets('first status load uses the branded loading state', (
    tester,
  ) async {
    await _pumpAt(tester, const Size(390, 844));

    expect(tester.takeException(), isNull);
    expect(find.byType(BrandLoadingView), findsOneWidget);
    expect(find.text('Checking integration status'), findsOneWidget);
    expect(find.byType(IntegrationCard), findsNothing);
  });

  testWidgets(
    'future connectors are honest and search empty has no reset CTA',
    (tester) async {
      final status = _connectedStatus();
      addTearDown(status.dispose);
      await _pumpAt(tester, const Size(1024, 900), status: status);

      expect(find.text('Unavailable'), findsNWidgets(4));
      expect(find.text('Coming soon'), findsNothing);

      await tester.enterText(
        find.widgetWithText(TextField, 'Search integrations...'),
        'no-such-connector',
      );
      await tester.pump();

      expect(find.text('No integration found'), findsOneWidget);
      expect(find.text('Clear search'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
