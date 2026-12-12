import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/models/device_call_log.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:anvatrix_crm/services/call_sync_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';

class _MaterializingBridge extends CallLogBridge {
  _MaterializingBridge(this.path);

  final String path;
  int materialized = 0;
  int released = 0;

  @override
  Future<String?> materializeRecording(DeviceRecordingMatch recording) async {
    materialized += 1;
    return path;
  }

  @override
  Future<void> releaseMaterializedRecording(String path) async {
    released += 1;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test(
    'install cutoff is isolated per tenant:user on one shared device',
    () async {
      var scope = 'tenant-a:user-a';
      final api = CallSyncApi(ApiClient(AppState()), () => scope);

      final userACutoff = await api.ensureInstallCutoffMs(hasHistory: false);
      expect(userACutoff, greaterThan(0));

      scope = 'tenant-a:user-b';
      final userBCutoff = await api.ensureInstallCutoffMs(hasHistory: true);
      expect(
        userBCutoff,
        0,
        reason: 'user B must not inherit user A local enrolment state',
      );

      scope = 'tenant-a:user-a';
      expect(await api.loadInstallCutoffMs(), userACutoff);
      scope = 'tenant-a:user-b';
      expect(await api.loadInstallCutoffMs(), 0);
    },
  );

  test('reinstall self-heal: needs both witnesses, clamps to first-call day', () async {
    final api = CallSyncApi(ApiClient(AppState()), () => 'tenant-a:user-a');

    // Reinstall wiped local state → fresh resolution locks cutoff to start-of-today.
    final cutoff = await api.ensureInstallCutoffMs(hasHistory: false);
    expect(cutoff, greaterThan(0));
    final serverFirst = DateTime.fromMillisecondsSinceEpoch(
      cutoff,
    ).subtract(const Duration(days: 40, hours: 5));

    // Server has no history (genuinely new agent) → never heals.
    expect(
      await api.healInstallCutoffMs(
        serverFirstCallAt: null,
        sameDeviceWitness: true,
      ),
      isNull,
    );
    // Server history exists but THIS device holds none of it (existing agent
    // enrolling a DIFFERENT phone) → never heals: the new phone's pre-install
    // personal history stays protected.
    expect(
      await api.healInstallCutoffMs(
        serverFirstCallAt: serverFirst,
        sameDeviceWitness: false,
      ),
      isNull,
    );
    // Server's earliest call is ON/AFTER the cutoff (new agent, day 2+) → no heal.
    expect(
      await api.healInstallCutoffMs(
        serverFirstCallAt: DateTime.fromMillisecondsSinceEpoch(cutoff),
        sameDeviceWitness: true,
      ),
      isNull,
    );
    expect(await api.loadInstallCutoffMs(), cutoff);

    // Both witnesses hold → heal, clamped to start-of-day of the agent's FIRST synced
    // call — never 0, so the original install's consent boundary survives.
    final local = serverFirst.toLocal();
    final expected = DateTime(
      local.year,
      local.month,
      local.day,
    ).millisecondsSinceEpoch;
    expect(
      await api.healInstallCutoffMs(
        serverFirstCallAt: serverFirst,
        sameDeviceWitness: true,
      ),
      expected,
    );
    expect(await api.loadInstallCutoffMs(), expected);

    // Healed state is terminal: the same witness never re-heals or re-locks it.
    expect(
      await api.healInstallCutoffMs(
        serverFirstCallAt: serverFirst,
        sameDeviceWitness: true,
      ),
      isNull,
    );
    expect(await api.ensureInstallCutoffMs(hasHistory: false), expected);
  });

  test(
    'a delayed snapshot write stays in the session that started it',
    () async {
      var scope = 'tenant-a:user-a';
      final api = CallSyncApi(ApiClient(AppState()), () => scope);

      final writeForA = api.recordSuccess(
        CallSyncResult.zero,
        syncedDeviceCallIds: const ['call-a'],
      );
      scope = 'tenant-a:user-b';
      await writeForA;

      expect((await api.loadSnapshot()).syncedDeviceCallIds, isEmpty);
      await api.recordSuccess(
        CallSyncResult.zero,
        syncedDeviceCallIds: const ['call-b'],
      );

      scope = 'tenant-a:user-a';
      expect(
        (await api.loadSnapshot()).syncedDeviceCallIds,
        contains('call-a'),
      );
      expect(
        (await api.loadSnapshot()).syncedDeviceCallIds,
        isNot(contains('call-b')),
      );
      scope = 'tenant-a:user-b';
      expect(
        (await api.loadSnapshot()).syncedDeviceCallIds,
        contains('call-b'),
      );
    },
  );

  test('concurrent snapshot mutations preserve every synced id', () async {
    final api = CallSyncApi(ApiClient(AppState()), () => 'tenant-a:user-a');

    await Future.wait(
      List.generate(
        40,
        (index) => api.recordSuccess(
          CallSyncResult.zero,
          syncedDeviceCallIds: ['call-$index'],
        ),
      ),
    );

    final ids = (await api.loadSnapshot()).syncedDeviceCallIds.toSet();
    expect(ids, hasLength(40));
    for (var index = 0; index < 40; index++) {
      expect(ids, contains('call-$index'));
    }
  });

  test(
    'a freshly modified OEM recording is deferred instead of truncated',
    () async {
      final dir = await Directory.systemTemp.createTemp('anvatrix-call-sync-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}${Platform.pathSeparator}fresh-call.m4a');
      await file.writeAsBytes(List<int>.filled(2048, 7), flush: true);

      final call = DeviceCallLog(
        number: '+919876543210',
        type: DeviceCallType.outgoing,
        durationSeconds: 30,
        date: DateTime.now(),
        recording: DeviceRecordingMatch(
          path: file.path,
          fileName: 'fresh-call.m4a',
          sourceRoot: dir.path,
          timestamp: DateTime.now(),
          counterpartNumber: '+919876543210',
          sizeBytes: 2048,
          mimeType: 'audio/mp4',
          matchedDeltaMs: 100,
          durationMs: 30000,
        ),
      );
      final result = CallSyncResult.fromJson({
        'pending_recordings': [
          {
            'call_id': '11111111-1111-4111-8111-111111111111',
            'device_call_id': call.deviceCallId,
          },
        ],
      });
      final api = CallSyncApi(ApiClient(AppState()), () => 'tenant-a:user-a');

      final summary = await api.uploadPendingRecordings([call], result);

      expect(summary.uploaded, 0);
      expect(summary.failed, 0);
      expect(
        summary.skipped,
        1,
        reason: 'the retry pass should wait until the OEM closes the file',
      );
    },
  );

  test(
    'MediaStore foreground upload uses and releases the native cache snapshot',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'anvatrix-media-store-',
      );
      addTearDown(() => dir.delete(recursive: true));
      final cacheFile = File(
        '${dir.path}${Platform.pathSeparator}materialized-call.m4a',
      );
      await cacheFile.writeAsBytes(List<int>.filled(2048, 9), flush: true);
      final bridge = _MaterializingBridge(cacheFile.path);

      final call = DeviceCallLog(
        number: '+919876543210',
        type: DeviceCallType.outgoing,
        durationSeconds: 30,
        date: DateTime.now(),
        recording: DeviceRecordingMatch(
          // Deliberately unreadable: the test passes only if CallSyncApi uses the bridge result.
          path: '${dir.path}${Platform.pathSeparator}missing-raw-path.m4a',
          fileName: 'call_1.m4a',
          sourceRoot: '/storage/emulated/0/Recordings/Call',
          timestamp: DateTime.now(),
          counterpartNumber: '+919876543210',
          sizeBytes: 2048,
          mimeType: 'audio/mp4',
          matchedDeltaMs: 100,
          durationMs: 30000,
          contentUri: 'content://media/external/audio/media/42',
        ),
      );
      final result = CallSyncResult.fromJson({
        'pending_recordings': [
          {
            'call_id': '11111111-1111-4111-8111-111111111111',
            'device_call_id': call.deviceCallId,
          },
        ],
      });
      final api = CallSyncApi(
        ApiClient(AppState()),
        () => 'tenant-a:user-a',
        null,
        bridge,
      );

      final summary = await api.uploadPendingRecordings([call], result);

      expect(summary, isNotNull);
      expect(
        summary.skipped,
        1,
        reason: 'fresh cache snapshot waits for stability',
      );
      expect(summary.failed, 0);
      expect(bridge.materialized, 1);
      expect(
        bridge.released,
        1,
        reason: 'cache snapshot must be released on every exit',
      );
    },
  );

  test(
    'mobile enrollment stores the rotating credential bundle atomically',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('anvatrix/secure_store');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      MethodCall? secureWrite;
      messenger.setMockMethodCallHandler(channel, (call) async {
        secureWrite = call;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final client = ApiClient(AppState());
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.path, '/v1/mobile/devices/enroll');
            handler.resolve(
              Response<Map<String, Object?>>(
                requestOptions: options,
                statusCode: 201,
                data: {
                  'device_credential': 'device-secret',
                  'credential_expires_at': '2026-10-16T00:00:00.000Z',
                  'purpose_tokens': {'call_sync': 'purpose-token'},
                  'purpose_token_expiry_seconds': {'call_sync': 86400},
                },
              ),
            );
          },
        ),
      );
      final api = CallSyncApi(
        client,
        () => 'tenant-a:user-a',
        () => 'access-token',
      );

      expect(await api.ensureDeviceSyncToken(), isTrue);
      expect(secureWrite?.method, 'writeDeviceEnrollment');
      final args = secureWrite?.arguments as Map<Object?, Object?>;
      expect(args['scope'], 'tenant-a:user-a');
      expect(args['deviceCredential'], 'device-secret');
      expect(args['token'], 'purpose-token');
      expect(args['purposeTokenExpiresAtMs'], isA<int>());
      expect(args['credentialExpiresAtMs'], isA<int>());
      expect((args['deviceInstallId'] as String), isNotEmpty);
    },
  );

  test(
    'movement-only enrollment stores a credential without a call token',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('anvatrix/secure_store');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      MethodCall? secureWrite;
      messenger.setMockMethodCallHandler(channel, (call) async {
        secureWrite = call;
        return true;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final client = ApiClient(AppState());
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            expect(options.path, '/v1/mobile/devices/enroll');
            expect(
              options.data,
              containsPair('capabilities', [
                'movement_collection',
                'movement_upload',
              ]),
            );
            handler.resolve(
              Response<Map<String, Object?>>(
                requestOptions: options,
                statusCode: 201,
                data: {
                  'device_credential': 'movement-device-secret',
                  'credential_expires_at': '2026-10-16T00:00:00.000Z',
                  'purpose_tokens': <String, String>{},
                  'purpose_token_expiry_seconds': {
                    'call_sync': null,
                    'movement_tracking': null,
                  },
                },
              ),
            );
          },
        ),
      );
      final api = CallSyncApi(
        client,
        () => 'tenant-a:user-a',
        () => 'access-token',
      );

      expect(await api.ensureMovementDeviceEnrollment(), isTrue);
      expect(secureWrite?.method, 'writeDeviceEnrollment');
      final args = secureWrite?.arguments as Map<Object?, Object?>;
      expect(args['deviceCredential'], 'movement-device-secret');
      expect(args.containsKey('token'), isFalse);
      expect(args['preserveCallTokenWhenAbsent'], isTrue);
    },
  );

  test(
    'movement-only credential cache does not require a call purpose token',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('anvatrix/secure_store');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var statusReads = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'writeDeviceEnrollment') return true;
        if (call.method == 'getDeviceEnrollmentStatus') {
          statusReads++;
          return <String, Object?>{
            'purposeTokenPresent': false,
            'deviceCredentialPresent': true,
            'credentialExpiresAtMs': DateTime.now()
                .add(const Duration(days: 30))
                .millisecondsSinceEpoch,
            'scopeMatches': true,
            'deviceInstallMatches': true,
          };
        }
        return false;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final client = ApiClient(AppState());
      var enrollRequests = 0;
      client.dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            enrollRequests++;
            handler.resolve(
              Response<Map<String, Object?>>(
                requestOptions: options,
                statusCode: 201,
                data: {
                  'device_credential': 'movement-device-secret',
                  'credential_expires_at': DateTime.now()
                      .add(const Duration(days: 30))
                      .toUtc()
                      .toIso8601String(),
                  'purpose_tokens': <String, String>{},
                },
              ),
            );
          },
        ),
      );
      final api = CallSyncApi(
        client,
        () => 'tenant-a:user-a',
        () => 'access-token',
      );

      expect(await api.ensureMovementDeviceEnrollment(), isTrue);
      expect(await api.ensureMovementDeviceEnrollment(), isTrue);
      expect(enrollRequests, 1);
      expect(statusReads, 1);
    },
  );
}
