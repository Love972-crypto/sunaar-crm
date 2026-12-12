import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/stage_event.dart';

/// Regression guard for "Could not load this lead." — the 360° detail parse
/// crashed the moment a lead had ANY stage history, because `duration_ms` is a
/// Postgres BIGINT and node-pg serialises BIGINT as a STRING, but the old
/// `j['duration_ms'] as num?` cast throws a CastError on a String. (Backend tests
/// passed because they assert the JSON response, not the Flutter parse.)
void main() {
  group('StageEvent.fromJson', () {
    test('parses duration_ms when the API sends it as a STRING (BIGINT)', () {
      late StageEvent e;
      expect(
        () {
          e = StageEvent.fromJson({
            'reason': 'Customer asked to pause; re-qualifying',
            'duration_ms': '86400000', // node-pg sends BIGINT as a String
            'changed_at': '2026-05-31T06:00:00.000Z',
          });
        },
        returnsNormally,
        reason: 'a String duration_ms must not crash the detail parse',
      );
      expect(e.durationMs, 86400000);
      expect(e.reason, 'Customer asked to pause; re-qualifying');
      expect(e.changedAt, isNotNull);
    });

    test('also accepts a numeric duration_ms and tolerates null / garbage', () {
      expect(StageEvent.fromJson({'duration_ms': 1234}).durationMs, 1234);
      expect(StageEvent.fromJson({'duration_ms': null}).durationMs, isNull);
      expect(StageEvent.fromJson(<String, dynamic>{}).durationMs, isNull);
      expect(
        StageEvent.fromJson({'duration_ms': 'not-a-number'}).durationMs,
        isNull,
      );
    });
  });
}
