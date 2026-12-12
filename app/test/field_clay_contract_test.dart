import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';

void main() {
  testWidgets(
    'AppTextField keeps one perimeter and only actionable feedback below',
    (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: HrmsClayScope(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: AppTextField(
                  controller: controller,
                  label: 'Branch code *',
                  helper: 'A short unique code',
                  errorText: 'Branch code is required',
                ),
              ),
            ),
          ),
        ),
      );

      final decorator = tester.widget<InputDecorator>(
        find.descendant(
          of: find.byType(AppTextField),
          matching: find.byType(InputDecorator),
        ),
      );
      expect(decorator.decoration.labelText, isNull);
      expect(decorator.decoration.helperText, isNull);
      expect(decorator.decoration.counterText, isNull);
      expect(decorator.decoration.hintText, 'A short unique code');
      expect(decorator.decoration.errorText, 'Branch code is required');

      final surface = tester.widget<AnimatedContainer>(
        find.descendant(
          of: find.byType(AppTextField),
          matching: find.byType(AnimatedContainer),
        ),
      );
      expect((surface.decoration! as BoxDecoration).border, isNull);
      expect(decorator.decoration.enabledBorder, isA<OutlineInputBorder>());
      expect(find.text('Branch code *'), findsOneWidget);
      expect(find.textContaining('/500'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test('audited app inputs use shared controls without floating labels', () {
    const paths = [
      'lib/pages/app/pipeline_page.dart',
      'lib/widgets/lead_stage_move.dart',
      'lib/pages/app/customer_detail_page.dart',
      'lib/pages/app/lead_webhooks_page.dart',
      'lib/pages/app/webhook_subscriptions_page.dart',
      'lib/pages/app/user_detail_page.dart',
      'lib/widgets/dynamic_custom_field.dart',
      'lib/pages/app/custom_reports_page.dart',
      'lib/pages/app/security_settings_page.dart',
      'lib/pages/app/report_schedules_page.dart',
    ];
    final rawTextField = RegExp(
      r'(^|[^A-Za-z])Text(?:Form)?Field\(',
      multiLine: true,
    );

    for (final path in paths) {
      final source = File(path).readAsStringSync();
      expect(rawTextField.hasMatch(source), isFalse, reason: path);
      expect(source.contains('InputDecorator('), isFalse, reason: path);
      expect(source.contains('labelText:'), isFalse, reason: path);
      expect(source.contains('helperText:'), isFalse, reason: path);
      expect(source.contains('maxLength:'), isFalse, reason: path);
    }

    // The stage-reason field lives in the shared lead_stage_move.dart now (27-Aug-2026), so both
    // the Pipeline board and the Lead Inbox row action get the identical bounded input.
    final stageMove = File(
      'lib/widgets/lead_stage_move.dart',
    ).readAsStringSync();
    expect(stageMove, contains('LengthLimitingTextInputFormatter(500)'));
    final schedules = File(paths.last).readAsStringSync();
    expect(schedules, contains('AppSearchField('));
  });

  test('audited authenticated lists use shared Clay surfaces', () {
    const sharedClayHosts = {
      'lib/pages/app/workflow_builder_page.dart': 'HrmsClaySurface(',
      'lib/pages/app/automation_runs_page.dart': 'HrmsClaySurface(',
      // Conversation's approved-template list now lives in the shared compact
      // form-dialog host. The host owns the single Clay surface, so the page
      // must not reintroduce a nested HrmsClaySurface around each list row.
      'lib/pages/app/conversation_page.dart': 'showAppFormDialog<',
    };
    final rawCard = RegExp(r'(^|[^A-Za-z_])Card\(', multiLine: true);

    for (final entry in sharedClayHosts.entries) {
      final path = entry.key;
      final source = File(path).readAsStringSync();
      expect(rawCard.hasMatch(source), isFalse, reason: path);
      expect(source, contains(entry.value), reason: path);
    }
  });

  test(
    'authenticated page copy actions delegate to the shared copy primitive',
    () {
      final appPages = Directory('lib/pages/app')
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.dart'));

      for (final file in appPages) {
        final source = file.readAsStringSync();
        expect(
          source.contains('Clipboard.setData'),
          isFalse,
          reason: file.path,
        );
      }

      final shared = File('lib/widgets/app_copy_field.dart').readAsStringSync();
      expect(shared, contains('Future<void> copyAppValue('));
      expect(shared, contains('class AppCopyIconButton'));
      expect(shared, contains('Clipboard.setData'));
    },
  );
}
