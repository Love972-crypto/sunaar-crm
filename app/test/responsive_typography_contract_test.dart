import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/responsive.dart';

void main() {
  testWidgets('responsive text tokens cap at 16 and tables begin at 1024', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    for (final width in const <double>[320, 360, 390, 768, 1023, 1024, 1440]) {
      tester.view.physicalSize = Size(width, 900);
      late double pageTitle;
      late double sectionTitle;
      late double prominentValue;
      late bool useDataTable;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) {
              pageTitle = context.pageTitleSize;
              sectionTitle = context.sectionTitleSize;
              prominentValue = context.prominentValueSize;
              useDataTable = context.useDataTable;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(pageTitle, lessThanOrEqualTo(16), reason: 'page title @ $width');
      expect(
        sectionTitle,
        lessThanOrEqualTo(16),
        reason: 'section title @ $width',
      );
      expect(
        prominentValue,
        lessThanOrEqualTo(16),
        reason: 'prominent value @ $width',
      );
      expect(useDataTable, width >= 1024, reason: 'table mode @ $width');
    }
  });

  test('authenticated source has no authored numeric font size above 16', () {
    final roots = [Directory('lib/pages/app'), Directory('lib/widgets')];
    final numericFontSize = RegExp(r'fontSize:\s*(\d+(?:\.\d+)?)');
    final violations = <String>[];
    var frozenWordmarkExceptions = 0;

    for (final root in roots) {
      for (final entity in root.listSync(recursive: true)) {
        if (entity is! File || !entity.path.endsWith('.dart')) continue;
        final lines = entity.readAsLinesSync();
        for (var index = 0; index < lines.length; index++) {
          final match = numericFontSize.firstMatch(lines[index]);
          if (match == null) continue;
          final value = double.parse(match.group(1)!);
          if (value <= 16) continue;

          final normalized = entity.path.replaceAll('\\', '/');
          if (normalized.endsWith('/pages/app/app_shell.dart')) {
            frozenWordmarkExceptions++;
            continue;
          }
          violations.add('$normalized:${index + 1} (${lines[index].trim()})');
        }
      }
    }

    expect(
      violations,
      isEmpty,
      reason: 'Authenticated body text must use <=16sp responsive tokens.',
    );
    expect(
      frozenWordmarkExceptions,
      1,
      reason: 'Only the frozen AppShell wordmark may exceed the body cap.',
    );
    // The public embed used to hold the ONE authored size above the cap - a
    // hardcoded `fontSize: 18` on its title. `/embed/:token` became the first
    // screen built from the design contract on 28-Aug-2026 (`D-027`), so the
    // title is `AnvType.headingLg` now and the exception is gone. The carve-out
    // was DELETED rather than relaxed to 0: a raw size in that file is now a
    // violation like anywhere else, which is strictly stronger than what this
    // test asserted before.
  });
}
