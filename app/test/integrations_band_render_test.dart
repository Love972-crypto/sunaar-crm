// The Integration hub's page-level body gutter (`D-401`).
//
// Figma Connections Desktop `97:140` / DARK `103:2108`, Tablet `101:924`,
// Mobile `102:1673` / DARK `103:3183`, LOADING `574:5266`: the header block and
// everything under it sit at ONE inset — 28 across / 24 down at gap 16 on the
// tablet and desktop bands, 16 / 16 at gap 12 on a phone.
//
// The edges that matter are the CONTRACT's (600 / 1024), not `Responsive`'s
// (480 / 900 / 1440). 700 and 1000 are the decisive pair: the page used to read
// `context.responsive(mobile: 16, tablet: 24, desktop: 24)`, which hands 24 at
// both — the tablet's value at 700 and the desktop's at 1000 — where the frames
// ask for 28. 599 -> 600 is the edge that moves.

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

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

Widget _host(IntegrationStatusController status) {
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
      ChangeNotifierProvider<IntegrationStatusController>.value(value: status),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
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

/// (gutterX, padY, gap) per band — mobile below 600, the shared wide numbers
/// from 600 up.
({double gutterX, double padY, double gap}) _expected(double width) =>
    width < 600
    ? (gutterX: 16, padY: 16, gap: 12)
    : (gutterX: 28, padY: 24, gap: 16);

void main() {
  const widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];

  for (final width in widths) {
    testWidgets('Integration hub body gutter at ${width.toInt()}', (
      tester,
    ) async {
      tester.view.physicalSize = Size(width, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final status = _connectedStatus();
      addTearDown(status.dispose);

      await tester.pumpWidget(_host(status));
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
        // Non-vacuity: this is the LOADED page, not the branded loading view —
        // all eight connectors are on screen before any geometry is read.
        expect(find.text('Integration'), findsOneWidget);
        expect(find.byType(IntegrationCard), findsNWidgets(8));
      }

      final e = _expected(width);

      expect(
        tester.widget<Padding>(find.byKey(integrationsHeaderKey)).padding,
        EdgeInsets.fromLTRB(e.gutterX, e.padY, e.gutterX, e.gap),
        reason: 'header gutter at ${width.toInt()}',
      );
      expect(
        tester.widget<Padding>(find.byKey(integrationsBodyKey)).padding,
        EdgeInsets.fromLTRB(e.gutterX, 0, e.gutterX, e.padY),
        reason: 'body gutter at ${width.toInt()}',
      );

      expect(tester.takeException(), isNull);
    });
  }
}
