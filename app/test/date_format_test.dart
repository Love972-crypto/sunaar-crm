import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/date_format.dart';

String _expectedTime(DateTime value) {
  final local = value.toLocal();
  final isPm = local.hour >= 12;
  final h12 = local.hour % 12 == 0 ? 12 : local.hour % 12;
  final mm = local.minute.toString().padLeft(2, '0');
  return '${h12.toString().padLeft(2, '0')}:$mm ${isPm ? 'PM' : 'AM'}';
}

void main() {
  test('formatTime converts DateTime UTC values to the local display zone', () {
    final utcPunchIn = DateTime.utc(2026, 6, 29, 4, 47);

    expect(formatTime(utcPunchIn), _expectedTime(utcPunchIn));
    expect(formatTime(utcPunchIn), formatTime(utcPunchIn.toIso8601String()));
  });

  test('formatDurationHms always renders elapsed seconds as HH:mm:ss', () {
    expect(formatDurationHms(-1), '00:00:00');
    expect(formatDurationHms(0), '00:00:00');
    expect(formatDurationHms(13), '00:00:13');
    expect(formatDurationHms(43), '00:00:43');
    expect(formatDurationHms(65), '00:01:05');
    expect(formatDurationHms(3661), '01:01:01');
    expect(formatDurationHms(360061), '100:01:01');
  });
}
