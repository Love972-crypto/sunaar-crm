import 'package:anvatrix_crm/models/device_call_log.dart';
import 'package:anvatrix_crm/services/call_log_bridge.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('flutter_call_log_bridge');

  test(
    'MediaStore recording is materialized and released through native bridge',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final calls = <MethodCall>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            calls.add(call);
            if (call.method == 'materializeRecording') {
              return '/data/user/0/com.anvatrix/cache/call-recording-uploads/call_1.m4a';
            }
            if (call.method == 'releaseMaterializedRecording') return true;
            return null;
          });

      final recording = DeviceRecordingMatch(
        path: '/storage/emulated/0/Recordings/Call/call_1.m4a',
        fileName: 'call_1.m4a',
        sourceRoot: '/storage/emulated/0/Recordings/Call',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        counterpartNumber: '+919811122233',
        sizeBytes: 4096,
        mimeType: 'audio/mp4',
        matchedDeltaMs: 250,
        durationMs: 30000,
        contentUri: 'content://media/external/audio/media/42',
      );
      const bridge = CallLogBridge();

      final path = await bridge.materializeRecording(recording);
      expect(path, endsWith('call_1.m4a'));
      await bridge.releaseMaterializedRecording(path!);

      expect(calls.map((call) => call.method), [
        'materializeRecording',
        'releaseMaterializedRecording',
      ]);
      expect(calls.first.arguments, {
        'contentUri': 'content://media/external/audio/media/42',
        'fileName': 'call_1.m4a',
        'expectedSizeBytes': 4096,
        'timestampMs': 1700000000000,
      });
    },
  );

  test(
    'SAF selection is returned as a persisted content-tree descriptor',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            expect(call.method, 'chooseRecordingFolder');
            return <String, Object?>{
              'uri': 'content://documents/tree/primary%3ARecordings',
              'label': 'Call recordings',
            };
          });

      final selection = await const CallLogBridge().chooseRecordingFolder();

      expect(selection?.label, 'Call recordings');
      expect(selection?.uri, startsWith('content://'));
    },
  );
}
