import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/services/attendance_api.dart';

void main() {
  test('freshIdempotencyKey is safe on web compilers', () {
    final key = AttendanceApi.freshIdempotencyKey(
      'pin',
      random: Random(7),
      now: DateTime.fromMicrosecondsSinceEpoch(123456789),
    );

    expect(key, startsWith('pin-123456789-'));
    expect(key.split('-').last, isNotEmpty);
  });

  test('queueLabelFor maps every real punch prefix (no dead branch)', () {
    // Regression: the old inline `prefix == 'in' ? 'Punch in' : 'Punch out'`
    // never matched (callers pass 'pin'/'pout'/'brk'/'end'), so EVERY queued
    // offline action showed "Punch out".
    expect(AttendanceApi.queueLabelFor('pin'), 'Punch in');
    expect(AttendanceApi.queueLabelFor('pout'), 'Punch out');
    expect(AttendanceApi.queueLabelFor('brk'), 'Break');
    expect(AttendanceApi.queueLabelFor('end'), 'End day');
    expect(AttendanceApi.queueLabelFor('anything-else'), 'Attendance');
  });
}
