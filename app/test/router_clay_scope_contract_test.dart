import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('authenticated route builders delegate Clay ownership to AppShell', () {
    final source = File('lib/core/router.dart').readAsStringSync();

    expect(source, isNot(contains("import 'hrms_clay.dart';")));
    expect(RegExp(r'\bHrmsClayScope\s*\(').hasMatch(source), isFalse);
  });
}
