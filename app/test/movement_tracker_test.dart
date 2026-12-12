import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/movement_tracker.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('anvatrix/movement_tracking');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    debugDefaultTargetPlatformOverride = null;
  });

  test('preflight exposes Android permission/provider readiness', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'preflight');
      return <String, Object?>{
        'ok': true,
        'code': 'ready',
        'precise': true,
        'backgroundLocationGranted': true,
        'notificationGranted': true,
        'providerEnabled': true,
        'batteryOptimizationIgnored': true,
        'backgroundRestricted': false,
        'provider': 'gps',
      };
    });

    final result = await MovementTracker.preflight();

    expect(result.status, MovementTrackingReadinessStatus.ready);
    expect(result.isReady, isTrue);
    expect(result.preciseLocationGranted, isTrue);
    expect(result.backgroundLocationGranted, isTrue);
    expect(result.notificationGranted, isTrue);
    expect(result.providerEnabled, isTrue);
    expect(result.batteryOptimizationIgnored, isTrue);
    expect(result.backgroundRestricted, isFalse);
    expect(result.provider, 'gps');
  });

  test('older ready preflight uses conservative diagnostic defaults', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      return <String, Object?>{
        'ok': true,
        'code': 'ready',
        'precise': true,
        'backgroundLocationGranted': true,
        'provider': 'gps',
      };
    });

    final result = await MovementTracker.preflight();

    expect(result.notificationGranted, isTrue);
    expect(result.providerEnabled, isTrue);
    expect(result.batteryOptimizationIgnored, isFalse);
    expect(result.backgroundRestricted, isFalse);
  });

  test('preflight exposes a denied tracking notification', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      return <String, Object?>{
        'ok': false,
        'code': 'notification_permission_denied',
        'precise': true,
        'message': 'Allow notifications.',
      };
    });

    final result = await MovementTracker.preflight();

    expect(result.status, MovementTrackingReadinessStatus.notificationDenied);
    expect(result.isReady, isFalse);
  });

  test(
    'permission request attests disclosure and keeps background denial degraded',
    () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return <String, Object?>{
          'ok': true,
          'ready': true,
          'degraded': true,
          'code': 'background_location_settings_required',
          'precise': true,
          'backgroundLocationGranted': false,
          'provider': 'gps',
        };
      });

      final result = await MovementTracker.requestPermissions(
        prominentDisclosureAccepted: true,
      );

      expect(received?.method, 'requestPermissions');
      expect(
        (received?.arguments as Map)['prominentDisclosureAccepted'],
        isTrue,
      );
      expect(
        result.status,
        MovementTrackingReadinessStatus.backgroundLocationSettingsRequired,
      );
      expect(result.isReady, isTrue);
      expect(result.degraded, isTrue);
      expect(result.backgroundLocationGranted, isFalse);
    },
  );

  test(
    'preflight maps an older/missing native bridge to an explicit result',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw MissingPluginException(),
      );

      final result = await MovementTracker.preflight();

      expect(result.status, MovementTrackingReadinessStatus.bridgeUnavailable);
      expect(result.isReady, isFalse);
    },
  );

  test('unsupported platform does not call the Android bridge', () async {
    var called = false;
    messenger.setMockMethodCallHandler(channel, (_) async {
      called = true;
      return null;
    });
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;

    final result = await MovementTracker.preflight();

    expect(result.status, MovementTrackingReadinessStatus.unsupportedPlatform);
    expect(called, isFalse);
  });

  test(
    'start passes the authoritative session id and returns typed acceptance',
    () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return <String, Object?>{
          'ok': true,
          'code': 'start_confirmed',
          'sessionId': 'session-42',
        };
      });

      final result = await MovementTracker.start(
        sessionId: 'session-42',
        baseUrl: 'https://api.example.test',
        token: 'movement-token',
        intervalMs: 12000,
        batchMax: 25,
        purpose: 'Client visit',
      );

      expect(result.status, MovementTrackingStartStatus.confirmed);
      expect(result.accepted, isTrue);
      expect(received?.method, 'start');
      final args = received?.arguments as Map<Object?, Object?>;
      expect(args['sessionId'], 'session-42');
      expect(args['intervalMs'], 12000);
      expect(args['batchMax'], 25);
      // token + baseUrl are what let the native collector keep uploading with the
      // app process dead — a regression dropping them would still pass every other
      // assertion while silently killing headless movement upload.
      expect(args['baseUrl'], 'https://api.example.test');
      expect(args['token'], 'movement-token');
      expect(args['purpose'], 'Client visit');
    },
  );

  test(
    'start without a session id fails before invoking native code',
    () async {
      var called = false;
      messenger.setMockMethodCallHandler(channel, (_) async {
        called = true;
        return null;
      });

      final result = await MovementTracker.start(
        baseUrl: 'https://api.example.test',
        token: 'movement-token',
      );

      expect(result.status, MovementTrackingStartStatus.invalidSession);
      expect(result.accepted, isFalse);
      expect(called, isFalse);
    },
  );

  test('start failure codes use the server snake-case wire contract', () {
    const expected = <MovementTrackingStartStatus, String?>{
      MovementTrackingStartStatus.confirmed: null,
      MovementTrackingStartStatus.unsupportedPlatform: 'unsupported_platform',
      MovementTrackingStartStatus.invalidSession: 'invalid_session',
      MovementTrackingStartStatus.notReady: 'not_ready',
      MovementTrackingStartStatus.bridgeUnavailable: 'bridge_unavailable',
      MovementTrackingStartStatus.nativeFailure: 'native_failure',
    };

    for (final entry in expected.entries) {
      final result = MovementTrackingStartResult(status: entry.key);
      expect(result.startFailedWireCode, entry.value, reason: entry.key.name);
    }
  });

  test('native readiness failure is retained on start', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      return <String, Object?>{
        'ok': false,
        'code': 'location_disabled',
        'precise': true,
        'message': 'Turn on device location.',
      };
    });

    final result = await MovementTracker.start(
      sessionId: 'session-42',
      baseUrl: 'https://api.example.test',
      token: 'movement-token',
    );

    expect(result.status, MovementTrackingStartStatus.notReady);
    expect(
      result.readiness?.status,
      MovementTrackingReadinessStatus.locationDisabled,
    );
    expect(result.accepted, isFalse);
  });

  test(
    'collector status accepts the native snake-case health contract',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'status');
        expect((call.arguments as Map)['sessionId'], 'session-42');
        return <String, Object?>{
          'ok': true,
          'code': 'collector_active',
          'session_id': 'session-42',
          'subscribed': true,
          'last_fix_at': 1783758125000,
          'queue_count': 3,
          'battery_optimization_ignored': false,
          'background_restricted': true,
        };
      });

      final result = await MovementTracker.status(sessionId: 'session-42');

      expect(result.status, MovementCollectorStatus.active);
      expect(result.isHealthy, isTrue);
      expect(result.sessionId, 'session-42');
      expect(result.subscribed, isTrue);
      expect(result.queueCount, 3);
      expect(result.lastFixAt, isNotNull);
      expect(result.batteryOptimizationIgnored, isFalse);
      expect(result.backgroundRestricted, isTrue);
      expect(result.canReconnect, isFalse);
    },
  );

  test('inactive native collector is an actionable recovery state', () async {
    messenger.setMockMethodCallHandler(channel, (_) async {
      return <String, Object?>{
        'ok': false,
        'code': 'collector_inactive',
        'session_id': 'session-42',
      };
    });

    final result = await MovementTracker.status(sessionId: 'session-42');
    expect(result.status, MovementCollectorStatus.inactive);
    expect(result.canReconnect, isTrue);
  });

  test('stop is session-scoped and surfaces a native mismatch', () async {
    MethodCall? received;
    messenger.setMockMethodCallHandler(channel, (call) async {
      received = call;
      return <String, Object?>{'ok': false, 'code': 'session_mismatch'};
    });

    final result = await MovementTracker.stop(sessionId: 'session-old');

    expect(result.status, MovementTrackingStopStatus.sessionMismatch);
    expect(result.accepted, isFalse);
    expect(received?.method, 'stop');
    final args = received?.arguments as Map<Object?, Object?>;
    expect(args['sessionId'], 'session-old');
  });

  test('legacy boolean start response fails explicitly', () async {
    messenger.setMockMethodCallHandler(channel, (_) async => true);

    final result = await MovementTracker.start(
      sessionId: 'session-42',
      baseUrl: 'https://api.example.test',
      token: 'movement-token',
    );

    expect(result.status, MovementTrackingStartStatus.bridgeUnavailable);
    expect(result.accepted, isFalse);
  });

  test('logout marker is exact-session and account scoped', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'rememberPendingStop' => true,
        'pendingStop' => <String, Object?>{
          'lookupStatus': 'present',
          'scope': 'tenant-1:user-1',
          'sessionId': 'session-42',
          'requestId': 'request-42',
          'requestedAtMs': 1784198400000,
          'eligibleThroughPointId': 91,
        },
        'clearPendingStop' => true,
        _ => null,
      };
    });

    expect(
      await MovementTracker.rememberPendingStop(
        scope: 'tenant-1:user-1',
        sessionId: 'session-42',
        requestId: 'request-42',
      ),
      isTrue,
    );
    final pending = await MovementTracker.pendingStopLookup('tenant-1:user-1');
    expect(pending.status, MovementPendingStopLookupStatus.present);
    expect(pending.marker?.sessionId, 'session-42');
    expect(pending.marker?.requestId, 'request-42');
    expect(pending.marker?.eligibleThroughPointId, 91);
    expect(
      await MovementTracker.clearPendingStop(
        scope: 'tenant-1:user-1',
        sessionId: 'session-42',
      ),
      isTrue,
    );
    expect(calls.map((call) => call.method), [
      'rememberPendingStop',
      'pendingStop',
      'clearPendingStop',
    ]);
  });

  test('corrupt encrypted logout marker fails closed', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pendingStop');
      return <String, Object?>{
        'lookupStatus': 'corrupt',
        'code': 'pending_stop_corrupt',
      };
    });

    final lookup = await MovementTracker.pendingStopLookup('tenant-1:user-1');

    expect(lookup.status, MovementPendingStopLookupStatus.corrupt);
    expect(lookup.marker, isNull);
    expect(lookup.blocksTracking, isTrue);
    expect(lookup.storageIsUnsafe, isTrue);
  });

  test(
    'pending drain binds the fresh exact-session token without starting',
    () async {
      MethodCall? received;
      messenger.setMockMethodCallHandler(channel, (call) async {
        received = call;
        return <String, Object?>{
          'ok': true,
          'code': 'drain_prepared',
          'sessionId': 'session-42',
        };
      });

      final prepared = await MovementTracker.preparePendingDrain(
        scope: 'tenant-1:user-1',
        sessionId: 'session-42',
        movementToken: 'fresh-purpose-token',
        eligibleThroughPointId: 91,
      );

      expect(prepared.accepted, isTrue);
      expect(received?.method, 'preparePendingDrain');
      expect(received?.arguments, {
        'scope': 'tenant-1:user-1',
        'sessionId': 'session-42',
        'movementToken': 'fresh-purpose-token',
        'eligibleThroughPointId': 91,
      });
    },
  );

  test('pending marker clears only on an exact empty inactive queue', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'pendingDrainStatus');
      expect(call.arguments, {
        'scope': 'tenant-1:user-1',
        'sessionId': 'session-42',
      });
      return <String, Object?>{
        'ok': true,
        'code': 'drained',
        'sessionId': 'session-42',
        'eligibleThroughPointId': 91,
        'remainingPointCount': 0,
        'ineligiblePointCount': 0,
        'active': false,
      };
    });

    final status = await MovementTracker.pendingDrainStatus(
      scope: 'tenant-1:user-1',
      sessionId: 'session-42',
    );

    expect(status.canClearMarker, isTrue);
    expect(status.remainingPointCount, 0);
    expect(status.active, isFalse);
  });

  test('server-expired drain removes only the exact bounded queue', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'expirePendingDrain');
      expect(call.arguments, {
        'scope': 'tenant-1:user-1',
        'sessionId': 'session-42',
        'eligibleThroughPointId': 91,
      });
      return <String, Object?>{
        'ok': true,
        'code': 'drain_expired',
        'sessionId': 'session-42',
        'eligibleThroughPointId': 91,
        'remainingPointCount': 0,
        'active': false,
      };
    });

    final status = await MovementTracker.expirePendingDrain(
      scope: 'tenant-1:user-1',
      sessionId: 'session-42',
      eligibleThroughPointId: 91,
    );

    expect(status.status, MovementPendingDrainHealth.expired);
    expect(status.canClearMarker, isTrue);
  });

  test('logout waits for the exact collector to detach', () async {
    var statusReads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'status') return null;
      statusReads++;
      return <String, Object?>{
        'code': statusReads == 1
            ? 'collector_recovering'
            : 'collector_inactive',
        'session_id': 'session-42',
        'subscribed': statusReads == 1,
      };
    });

    final stopped = await MovementTracker.waitUntilStopped(
      sessionId: 'session-42',
      timeout: const Duration(milliseconds: 20),
      pollInterval: Duration.zero,
    );

    expect(stopped, isTrue);
    expect(statusReads, 2);
  });

  test('a paused exact queue is detached when it is unsubscribed', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'status');
      return <String, Object?>{
        'code': 'collector_paused',
        'session_id': 'session-42',
        'subscribed': false,
        'pause_reason': 'invalid_acknowledgement',
      };
    });

    final stopped = await MovementTracker.waitUntilStopped(
      sessionId: 'session-42',
      timeout: const Duration(milliseconds: 20),
      pollInterval: Duration.zero,
    );

    expect(stopped, isTrue);
  });
}
