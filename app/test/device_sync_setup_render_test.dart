import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/widgets/device_sync_setup.dart';

/// Minimal bridge that answers the permission status (the diagnostics need nothing else to
/// render) plus the OEM Auto-start deep-link result, so a test can assert the no-false-success
/// branch when that screen fails to open.
class _FakeBridge extends CallLogBridge {
  _FakeBridge(this.status);

  final CallLogPermissionStatus status;

  // Whether the OEM Auto-start deep link "opened" + how many times it was invoked.
  bool oemAutostartOpenResult = true;
  int oemAutostartOpens = 0;

  // Unused-app auto-revoke settings deep link (21-Aug-2026 audit).
  int autoRevokeOpens = 0;

  // Recording-access grant flow (Day 108).
  int permissionRequests = 0;
  CallLogPermissionStatus?
  requestResult; // returned by requestPermissions (defaults to [status])
  bool appSettingsOpenResult = true;
  int appSettingsOpens = 0;

  @override
  Future<CallLogPermissionStatus> permissionStatus() async => status;

  @override
  Future<bool> openOemAutostartSettings() async {
    oemAutostartOpens++;
    return oemAutostartOpenResult;
  }

  @override
  Future<bool> openAutoRevokeSettings() async {
    autoRevokeOpens++;
    return true;
  }

  @override
  Future<CallLogPermissionStatus> requestPermissions() async {
    permissionRequests++;
    return requestResult ?? status;
  }

  @override
  Future<bool> openAppSettings() async {
    appSettingsOpens++;
    return appSettingsOpenResult;
  }
}

const _xiaomiGranted = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: true,
  mediaAudioGranted: true,
  manageStorageRequired: true,
  manageStorageGranted: false,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: false,
  oemAutostartRequired: true,
  manufacturer: 'Xiaomi',
  batteryLevelPercent: 72,
  recordingSearchRoots: ['/storage/emulated/0/MIUI/sound_recorder/call_rec'],
);

// Battery level unavailable (e.g. a Pixel that didn't report it) — the diagnostic must read
// "Unknown", never a misleading healthy/green state.
const _unknownBattery = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: true,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Pixel',
);

// Recording scanning is actually granted (native recordingScanGranted=true) → the "Allow recording
// access" callout must NOT show, even though all-files access is still off (MediaStore is enough).
const _recordingGranted = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: true,
  mediaAudioGranted: true,
  manageStorageRequired: true,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Pixel',
  batteryLevelPercent: 80,
  mediaReadGranted: true,
  recordingScanGranted: true,
);

// A recording folder has been picked → the card must show the active folder and a "Change folder"
// control (not a blank "Choose recording folder").
const _folderSelected = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: true,
  mediaAudioGranted: true,
  manageStorageRequired: true,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Pixel',
  batteryLevelPercent: 80,
  mediaReadGranted: true,
  recordingScanGranted: true,
  recordingFolderUri: 'content://tree/primary%3ARecordings%2FCall',
  recordingFolderLabel: 'Recordings/Call',
);

// Android flagged the app for unused-app permission auto-revoke (21-Aug-2026 audit) —
// the grid card turns Recommended and the consolidated action row gains the exemption button.
const _autoRevokeAtRisk = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: true,
  mediaAudioGranted: true,
  manageStorageRequired: true,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Pixel',
  batteryLevelPercent: 80,
  mediaReadGranted: true,
  recordingScanGranted: true,
  autoRevokeAtRisk: true,
);

// The phone's recorder folder is invisible to MediaStore and no SAF folder is picked —
// the error-tinted "Recording folder needed" blocker banner must show (21-Aug-2026 audit).
const _folderRequired = CallLogPermissionStatus(
  supported: true,
  readCallLogGranted: true,
  phoneStateGranted: true,
  mediaAudioRequired: true,
  mediaAudioGranted: true,
  manageStorageRequired: true,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: true,
  oemAutostartRequired: false,
  manufacturer: 'Xiaomi',
  batteryLevelPercent: 80,
  mediaReadGranted: true,
  recordingScanGranted: true,
  recordingFolderRequired: true,
);

const _notAndroid = CallLogPermissionStatus(
  supported: false,
  readCallLogGranted: false,
  phoneStateGranted: false,
  mediaAudioRequired: false,
  mediaAudioGranted: false,
  manageStorageRequired: false,
  manageStorageGranted: false,
  batteryOptimizationRequired: false,
  batteryOptimizationIgnored: false,
  oemAutostartRequired: false,
  manufacturer: '',
);

Widget _host(Widget child) {
  return ChangeNotifierProvider<LoadingController>(
    create: (_) => LoadingController(),
    child: MaterialApp(
      theme: buildLightTheme(),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  testWidgets(
    'self-fetches status and renders the grid + recording-folder card',
    (tester) async {
      await tester.pumpWidget(
        _host(DeviceSyncSetup(service: _FakeBridge(_xiaomiGranted))),
      );
      await tester.pump(); // permissionStatus() resolves
      await tester.pump(const Duration(milliseconds: 20));

      // The per-permission setup grid.
      expect(find.text('Call-log access'), findsOneWidget);
      expect(find.text('Phone state'), findsOneWidget);
      expect(find.text('Recording files'), findsOneWidget);
      expect(find.text('Battery level'), findsOneWidget);
      expect(find.text('OEM Auto-start'), findsOneWidget);
      expect(find.text('Unused-app protection'), findsOneWidget);
      // The verbose OEM guide is gone (Issue 3) — just the folder picker + a short Auto-start hint
      // (Xiaomi needs auto-start, so that button shows).
      expect(find.text('Choose recording folder'), findsOneWidget);
      expect(find.text('OEM guide'), findsNothing);
      expect(
        find.byKey(const ValueKey('call-logs-oem-autostart-button')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a missed Auto-start deep link nudges to App Info, not a false success',
    (tester) async {
      // Xiaomi needs Auto-start, so the button shows; the deep link "fails" to open.
      final bridge = _FakeBridge(_xiaomiGranted)
        ..oemAutostartOpenResult = false;
      await tester.pumpWidget(_host(DeviceSyncSetup(service: bridge)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      await tester.ensureVisible(
        find.byKey(const ValueKey('call-logs-oem-autostart-button')),
      );
      await tester.tap(
        find.byKey(const ValueKey('call-logs-oem-autostart-button')),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(bridge.oemAutostartOpens, 1); // the bridge was actually invoked
      // No false "settings opened" success — the calm toast points at the guaranteed
      // "Open App Info" button rendered beside the Auto-start one.
      expect(
        find.text(
          'Couldn’t open Auto-start here — tap App Info (the ⓘ action below) instead.',
        ),
        findsOneWidget,
      );
      expect(
        find.text('Turn Auto-start ON for Anvatrix, then return here.'),
        findsNothing,
      );

      // Let the toast auto-dismiss (4s timer) and animate out so no timers leak.
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('shows battery as Unknown when the level is unavailable', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(DeviceSyncSetup(service: _FakeBridge(_unknownBattery))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(find.text('Battery level'), findsOneWidget);
    expect(find.text('Unknown'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('renders immediately from a passed-in status (no self-fetch)', (
    tester,
  ) async {
    // status provided → no async fetch; the grid is present on the first frame.
    await tester.pumpWidget(
      _host(const DeviceSyncSetup(status: _xiaomiGranted)),
    );
    await tester.pump();

    expect(find.text('Call-log access'), findsOneWidget);
    expect(find.text('Choose recording folder'), findsOneWidget);
    expect(find.text('OEM guide'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'shows the "Allow recording access" button when recordings are blocked, and invokes the bridge',
    (tester) async {
      // Xiaomi: media-audio granted but all-files off and recordingScanGranted unset → access NOT
      // granted → the grant callout shows. requestPermissions still returns the same blocked status,
      // so the handler falls through to the optional all-files screen.
      final bridge = _FakeBridge(_xiaomiGranted);
      await tester.pumpWidget(_host(DeviceSyncSetup(service: bridge)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      final allow = find.byKey(
        const ValueKey('device-sync-allow-recording-access'),
      );
      expect(allow, findsOneWidget);

      await tester.ensureVisible(allow);
      await tester.tap(allow);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(bridge.permissionRequests, 1);
      // Still blocked after the runtime dialog → the per-app Permissions screen is opened (NOT the
      // heavyweight all-files screen) so the agent can allow audio/files access.
      expect(bridge.appSettingsOpens, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('hides the recording callout once scanning is granted', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const DeviceSyncSetup(status: _recordingGranted)),
    );
    await tester.pump();

    expect(find.text('Recording files'), findsOneWidget);
    // recordingScanGranted=true → no grant callout, no all-files nag.
    expect(
      find.byKey(const ValueKey('device-sync-allow-recording-access')),
      findsNothing,
    );
    // The folder picker stays available as the optional fallback.
    expect(find.text('Choose recording folder'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a selected recording folder is shown with a Change control', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const DeviceSyncSetup(status: _folderSelected)),
    );
    await tester.pump();

    // The active folder is surfaced clearly, and the button invites changing it (not choosing).
    expect(find.text('Selected folder'), findsOneWidget);
    expect(find.text('Recordings/Call'), findsOneWidget);
    expect(find.text('Change folder'), findsOneWidget);
    expect(find.text('Choose recording folder'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'auto-revoke risk turns the card Recommended and the exemption button invokes the bridge',
    (tester) async {
      final bridge = _FakeBridge(_autoRevokeAtRisk);
      await tester.pumpWidget(_host(DeviceSyncSetup(service: bridge)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));

      expect(find.text('Unused-app protection'), findsOneWidget);
      final button = find.byKey(
        const ValueKey('device-sync-auto-revoke-button'),
      );
      expect(button, findsOneWidget);

      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(bridge.autoRevokeOpens, 1);
      // Let the guidance toast auto-dismiss so no timers leak.
      await tester.pump(const Duration(seconds: 4));
      await tester.pump(const Duration(milliseconds: 300));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'an unindexed recorder folder shows the error-tinted folder banner; healthy phones hide it',
    (tester) async {
      await tester.pumpWidget(
        _host(const DeviceSyncSetup(status: _folderRequired)),
      );
      await tester.pump();

      expect(
        find.byKey(const ValueKey('device-sync-recording-folder-banner')),
        findsOneWidget,
      );
      expect(find.text('Recording folder needed'), findsOneWidget);
      expect(find.text('Choose folder'), findsOneWidget);

      // Healthy phone (folder not required) → the banner must not render.
      await tester.pumpWidget(
        _host(const DeviceSyncSetup(status: _recordingGranted)),
      );
      await tester.pump();
      expect(
        find.byKey(const ValueKey('device-sync-recording-folder-banner')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('off-Android shows a graceful note, not the grid', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(DeviceSyncSetup(service: _FakeBridge(_notAndroid))),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(
      find.text('Device sync setup is available only in the Android app.'),
      findsOneWidget,
    );
    expect(find.text('Call-log access'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
