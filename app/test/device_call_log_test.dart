import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/device_call_log.dart';

void main() {
  test('parses normalized call-log entries from the native bridge', () {
    final call = DeviceCallLog.fromJson({
      'number': ' +919811122233 ',
      'cachedName': ' Rina Buyer ',
      'type': 'outgoing',
      'durationSeconds': 75,
      'dateMs': 1700000000000,
      'recording': {
        'path':
            '/storage/emulated/0/Recordings/Call/call_20231114_221320_9811122233.m4a',
        'fileName': 'call_20231114_221320_9811122233.m4a',
        'sourceRoot': '/storage/emulated/0/Recordings/Call',
        'timestampMs': 1700000000000,
        'counterpartNumber': '+919811122233',
        'durationMs': 76000,
        'sizeBytes': 481920,
        'mimeType': 'audio/mp4',
        'matchedDeltaMs': 1000,
      },
    });

    expect(call.number, '+919811122233');
    expect(call.cachedName, 'Rina Buyer');
    expect(call.type, DeviceCallType.outgoing);
    expect(call.durationSeconds, 75);
    expect(call.date.millisecondsSinceEpoch, 1700000000000);
    expect(call.displayName, 'Rina Buyer');
    expect(call.typeLabel, 'Outgoing');
    expect(call.apiType, 'outgoing');
    expect(call.recording, isNotNull);
    expect(call.recording!.fileName, contains('9811122233'));
    expect(call.recording!.mimeType, 'audio/mp4');
    expect(call.recording!.matchedDeltaMs, 1000);
    expect(call.deviceCallId, matches(RegExp(r'^dc_[0-9a-f]{64}$')));
    final sync = call.toSyncJson();
    expect(sync, {
      'device_call_id': call.deviceCallId,
      'number': '+919811122233',
      'type': 'outgoing',
      'duration_seconds': 75,
      'date_ms': 1700000000000,
      'cached_name': 'Rina Buyer',
      'recording': {
        'file_name': 'call_20231114_221320_9811122233.m4a',
        'timestamp_ms': 1700000000000,
        'size_bytes': 481920,
        'mime_type': 'audio/mp4',
        'matched_delta_ms': 1000,
        'duration_ms': 76000,
      },
    });
    expect((sync['recording'] as Map).containsKey('path'), isFalse);
    expect((sync['recording'] as Map).containsKey('sourceRoot'), isFalse);
  });

  test('over-long string fields are clamped to the backend /sync limits', () {
    // The backend syncSchema is .strict() with hard maxes; one over-long value would 400 the
    // whole batch. The client must never send an out-of-spec row.
    final longNumber = 'sip:${'9' * 200}@bridge.example.com'; // > 80
    final longName = 'X' * 500; // > 160
    final call = DeviceCallLog(
      number: longNumber,
      cachedName: longName,
      type: DeviceCallType.outgoing,
      durationSeconds: 30,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      recording: DeviceRecordingMatch(
        path: '/storage/emulated/0/Recordings/Call/long.m4a',
        fileName: '${'a' * 400}.m4a', // > 220
        sourceRoot: '/storage/emulated/0/Recordings/Call',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        counterpartNumber: longNumber,
        durationMs: 30000,
        sizeBytes: 1024,
        mimeType: 'audio/${'x' * 200}', // > 120
        matchedDeltaMs: 0,
      ),
    );

    final sync = call.toSyncJson();
    expect((sync['number'] as String).length, 80);
    expect((sync['cached_name'] as String).length, 160);
    final recording = sync['recording'] as Map;
    expect((recording['file_name'] as String).length, 220);
    expect((recording['mime_type'] as String).length, 120);
    // The dedupe id is hashed from the FULL number, so clamping the sent value must not change it.
    expect(call.deviceCallId, matches(RegExp(r'^dc_[0-9a-f]{64}$')));
  });

  test('a string ending on a surrogate boundary is not split mid-pair', () {
    // 80 ASCII chars then an emoji (surrogate pair) → the clamp at 80 must not leave a lone
    // high surrogate (which would corrupt the UTF-8 body). It backs off one code unit.
    final name =
        '${'a' * 159}😀'; // 159 + 2 code units = 161, clamp at 160 lands on the pair
    final call = DeviceCallLog(
      number: '+919811122233',
      cachedName: name,
      type: DeviceCallType.incoming,
      durationSeconds: 5,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );
    final clamped = call.toSyncJson()['cached_name'] as String;
    expect(clamped.length, 159); // dropped the unpaired high surrogate too
    expect(clamped, 'a' * 159);
  });

  test('required disclosure blocks recordings shorter than 3 seconds', () {
    final call = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.outgoing,
      durationSeconds: 10,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      recording: DeviceRecordingMatch(
        path: '/storage/emulated/0/Recordings/Call/short.m4a',
        fileName: 'short.m4a',
        sourceRoot: '/storage/emulated/0/Recordings/Call',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        counterpartNumber: '+919811122233',
        durationMs: 2400,
        sizeBytes: 2048,
        mimeType: 'audio/mp4',
        matchedDeltaMs: 300,
      ),
    );

    final sync = call.toSyncJson(recordingDisclosureRequired: true);

    expect(sync['recording'], isNull);
    expect(sync['recording_blocked_reason'], 'disclosure_too_short');
  });

  test('disclosure proof is attached to the recording payload when attested', () {
    final call = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.outgoing,
      durationSeconds: 142,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      recording: DeviceRecordingMatch(
        path: '/storage/emulated/0/Recordings/Call/ok.m4a',
        fileName: 'ok.m4a',
        sourceRoot: '/storage/emulated/0/Recordings/Call',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        counterpartNumber: '+919811122233',
        durationMs: 142000,
        sizeBytes: 512000,
        mimeType: 'audio/mp4',
        matchedDeltaMs: 1200,
      ),
    );
    final proof = CallDisclosureProof(
      preambleVersion: 'p-0123456789abcdef',
      acceptedAt: DateTime.utc(2026, 6, 20, 10, 30),
      language: 'hi',
    );

    final sync = call.toSyncJson(
      recordingDisclosureRequired: true,
      disclosureProof: proof,
    );
    final recording = sync['recording'] as Map;
    expect(recording['disclosure_preamble_version'], 'p-0123456789abcdef');
    expect(recording['disclosure_accepted_at'], '2026-06-20T10:30:00.000Z');
    expect(recording['disclosure_language'], 'hi');

    // No proof → the disclosure keys are absent, so an un-attested recording stays gate-blocked.
    final bare = call.toSyncJson(recordingDisclosureRequired: true);
    final bareRecording = bare['recording'] as Map;
    expect(bareRecording.containsKey('disclosure_preamble_version'), isFalse);
    expect(bareRecording.containsKey('disclosure_accepted_at'), isFalse);
    expect(bareRecording.containsKey('disclosure_language'), isFalse);
  });

  test('CallDisclosureProof round-trips through its local-store JSON', () {
    final proof = CallDisclosureProof(
      preambleVersion: 'p-abc',
      acceptedAt: DateTime.utc(2026, 6, 20, 9, 15),
      language: 'hi',
    );
    final restored = CallDisclosureProof.fromJsonOrNull(proof.toStoreJson());
    expect(restored, isNotNull);
    expect(restored!.preambleVersion, 'p-abc');
    expect(restored.language, 'hi');
    expect(restored.acceptedAt.toUtc(), DateTime.utc(2026, 6, 20, 9, 15));

    // Garbage / partial maps are rejected (no version, unparseable date).
    expect(CallDisclosureProof.fromJsonOrNull({'language': 'en'}), isNull);
    expect(CallDisclosureProof.fromJsonOrNull('not a map'), isNull);
    // Unknown language falls back to English.
    final fallback = CallDisclosureProof.fromJsonOrNull({
      'preamble_version': 'p-x',
      'accepted_at': DateTime.utc(2026).toIso8601String(),
      'language': 'fr',
    });
    expect(fallback!.language, 'en');
  });

  test('device call id changes only when the dedupe inputs change', () {
    final base = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 10,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      cachedName: 'Name A',
    );
    final sameDedupeInputs = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 99,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      cachedName: 'Name B',
    );
    final differentDate = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 10,
      date: DateTime.fromMillisecondsSinceEpoch(1700000001000),
    );

    expect(base.deviceCallId, sameDedupeInputs.deviceCallId);
    expect(base.deviceCallId, isNot(differentDate.deviceCallId));
  });

  test('server-history rows: id override, empty fallback, sync-safety', () {
    final date = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    final serverRow = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 30,
      date: date,
      serverCallId: 'row-uuid',
      serverRecordingStatus: 'active',
      serverDeviceCallId: 'dc_server_stored_hash',
    );
    // The SERVER-stored id is authoritative for merged rows — never re-derived.
    expect(serverRow.deviceCallId, 'dc_server_stored_hash');
    expect(serverRow.isServerHistory, isTrue);
    expect(serverRow.hasServerRecording, isTrue);

    // An empty server id falls back to the derived dc_ hash (defensive).
    final emptyId = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 30,
      date: date,
      serverCallId: 'row-uuid',
      serverDeviceCallId: '',
    );
    expect(emptyId.deviceCallId, matches(RegExp(r'^dc_[0-9a-f]{64}$')));

    // A pending/absent server recording is never presented as playable.
    expect(
      DeviceCallLog(
        number: '+919811122233',
        type: DeviceCallType.incoming,
        durationSeconds: 30,
        date: date,
        serverCallId: 'row-uuid',
        serverRecordingStatus: 'pending',
      ).hasServerRecording,
      isFalse,
    );

    // Server fields are display-only: the sync payload shape is untouched by them.
    final plain = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 30,
      date: date,
    );
    final serverJson = Map.of(serverRow.toSyncJson())
      ..remove('device_call_id');
    final plainJson = Map.of(plain.toSyncJson())..remove('device_call_id');
    expect(serverJson, plainJson);
  });

  test('device call id canonicalizes common Indian phone variants', () {
    final date = DateTime.fromMillisecondsSinceEpoch(1700000000000);
    final variants =
        ['+91 98111 22233', '9811122233', '09811122233', '91-98111-22233'].map(
          (number) => DeviceCallLog(
            number: number,
            type: DeviceCallType.incoming,
            durationSeconds: 10,
            date: date,
          ),
        );

    final ids = variants.map((call) => call.deviceCallId).toSet();
    expect(ids, hasLength(1));
  });

  test('blocked native call stays blocked and never inflates missed', () {
    final call = DeviceCallLog.fromJson({
      'number': '',
      'type': 'blocked',
      'durationSeconds': '0',
      'dateMs': '1700000000000',
    });

    expect(call.type, DeviceCallType.blocked);
    expect(call.apiType, 'blocked');
    expect(call.displayName, '');
    expect(call.durationSeconds, 0);
  });

  test('device call type remains authoritative even when duration is positive', () {
    // Duration must never be used to invent a direction/type.
    final call = DeviceCallLog.fromJson({
      'number': '+919358402382',
      'type': 'missed',
      'durationSeconds': 14,
      'dateMs': 1700000000000,
    });

    expect(call.type, DeviceCallType.missed);
    expect(call.typeLabel, 'Missed');
    expect(call.apiType, 'missed');
    expect(call.toSyncJson()['type'], 'missed');

    // But the dedupe hash stays keyed on the RAW 'missed' type, so it is byte-identical to what an
    // older app build computed for the SAME physical call → no duplicate backend row on re-scan.
    final rawMissedHash = DeviceCallLog(
      number: '+919358402382',
      type: DeviceCallType.missed,
      durationSeconds: 14,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );
    expect(call.deviceCallId, rawMissedHash.deviceCallId);

    // ...and it must differ from an actual incoming call's hash.
    final leakedIncomingHash = DeviceCallLog(
      number: '+919358402382',
      type: DeviceCallType.incoming,
      durationSeconds: 14,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );
    expect(call.deviceCallId, isNot(leakedIncomingHash.deviceCallId));
  });

  test(
    'all extended Android types round-trip exactly with legacy-safe hashes',
    () {
      const names = {
        'rejected': DeviceCallType.rejected,
        'blocked': DeviceCallType.blocked,
        'voicemail': DeviceCallType.voicemail,
        'unknown': DeviceCallType.unknown,
      };
      final legacyMissed = DeviceCallLog(
        number: '+919358402382',
        type: DeviceCallType.missed,
        durationSeconds: 0,
        date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      );

      for (final entry in names.entries) {
        final call = DeviceCallLog.fromJson({
          'number': '+919358402382',
          'type': entry.key,
          'durationSeconds': 0,
          'dateMs': 1700000000000,
        });
        expect(call.type, entry.value);
        expect(call.apiType, entry.key);
        expect(call.toSyncJson()['type'], entry.key);
        expect(
          call.deviceCallId,
          legacyMissed.deviceCallId,
          reason:
              'upgrade must not duplicate a row old builds hashed as missed',
        );
      }
    },
  );

  test(
    'missing native type stays unknown instead of inflating missed calls',
    () {
      final missing = DeviceCallLog.fromJson({
        'number': '+919358402382',
        'durationSeconds': 0,
        'dateMs': 1700000000000,
      });
      final malformed = DeviceCallLog.fromJson({
        'number': '+919358402382',
        'type': 3,
        'durationSeconds': 0,
        'dateMs': 1700000000000,
      });

      for (final call in [missing, malformed]) {
        expect(call.type, DeviceCallType.unknown);
        expect(call.apiType, 'unknown');
        expect(call.toSyncJson()['type'], 'unknown');
      }
    },
  );

  test('non-connected call types never serialize a recording payload', () {
    final call = DeviceCallLog(
      number: '+919358402382',
      type: DeviceCallType.rejected,
      durationSeconds: 0,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
      recording: DeviceRecordingMatch(
        path: '/storage/emulated/0/Recordings/Call/wrong.m4a',
        fileName: 'wrong.m4a',
        sourceRoot: '/storage/emulated/0/Recordings/Call',
        timestamp: DateTime.fromMillisecondsSinceEpoch(1700000000000),
        counterpartNumber: '+919358402382',
        sizeBytes: 1024,
        mimeType: 'audio/mp4',
        matchedDeltaMs: 0,
      ),
    );

    final payload = call.toSyncJson(recordingDisclosureRequired: true);
    expect(payload['type'], 'rejected');
    expect(payload.containsKey('recording'), isFalse);
    expect(payload.containsKey('recording_blocked_reason'), isFalse);
  });

  test('MediaStore content URI survives the native recording bridge', () {
    final call = DeviceCallLog.fromJson({
      'number': '+919358402382',
      'type': 'incoming',
      'durationSeconds': 12,
      'dateMs': 1700000000000,
      'recording': {
        'path': '/storage/emulated/0/Recordings/Call/rec.ogg',
        'contentUri': 'content://media/external/audio/media/42',
        'fileName': 'rec.ogg',
        'sourceRoot': '/storage/emulated/0/Recordings/Call',
        'timestampMs': 1700000000000,
        'counterpartNumber': '+919358402382',
        'sizeBytes': 1024,
        'mimeType': 'audio/ogg',
        'matchedDeltaMs': 0,
      },
    });

    expect(
      call.recording?.contentUri,
      'content://media/external/audio/media/42',
    );
    expect(call.recording?.mimeType, 'audio/ogg');
  });

  test('a genuine missed call (0s) stays missed and hashes as missed', () {
    final call = DeviceCallLog.fromJson({
      'number': '+919358402382',
      'type': 'missed',
      'durationSeconds': 0,
      'dateMs': 1700000000000,
    });

    expect(call.type, DeviceCallType.missed);
    expect(call.apiType, 'missed');
    expect(call.toSyncJson()['type'], 'missed');
    final rawMissed = DeviceCallLog(
      number: '+919358402382',
      type: DeviceCallType.missed,
      durationSeconds: 0,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );
    expect(call.deviceCallId, rawMissed.deviceCallId);
  });

  test(
    'transient SIM fields round-trip but never touch the dedupe id or sync json',
    () {
      final withSim = DeviceCallLog.fromJson({
        'number': '+919811122233',
        'type': 'incoming',
        'durationSeconds': 10,
        'dateMs': 1700000000000,
        'subscriptionId': 2,
        'phoneAccountId': 'acct-2',
        'simSlotIndex': 0,
      });
      expect(withSim.subscriptionId, 2);
      expect(withSim.phoneAccountId, 'acct-2');
      expect(withSim.simSlotIndex, 0);

      // The SAME call without SIM attribution must hash to the SAME dedupe id (SIM is
      // intentionally NOT a hash input — else every historical call would re-key).
      final withoutSim = DeviceCallLog.fromJson({
        'number': '+919811122233',
        'type': 'incoming',
        'durationSeconds': 10,
        'dateMs': 1700000000000,
      });
      expect(withSim.deviceCallId, withoutSim.deviceCallId);

      // A DIFFERENT SIM must not change the dedupe id either.
      final otherSim = DeviceCallLog.fromJson({
        'number': '+919811122233',
        'type': 'incoming',
        'durationSeconds': 10,
        'dateMs': 1700000000000,
        'subscriptionId': 9,
      });
      expect(withSim.deviceCallId, otherSim.deviceCallId);

      // SIM fields never travel to the backend (its /sync schema is .strict()).
      final sync = withSim.toSyncJson();
      expect(sync.containsKey('subscriptionId'), isFalse);
      expect(sync.containsKey('subscription_id'), isFalse);
      expect(sync.containsKey('sim_slot_index'), isFalse);
      expect(sync.containsKey('phone_account_id'), isFalse);
    },
  );

  test('optional hangup timing is omitted unless the native layer supplied it', () {
    final plain = DeviceCallLog(
      number: '+919811122233',
      type: DeviceCallType.incoming,
      durationSeconds: 75,
      date: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    );
    final sync = plain.toSyncJson();
    expect(sync.containsKey('started_at_ms'), isFalse);
    expect(sync.containsKey('ended_at_ms'), isFalse);
    expect(sync.containsKey('timing_source'), isFalse);

    final timed = DeviceCallLog.fromJson({
      'number': '+919811122233',
      'type': 'incoming',
      'durationSeconds': 75,
      'dateMs': 1700000000000,
      'startedAtMs': 1699999940000,
      'endedAtMs': 1700000000000,
      'connectedAtMs': 1699999950000,
      'timingSource': 'phone_state',
    });
    expect(timed.deviceCallId, plain.deviceCallId);
    expect(timed.toSyncJson()['started_at_ms'], 1699999940000);
    expect(timed.toSyncJson()['ended_at_ms'], 1700000000000);
    expect(timed.toSyncJson()['timing_source'], 'phone_state');
    expect(
      timed.displayStartedAt,
      DateTime.fromMillisecondsSinceEpoch(1699999940000),
    );
    expect(plain.displayStartedAt, plain.date);
  });
}
