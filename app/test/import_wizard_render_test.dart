import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/import_preview.dart';
import 'package:anvatrix_crm/models/import_run.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/import_wizard_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/import_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

/// An ImportApi that returns a canned preview instantly (no network) so steps 3–4
/// can be driven in a widget test without hitting the backend.
class _FakeImportApi extends ImportApi {
  _FakeImportApi(super.client);

  @override
  Future<ImportPreview> preview(String id, {bool consentMode = false}) async =>
      const ImportPreview(
        headers: ['Name', 'Mobile', 'DOB'],
        sampleRows: [
          ['Ravi', '9876543210', '03/04/1990'],
        ],
        totalSample: 1,
        suggestedMapping: {'Name': 'name', 'Mobile': 'phone', 'DOB': 'dob'},
        dateColumns: [
          ImportDateColumn(
            header: 'DOB',
            index: 2,
            format: 'ambiguous',
            sample: '03/04/1990',
          ),
        ],
        fieldTargets: [
          ImportFieldTarget(field: 'name', label: 'Name', required: true),
          ImportFieldTarget(field: 'phone', label: 'Phone'),
          ImportFieldTarget(field: 'dob', label: 'Date of birth', isDate: true),
        ],
      );

  @override
  Future<void> saveMapping(
    String id, {
    required Map<String, String> mapping,
    Map<String, String>? dateFormats,
  }) async {}

  @override
  Future<ImportValidation> validate(String id) async => ImportValidation(
    total: 3,
    valid: 3,
    errored: 0,
    errors: const [],
    preview: [
      <String, dynamic>{'name': 'Aarzoo', 'phone': '9988988852'},
    ],
  );

  @override
  Future<ImportResult> runImport(String id) async =>
      const ImportResult(imported: 2, updated: 1, errored: 0);
}

Widget _wrap(AppState appState, Widget child) {
  final api = ApiClient(appState);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(NotificationApi(api), appState),
      ),
      Provider<ApiClient>.value(value: api),
      Provider<ImportApi>(
        create: (ctx) => _FakeImportApi(ctx.read<ApiClient>()),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );
}

void main() {
  testWidgets(
    'Upload step renders (not blank); primary CTA disabled until a file is picked',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_wrap(AppState(), const ImportWizardPage()));
      await tester.pump();

      expect(find.text('Import leads'), findsOneWidget);
      expect(find.textContaining('Step 1 of 5'), findsOneWidget);
      expect(find.text('Choose a file to import'), findsOneWidget);

      final cta = find.widgetWithText(FilledButton, 'Upload & continue');
      expect(cta, findsOneWidget);
      expect(
        tester.widget<FilledButton>(cta).onPressed,
        isNull,
        reason: 'upload must stay disabled until a file is picked',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'On mobile the primary CTA collapses to an icon-only button (label → tooltip)',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(() {
        tester.view.resetDevicePixelRatio();
        tester.view.resetPhysicalSize();
      });

      await tester.pumpWidget(_wrap(AppState(), const ImportWizardPage()));
      await tester.pump();

      expect(
        find.text('Upload & continue'),
        findsNothing,
        reason: 'primary should be icon-only on mobile',
      );
      expect(find.byTooltip('Upload & continue'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Encoding → Continue loads the preview + renders the column-mapping step',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrap(
          AppState(),
          const ImportWizardPage(
            debugInitialRun: ImportRun(
              id: 'imp1',
              status: 'queued',
              encoding: 'windows-1252',
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pump(); // step → 2, kick _loadPreview
      await tester.pump(); // fake preview resolves
      await tester.pump(
        const Duration(milliseconds: 260),
      ); // settle step-dot animation

      expect(find.textContaining('Step 3 of 5'), findsOneWidget);
      expect(find.text('Map your columns'), findsOneWidget);
      expect(
        find.text('e.g. Ravi'),
        findsOneWidget,
        reason: 'sample value missing',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Columns → Continue advances to the date-format step (ambiguous DOB confirm)',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrap(
          AppState(),
          const ImportWizardPage(
            debugInitialRun: ImportRun(
              id: 'imp1',
              status: 'queued',
              encoding: 'windows-1252',
            ),
          ),
        ),
      );
      await tester.pump();

      // encoding → columns
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));

      // columns → dates (Name is auto-mapped, so Continue is enabled)
      await tester.tap(find.widgetWithText(FilledButton, 'Continue'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 260));

      expect(find.textContaining('Step 4 of 5'), findsOneWidget);
      expect(find.text('Date format'), findsOneWidget);
      // The ambiguous DOB column must prompt day-first vs month-first.
      expect(find.textContaining('Day first'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Dates → Continue validates; Step 5 imports → result summary', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      _wrap(
        AppState(),
        const ImportWizardPage(
          debugInitialRun: ImportRun(
            id: 'imp1',
            status: 'queued',
            encoding: 'windows-1252',
          ),
        ),
      ),
    );
    await tester.pump();

    Future<void> tapContinue(String label) async {
      await tester.tap(find.widgetWithText(FilledButton, label));
      await tester.pump();
      await tester.pump();
      await tester.pump(
        const Duration(milliseconds: 450),
      ); // settle async + animations
    }

    await tapContinue('Continue'); // encoding → columns
    await tapContinue('Continue'); // columns → dates
    await tapContinue('Continue'); // dates → saveMapping → step 5 → validate

    expect(find.textContaining('Step 5 of 5'), findsOneWidget);
    expect(find.text('Review & import'), findsOneWidget);
    final importBtn = find.widgetWithText(FilledButton, 'Import 3 leads');
    expect(
      importBtn,
      findsOneWidget,
      reason: 'import CTA should show the valid count',
    );

    await tester.tap(importBtn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450)); // runImport + result
    await tester.pump();

    expect(find.text('Import complete'), findsOneWidget);
    expect(find.textContaining('2 new leads added'), findsOneWidget);
    expect(find.textContaining('1 existing updated'), findsOneWidget);
    // Handing imported leads to chosen people is admin tier only (20-Dec-2026).
    expect(find.byKey(const ValueKey('import-assign-leads')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'an admin is offered "Give these leads to…" once the import has added leads',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final appState = AppState();
      appState.updateCurrentUser(
        AppUser(
          id: 'admin-1',
          tenantId: 't1',
          name: 'Owner',
          role: 'super_admin',
          isCrmUser: true,
        ),
      );
      await tester.pumpWidget(
        _wrap(
          appState,
          const ImportWizardPage(
            debugInitialRun: ImportRun(
              id: 'imp1',
              status: 'queued',
              encoding: 'windows-1252',
            ),
          ),
        ),
      );
      await tester.pump();

      Future<void> tapFilled(String label) async {
        await tester.tap(find.widgetWithText(FilledButton, label));
        await tester.pump();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 450));
      }

      await tapFilled('Continue'); // encoding → columns
      await tapFilled('Continue'); // columns → dates
      await tapFilled('Continue'); // dates → step 5
      await tapFilled('Import 3 leads');
      await tester.pump();

      expect(find.text('Import complete'), findsOneWidget);
      expect(find.byKey(const ValueKey('import-assign-leads')), findsOneWidget);
      expect(find.text('Give these leads to…'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
