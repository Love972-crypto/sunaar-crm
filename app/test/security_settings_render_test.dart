import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/security_settings_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/security_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_chip.dart';
import 'package:anvatrix_crm/widgets/app_copy_field.dart';

// Day 183/184 — Security settings render test (IP allowlist + session timeout) with a FAKE api.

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

class _FakeSecurityApi extends SecurityApi {
  _FakeSecurityApi({this.timeout = 60, this.entries = const ['203.0.113.0/24']})
    : super(_DummyClient());

  final int? timeout;
  final List<String> entries;

  @override
  Future<SecurityConfig> getConfig() async => SecurityConfig(
    ipAllowlist: entries,
    sessionTimeoutMinutes: timeout,
    currentIp: '203.0.113.9',
  );

  @override
  Future<SecurityConfig> updateConfig({
    required List<String> ipAllowlist,
    required int? sessionTimeoutMinutes,
  }) async => SecurityConfig(
    ipAllowlist: ipAllowlist,
    sessionTimeoutMinutes: sessionTimeoutMinutes,
    currentIp: '203.0.113.9',
  );
}

AppState _adminState() {
  final s = AppState();
  s.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return s;
}

Widget _host(SecurityApi api, {ThemeMode themeMode = ThemeMode.light}) {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<SecurityApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: themeMode,
      home: SecuritySettingsPage(api: api),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  testWidgets('renders allowlist + timeout, shows current IP, adds an entry', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1100, 2000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_host(_FakeSecurityApi()));
    await _settle(tester);

    expect(find.text('IP allowlist'), findsOneWidget);
    expect(find.text('Session timeout'), findsOneWidget);
    expect(find.text('203.0.113.0/24'), findsOneWidget); // existing entry chip
    expect(find.byType(InputChip), findsNothing);
    expect(find.byType(AppChip), findsWidgets);
    expect(find.text('1 entry'), findsOneWidget); // honest header state chip
    // Pinned to the SHARED copy-field component, not just any text.
    expect(
      find.widgetWithText(AppCopyField, 'Your current IP'),
      findsOneWidget,
    );
    expect(
      find.textContaining('203.0.113.9'),
      findsWidgets,
    ); // current IP shown
    expect(tester.takeException(), isNull);

    await tester.enterText(
      find.byKey(const Key('ip_allowlist_add')),
      '10.0.0.0/8',
    );
    await tester.tap(find.text('Add'));
    await _settle(tester);
    expect(find.text('10.0.0.0/8'), findsOneWidget); // new entry chip appears
    expect(find.text('2 entries'), findsOneWidget); // chip count follows edits
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty allowlist shows the honest Open access chip', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1100, 2000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_host(_FakeSecurityApi(entries: const [])));
    await _settle(tester);

    expect(find.text('Open access'), findsOneWidget);
    // No lockout warning when nothing is restricted yet.
    expect(find.textContaining('locked out'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tolerates an out-of-preset saved timeout (no dropdown crash)', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1100, 2000);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    // 45 isn't one of the dropdown presets — the page must inject it, not assert.
    await tester.pumpWidget(_host(_FakeSecurityApi(timeout: 45)));
    await _settle(tester);
    expect(find.text('45 minutes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320px layout stacks the IP action and has no overflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(320, 1100);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_host(_FakeSecurityApi()));
    await _settle(tester);

    expect(find.text('IP allowlist'), findsOneWidget);
    expect(find.widgetWithText(AppButton, 'Add'), findsOneWidget);
    // FormSection's stacked-trailing path (<420px inner width): the state
    // chip must still be mounted below the title, never dropped.
    expect(find.text('1 entry'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('security page passes the required light/dark width matrix', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 1100);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    for (final mode in const [ThemeMode.light, ThemeMode.dark]) {
      for (final width in const [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
        tester.view.physicalSize = Size(width, 1100);
        await tester.pumpWidget(_host(_FakeSecurityApi(), themeMode: mode));
        await _settle(tester);

        expect(find.text('IP allowlist'), findsOneWidget);
        expect(
          tester.takeException(),
          isNull,
          reason: 'Security failed at $width in ${mode.name}',
        );
      }
    }
  });
}
