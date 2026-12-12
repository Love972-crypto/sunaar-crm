import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/sso_config_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/sso_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// UI-redesign smoke for the SSO settings page (connect/settings
// template): status card + Step 1 (SP copy fields) + Step 2 (IdP form) render on
// desktop AND at 390px mobile with no overflow. Timed pumps — NEVER pumpAndSettle
// (BrandLoadingView carries a repeating animation).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifications extends NotificationsController {
  _FakeNotifications(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _FakeSsoApi extends SsoApi {
  _FakeSsoApi({this.configured = false, this.enabled = false})
    : super(_DummyClient());
  final bool configured;
  final bool enabled;

  @override
  Future<SsoConfigResult> getConfig() async => SsoConfigResult(
    config: SsoConfig(
      enabled: enabled,
      defaultRole: 'user',
      jitCreate: true,
      allowedDomains: const ['acme.com'],
      idpEntityId: configured
          ? 'https://accounts.google.com/o/saml2?idpid=X'
          : null,
      idpSsoUrl: configured
          ? 'https://accounts.google.com/o/saml2/idp?idpid=X'
          : null,
      idpX509Cert: configured ? '-----BEGIN CERTIFICATE-----\nabc' : null,
    ),
    sp: const SsoSpUrls(
      loginUrl: 'https://crmapi.anvatrix.org/v1/auth/sso/t1/login',
      acsUrl: 'https://crmapi.anvatrix.org/v1/auth/sso/t1/acs',
      metadataUrl: 'https://crmapi.anvatrix.org/v1/auth/sso/t1/metadata',
      entityId: 'urn:anvatrix:tenant:t1',
    ),
    roles: const ['manager', 'user'],
  );

  @override
  Future<SsoConfig> updateConfig(Map<String, dynamic> patch) async => SsoConfig(
    enabled: patch['enabled'] == true,
    defaultRole: 'user',
    jitCreate: true,
    allowedDomains: const [],
  );
}

AppState _state() {
  final s = AppState();
  s.setSession(
    user: AppUser(id: 'me', tenantId: 't1', role: 'admin', name: 'Boss'),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _wrap({
  required _FakeSsoApi api,
  ThemeMode themeMode = ThemeMode.light,
}) {
  final state = _state();
  final notifApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotifications(notifApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: SsoConfigPage(api: api),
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

Future<void> _settle(WidgetTester t) async {
  await t.pump();
  await t.pump(const Duration(milliseconds: 60));
  await t.pump(const Duration(milliseconds: 60));
}

void main() {
  testWidgets(
    'desktop: status card + Step 1/Step 2 render; unconfigured → Setup needed',
    (t) async {
      _size(t, 1440, 1200);
      await t.pumpWidget(_wrap(api: _FakeSsoApi()));
      await _settle(t);

      expect(find.text('SAML single sign-on'), findsOneWidget);
      expect(find.text('Setup needed'), findsOneWidget); // honest status chip
      // Status never reads by colour alone — the chip pairs an icon (§5.4).
      expect(find.byIcon(Icons.build_circle_outlined), findsOneWidget);
      expect(find.text('Step 1 — give these to your IdP'), findsOneWidget);
      expect(find.text('Step 2 — your IdP details'), findsOneWidget);
      // The three SP copy fields (shared AppCopyField) with copy affordances.
      expect(find.text('ACS / Reply URL'), findsOneWidget);
      expect(find.byIcon(Icons.copy_rounded), findsNWidgets(3));
      // Switch rows come from the shared settings list (not a hand-rolled tile).
      expect(find.text('Enable SSO'), findsOneWidget);
      expect(find.text('Auto-create users (JIT)'), findsOneWidget);
      expect(t.takeException(), isNull, reason: 'desktop SSO page threw');
    },
  );

  testWidgets('configured-but-off shows the correct status chip', (t) async {
    _size(t, 1440, 1200);
    await t.pumpWidget(_wrap(api: _FakeSsoApi(configured: true)));
    await _settle(t);
    expect(find.text('Configured — off'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('enabled + configured shows the Enabled status chip', (t) async {
    _size(t, 1440, 1200);
    await t.pumpWidget(
      _wrap(api: _FakeSsoApi(configured: true, enabled: true)),
    );
    await _settle(t);
    expect(find.text('Enabled'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('mobile 390: renders with no overflow', (t) async {
    _size(t, 390, 1400);
    await t.pumpWidget(_wrap(api: _FakeSsoApi()));
    await _settle(t);
    expect(find.text('SAML single sign-on'), findsOneWidget);
    // Stacked-trailing path (<420px inner): the status chip stays mounted
    // below the title instead of squeezing it.
    expect(find.text('Setup needed'), findsOneWidget);
    expect(
      t.takeException(),
      isNull,
      reason: 'mobile SSO page overflowed/threw',
    );
  });

  testWidgets('SSO passes the required light/dark width matrix', (t) async {
    _size(t, 320, 1400);
    for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
      for (final width in const [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
        t.view.physicalSize = Size(width, 1400);
        await t.pumpWidget(_wrap(api: _FakeSsoApi(), themeMode: mode));
        await _settle(t);

        expect(find.text('SAML single sign-on'), findsOneWidget);
        expect(
          t.takeException(),
          isNull,
          reason: 'SSO failed at $width in ${mode.name}',
        );
      }
    }
  });
}
