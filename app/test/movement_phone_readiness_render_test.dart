import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/movement_tracker.dart';
import 'package:anvatrix_crm/widgets/movement_phone_readiness.dart';

class _FakeSettingsBridge extends CallLogBridge {
  int appSettingsOpens = 0;
  int batterySettingsOpens = 0;
  int autostartSettingsOpens = 0;
  int permissionRequests = 0;

  @override
  bool get isAndroid => true;

  @override
  Future<CallLogPermissionStatus> permissionStatus() async =>
      const CallLogPermissionStatus(
        supported: true,
        readCallLogGranted: false,
        phoneStateGranted: false,
        mediaAudioRequired: false,
        mediaAudioGranted: false,
        manageStorageRequired: false,
        manageStorageGranted: false,
        batteryOptimizationRequired: true,
        batteryOptimizationIgnored: false,
        oemAutostartRequired: true,
        manufacturer: 'Xiaomi',
      );

  @override
  Future<CallLogPermissionStatus> requestPermissions() async {
    permissionRequests++;
    return permissionStatus();
  }

  @override
  Future<bool> openAppSettings() async {
    appSettingsOpens++;
    return true;
  }

  @override
  Future<bool> openBatteryOptimizationSettings() async {
    batterySettingsOpens++;
    return true;
  }

  @override
  Future<bool> openOemAutostartSettings() async {
    autostartSettingsOpens++;
    return true;
  }
}

const _readiness = MovementTrackingPreflightResult(
  status: MovementTrackingReadinessStatus.backgroundLocationSettingsRequired,
  preciseLocationGranted: true,
  backgroundLocationGranted: false,
  notificationGranted: true,
  providerEnabled: true,
  batteryOptimizationIgnored: false,
  backgroundRestricted: true,
  degraded: true,
  provider: 'gps',
);

// Precise + notification NOT granted → the "Grant location & notifications" affordance appears.
const _readinessNeedsGrant = MovementTrackingPreflightResult(
  status: MovementTrackingReadinessStatus.permissionDenied,
  preciseLocationGranted: false,
  backgroundLocationGranted: false,
  notificationGranted: false,
  providerEnabled: true,
  batteryOptimizationIgnored: false,
  backgroundRestricted: true,
  degraded: true,
  provider: 'gps',
);

Widget _host({
  required ThemeMode mode,
  required CallLogBridge service,
  MovementTrackingPreflightResult readiness = _readiness,
}) =>
    MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: mode,
      home: Scaffold(
        body: HrmsClayScope(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: MovementPhoneReadiness(
              status: readiness,
              service: service,
              oemAutostartRequired: true,
            ),
          ),
        ),
      ),
    );

void main() {
  const widths = [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0];
  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    for (final width in widths) {
      testWidgets(
        'movement readiness is overflow-safe at ${width.toInt()} ${mode.name}',
        (tester) async {
          tester.view.physicalSize = Size(width, 1800);
          tester.view.devicePixelRatio = 1;
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.pumpWidget(
            _host(mode: mode, service: _FakeSettingsBridge()),
          );
          await tester.pump();

          expect(find.text('Movement phone readiness'), findsOneWidget);
          expect(find.text('Precise location'), findsOneWidget);
          expect(find.text('Background location'), findsOneWidget);
          expect(find.text('Notifications'), findsOneWidget);
          expect(find.text('GPS provider'), findsOneWidget);
          expect(find.text('Battery unrestricted'), findsOneWidget);
          expect(find.text('OEM Auto-start'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('settings actions never request movement permission', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final service = _FakeSettingsBridge();
    await tester.pumpWidget(_host(mode: ThemeMode.light, service: service));

    for (final key in const [
      'movement-open-app-settings',
      'movement-open-battery-settings',
      'movement-open-autostart-settings',
    ]) {
      final button = find.byKey(ValueKey(key));
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
    }

    expect(service.appSettingsOpens, 1);
    expect(service.batterySettingsOpens, 1);
    expect(service.autostartSettingsOpens, 1);
    expect(service.permissionRequests, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('grant button shows only when a movement permission is missing', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    const grantKey = ValueKey('movement-grant-location');

    // Precise + notification granted (the default fixture) → no grant affordance.
    await tester.pumpWidget(
      _host(mode: ThemeMode.light, service: _FakeSettingsBridge()),
    );
    await tester.pump();
    expect(find.byKey(grantKey), findsNothing);

    // Missing precise/notification → the grant button appears.
    await tester.pumpWidget(
      _host(
        mode: ThemeMode.light,
        service: _FakeSettingsBridge(),
        readiness: _readinessNeedsGrant,
      ),
    );
    await tester.pump();
    expect(find.byKey(grantKey), findsOneWidget);
    expect(find.text('Grant location & notifications'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
