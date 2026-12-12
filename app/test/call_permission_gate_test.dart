import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

class _FakeBridge extends CallLogBridge {
  _FakeBridge(this.status);

  final CallLogPermissionStatus status;
  int permissionRequests = 0;

  @override
  Future<CallLogPermissionStatus> permissionStatus() async => status;

  @override
  Future<CallLogPermissionStatus> requestPermissions() async {
    permissionRequests++;
    return status;
  }
}

// Supported Android device that has NOT granted call-log access yet → the first-run ask applies.
const _notGranted = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: false,
  phoneStateGranted: false,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: false,
  oemAutostartRequired: false,
  manufacturer: 'Xiaomi',
  batteryLevelPercent: 80,
);

Widget _host(AppUser user, CallLogBridge bridge) {
  final appState = AppState()..updateCurrentUser(user);
  final api = ApiClient(appState);
  final notificationApi = NotificationApi(api);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      Provider<CallLogBridge>.value(value: bridge),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: const AppShell(activeNav: 'calls', child: SizedBox.shrink()),
    ),
  );
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
    'a call-tracked agent on Android is asked for call access once on first entry',
    (tester) async {
      const agent = AppUser(
        id: 'u1',
        tenantId: 't1',
        role: 'user',
        name: 'Asha Agent',
        isCrmUser: true,
      );
      await tester.pumpWidget(_host(agent, _FakeBridge(_notGranted)));
      // Flush the post-frame callback + the async status/prefs reads, then the sheet animation.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();

      expect(find.text('Sync your office calls'), findsOneWidget);
      expect(find.text('Allow access'), findsOneWidget);

      // Tapping "Allow access" fires the actual OS request and records that we asked.
      await tester.tap(find.text('Allow access'));
      await tester.pumpAndSettle();

      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool('call_perm_prompted_u1'), isTrue);
    },
  );
}
