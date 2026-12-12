import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/whatsapp_connect_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/whatsapp_connect_api.dart';
import 'package:anvatrix_crm/services/whatsapp_embedded_signup.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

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

class _FakeWaApi extends WhatsAppConnectApi {
  _FakeWaApi({required this.connection}) : super(_DummyClient());
  final WaConnection connection;

  @override
  Future<WaConnection> get() async => connection;

  @override
  Future<WaConnection> completeEmbeddedSignup({
    required String code,
    required String phoneNumberId,
    required String wabaId,
    String? businessId,
    String? redirectUri,
  }) async => connection;

  @override
  Future<WaConnection> disconnect() async => connection;

  // Owner ask 22-Aug-2026 — own-Cloud-API + live health fakes.
  int verifyCalls = 0;
  int connectCalls = 0;
  int registerCalls = 0;
  WaConnection? connectResult;
  WaConnection? registerResult;
  WaConnectionHealth healthResult = const WaConnectionHealth(
    ok: true,
    checkedAt: '2026-08-22T10:00:00.000Z',
    verification: WaCloudVerification(
      phone: WaCloudPhoneFacts(
        phoneNumberId: '1104021499472536',
        displayPhoneNumber: '+91 98765 43210',
        verifiedName: 'Anvatrix Demo',
        qualityRating: 'GREEN',
        status: 'CONNECTED',
      ),
      appId: '777000111222',
      appName: 'Client App',
      wabaPhoneMatch: true,
      appSubscribed: true,
      pointsToCrm: true,
    ),
  );

  @override
  Future<WaConnectionHealth> health() async => healthResult;

  @override
  Future<WaCloudVerification> verify({
    required String phoneNumberId,
    required String wabaId,
    required String accessToken,
  }) async {
    verifyCalls++;
    return healthResult.verification!;
  }

  @override
  Future<WaConnection> connect({
    required String phoneNumberId,
    required String wabaId,
    required String accessToken,
    required String webhookVerifyToken,
    required String appSecret,
    bool autoWebhook = true,
  }) async {
    connectCalls++;
    return connectResult ?? connection;
  }

  @override
  Future<WaConnection> registerPhone({required String pin}) async {
    registerCalls++;
    return registerResult ?? connection;
  }
}

class _InteractiveWaApi extends WhatsAppConnectApi {
  _InteractiveWaApi({required this.getResults, required this.onComplete})
    : super(_DummyClient());

  final List<WaConnection> getResults;
  final Future<WaConnection> Function() onComplete;
  int getCalls = 0;

  @override
  Future<WaConnection> get() async {
    final index = getCalls < getResults.length
        ? getCalls
        : getResults.length - 1;
    getCalls++;
    return getResults[index];
  }

  @override
  Future<WaConnection> completeEmbeddedSignup({
    required String code,
    required String phoneNumberId,
    required String wabaId,
    String? businessId,
    String? redirectUri,
  }) => onComplete();

  @override
  Future<WaConnectionHealth> health() async =>
      const WaConnectionHealth(ok: false, error: 'whatsapp_not_connected');
}

const _notConnected = WaConnection(
  connected: false,
  phoneNumberId: null,
  wabaId: null,
  accessTokenSet: false,
  webhookConfigured: false,
  webhookVerifyTokenSet: false,
  appSecretSet: false,
  webhookUrl: 'https://crmapi.test/v1/webhooks/whatsapp/cloud/t1',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: '1020276163723511',
  embeddedSignupConfigId: '1717802672672363',
  graphApiVersion: 'v26.0',
);

const _connected = WaConnection(
  connected: true,
  phoneNumberId: '1104021499472536',
  wabaId: '1032338329803020',
  accessTokenSet: true,
  webhookConfigured: true,
  webhookVerifyTokenSet: true,
  appSecretSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/whatsapp/cloud/t1',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: '1020276163723511',
  embeddedSignupConfigId: '1717802672672363',
  graphApiVersion: 'v26.0',
);

const _connectedVerified = WaConnection(
  connected: true,
  phoneNumberId: '1104021499472536',
  wabaId: '1032338329803020',
  accessTokenSet: true,
  webhookConfigured: true,
  webhookVerifyTokenSet: true,
  appSecretSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/whatsapp/cloud/t1',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: '1020276163723511',
  embeddedSignupConfigId: '1717802672672363',
  graphApiVersion: 'v26.0',
  embeddedSignupCompletion: WaEmbeddedSignupCompletion(
    subscribed: true,
    webhookOverridden: true,
    registered: true,
  ),
);

const _ownCloudConnected = WaConnection(
  connected: true,
  phoneNumberId: '1104021499472536',
  wabaId: '1032338329803020',
  accessTokenSet: true,
  webhookConfigured: true,
  webhookVerifyTokenSet: true,
  appSecretSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/whatsapp/cloud/t1',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: '1020276163723511',
  embeddedSignupConfigId: '1717802672672363',
  graphApiVersion: 'v26.0',
  connectMode: 'own_cloud_api',
  registrationState: 'registered',
  webhookState: 'overridden',
  webhookSetup: WaWebhookSetup(
    attempted: true,
    subscribed: true,
    overridden: true,
  ),
);

const _pinRequired = WaConnection(
  connected: true,
  phoneNumberId: '1104021499472536',
  wabaId: '1032338329803020',
  accessTokenSet: true,
  webhookConfigured: true,
  webhookVerifyTokenSet: true,
  appSecretSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/whatsapp/cloud/t1',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: '1020276163723511',
  embeddedSignupConfigId: '1717802672672363',
  graphApiVersion: 'v26.0',
  connectMode: 'embedded_signup',
  registrationState: 'pin_required',
  pinRequired: true,
  webhookState: 'overridden',
);

const _manualWebhook = WaConnection(
  connected: true,
  phoneNumberId: '1104021499472536',
  wabaId: '1032338329803020',
  accessTokenSet: true,
  webhookConfigured: true,
  webhookVerifyTokenSet: true,
  appSecretSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/whatsapp/cloud/t1',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: '1020276163723511',
  embeddedSignupConfigId: '1717802672672363',
  graphApiVersion: 'v26.0',
  connectMode: 'own_cloud_api',
  registrationState: 'registered',
  webhookState: 'manual',
  webhookSetup: WaWebhookSetup(
    attempted: true,
    subscribed: true,
    overridden: false,
    error: 'Meta refused the override',
  ),
);

Widget _host(
  WaConnection connection, {
  WhatsAppConnectApi? api,
  WhatsAppSignupLauncher? signupLauncher,
  WhatsAppSignupCanceller? signupCanceller,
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
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<WhatsAppConnectApi>.value(
        value: api ?? _FakeWaApi(connection: connection),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: WhatsAppConnectPage(
        signupLauncher: signupLauncher,
        signupCanceller: signupCanceller,
      ),
    ),
  );
}

void _size(WidgetTester tester, double width, double height) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = Size(width, height);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _pump(WidgetTester tester, WaConnection connection) async {
  await tester.pumpWidget(_host(connection));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 60));
}

void main() {
  testWidgets(
    'Connect WhatsApp page renders self-serve setup without overflow',
    (tester) async {
      _size(tester, 1200, 900);
      await _pump(tester, _notConnected);

      expect(tester.takeException(), isNull);
      expect(find.text('Self-serve setup'), findsOneWidget);
      expect(find.text('Connect WhatsApp'), findsWidgets);
      expect(find.text('Browser signup'), findsOneWidget);
      expect(
        find.text('Ready to connect a WhatsApp Business number.'),
        findsOneWidget,
      );
      expect(find.text('Readiness'), findsOneWidget);
    },
  );

  testWidgets('connected state shows IDs and disconnect on phone width', (
    tester,
  ) async {
    _size(tester, 390, 920);
    await _pump(tester, _connected);

    expect(tester.takeException(), isNull);
    expect(find.text('Reconnect WhatsApp'), findsOneWidget);
    expect(find.text('Disconnect'), findsOneWidget);
    expect(find.text('Phone number ID'), findsOneWidget);
    expect(find.text('WABA ID'), findsOneWidget);
  });

  testWidgets(
    'all required breakpoints render in light and dark without overflow',
    (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      for (final themeMode in [ThemeMode.light, ThemeMode.dark]) {
        for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
          tester.view.devicePixelRatio = 1.0;
          tester.view.physicalSize = Size(width, 1000);
          await tester.pumpWidget(
            _host(_connectedVerified, themeMode: themeMode),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 60));
          expect(
            tester.takeException(),
            isNull,
            reason: '$width ${themeMode.name}',
          );
        }
      }
    },
  );

  testWidgets('popup wait and backend finalization are distinct phases', (
    tester,
  ) async {
    _size(tester, 1200, 900);
    final launch = Completer<WhatsAppEmbeddedSignupResult?>();
    final complete = Completer<WaConnection>();
    final api = _InteractiveWaApi(
      getResults: const [_notConnected],
      onComplete: () => complete.future,
    );
    await tester.pumpWidget(
      _host(
        _notConnected,
        api: api,
        signupLauncher:
            ({required appId, required configId, required graphApiVersion}) =>
                launch.future,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(find.widgetWithText(AppButton, 'Connect WhatsApp'));
    await tester.pump();
    expect(find.text('Waiting for Meta...'), findsOneWidget);
    expect(find.text('Cancel wait'), findsOneWidget);

    launch.complete(
      const WhatsAppEmbeddedSignupResult(
        code: 'AQ-test-code',
        wabaId: '1032338329803020',
        phoneNumberId: '1104021499472536',
      ),
    );
    await tester.pump();
    expect(find.text('Finalizing connection...'), findsOneWidget);
    expect(find.text('Cancel wait'), findsNothing);

    complete.complete(_connectedVerified);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Message events'), findsOneWidget);
    expect(find.text('Confirmed'), findsNWidgets(3));
    expect(
      find.text(
        'Connected. Meta confirmed the business subscription, webhook callback, and phone registration.',
      ),
      findsWidgets,
    );
  });

  testWidgets('Cancel wait invokes browser cancellation only in popup phase', (
    tester,
  ) async {
    _size(tester, 390, 920);
    final launch = Completer<WhatsAppEmbeddedSignupResult?>();
    var cancelled = false;
    await tester.pumpWidget(
      _host(
        _notConnected,
        signupLauncher:
            ({required appId, required configId, required graphApiVersion}) =>
                launch.future,
        signupCanceller: () {
          cancelled = true;
          return true;
        },
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(find.widgetWithText(AppButton, 'Connect WhatsApp'));
    await tester.pump();
    await tester.tap(find.widgetWithText(AppButton, 'Cancel wait'));
    await tester.pump();

    expect(cancelled, true);
    expect(find.text('Waiting for Meta...'), findsNothing);
    expect(
      find.text(
        'Stopped waiting for Meta. The CRM did not save connection credentials.',
      ),
      findsWidgets,
    );
  });

  testWidgets('finalize timeout reconciles matching saved connection', (
    tester,
  ) async {
    _size(tester, 1200, 900);
    final api = _InteractiveWaApi(
      getResults: const [_notConnected, _connected],
      onComplete: () async => throw DioException(
        requestOptions: RequestOptions(
          path: '/v1/settings/whatsapp/embedded-signup/complete',
        ),
        type: DioExceptionType.receiveTimeout,
      ),
    );
    await tester.pumpWidget(
      _host(
        _notConnected,
        api: api,
        signupLauncher:
            ({
              required appId,
              required configId,
              required graphApiVersion,
            }) async => const WhatsAppEmbeddedSignupResult(
              code: 'AQ-test-code',
              wabaId: '1032338329803020',
              phoneNumberId: '1104021499472536',
            ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    await tester.tap(find.widgetWithText(AppButton, 'Connect WhatsApp'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(api.getCalls, 2);
    expect(
      find.text(
        'The confirmation response was delayed, but the CRM verified that these WhatsApp credentials were saved.',
      ),
      findsWidgets,
    );
    expect(find.text('Reconnect WhatsApp'), findsOneWidget);
  });
  testWidgets(
    'own-Cloud-API path: verify shows Meta facts, then connect saves and closes',
    (tester) async {
      _size(tester, 1200, 900);
      final api = _FakeWaApi(connection: _notConnected)
        ..connectResult = _ownCloudConnected;
      await tester.pumpWidget(_host(_notConnected, api: api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      final open = find.byKey(const ValueKey('whatsapp-own-cloud-api-button'));
      expect(open, findsOneWidget);
      await tester.ensureVisible(open);
      await tester.tap(open);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(find.text('Connect existing Cloud API number'), findsWidgets);
      await tester.enterText(
        find.byKey(const ValueKey('whatsapp-own-phone-number-id')),
        '1104021499472536',
      );
      await tester.enterText(
        find.byKey(const ValueKey('whatsapp-own-waba-id')),
        '1032338329803020',
      );
      await tester.enterText(
        find.byKey(const ValueKey('whatsapp-own-access-token')),
        'EAAtest-permanent-token-xyz-long-enough',
      );
      await tester.tap(
        find.byKey(const ValueKey('whatsapp-own-verify-button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(api.verifyCalls, 1);
      expect(
        find.byKey(const ValueKey('whatsapp-own-verification')),
        findsOneWidget,
      );
      expect(find.text('+91 98765 43210'), findsOneWidget);
      expect(find.text('Anvatrix Demo'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('whatsapp-own-app-secret')),
        'zz-cloud-meta-app-secret-123456',
      );
      await tester.tap(
        find.byKey(const ValueKey('whatsapp-own-connect-button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(api.connectCalls, 1);
      expect(
        find.byKey(const ValueKey('whatsapp-own-verification')),
        findsNothing,
      );
      expect(find.text('Own Cloud API app'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'pin_required shows the PIN action and registers through the API',
    (tester) async {
      _size(tester, 390, 920);
      final api = _FakeWaApi(connection: _pinRequired)
        ..registerResult = _ownCloudConnected;
      await tester.pumpWidget(_host(_pinRequired, api: api));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(
        find.text(
          'Connected. Enter the number’s two-step PIN to finish registration.',
        ),
        findsOneWidget,
      );
      expect(find.text('PIN needed'), findsOneWidget);
      final button = find.byKey(const ValueKey('whatsapp-register-pin-button'));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.enterText(
        find.byKey(const ValueKey('whatsapp-pin-field')),
        '246810',
      );
      await tester.tap(find.byKey(const ValueKey('whatsapp-pin-submit')));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(api.registerCalls, 1);
      expect(find.text('PIN needed'), findsNothing);
      expect(find.text('Registered'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('manual webhook state explains the Meta dashboard step', (
    tester,
  ) async {
    _size(tester, 768, 1024);
    await tester.pumpWidget(
      _host(_manualWebhook, api: _FakeWaApi(connection: _manualWebhook)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));

    expect(
      find.text(
        'Connected. Point your Meta app’s webhook at the CRM URL below to receive messages.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Callback URL'), findsOneWidget);
    expect(find.text('Webhook URL'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'live health rows render Meta facts and a failed check honestly',
    (tester) async {
      _size(tester, 1200, 900);
      await tester.pumpWidget(
        _host(
          _ownCloudConnected,
          api: _FakeWaApi(connection: _ownCloudConnected),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));

      expect(find.text('Number status'), findsOneWidget);
      expect(find.text('Quality rating'), findsOneWidget);
      expect(find.text('Points to CRM'), findsOneWidget);
      expect(find.text('+91 98765 43210'), findsOneWidget);
      expect(
        find.byKey(const ValueKey('whatsapp-health-recheck-button')),
        findsOneWidget,
      );

      final failing = _FakeWaApi(connection: _ownCloudConnected)
        ..healthResult = const WaConnectionHealth(
          ok: false,
          error: 'cloud_api_unreachable',
          detail: 'Error validating access token · code 190',
        );
      await tester.pumpWidget(_host(_ownCloudConnected, api: failing));
      await tester.pump();
      final recheck = find.byKey(
        const ValueKey('whatsapp-health-recheck-button'),
      );
      await tester.ensureVisible(recheck);
      await tester.tap(recheck);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expect(find.text('Unavailable'), findsOneWidget);
      expect(
        find.text('Error validating access token · code 190'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
}
