import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/import_preview.dart';
import 'package:anvatrix_crm/models/import_run.dart';
import 'package:anvatrix_crm/pages/app/import_wizard_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/import_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Visual-regression goldens for the import wizard. Text renders as tofu boxes
// (Inter isn't bundled in the test harness) but layout / spacing / the stepper /
// button shapes are faithful — enough to catch overflow, cramped padding, a
// broken stepper, or the wrong (labeled-vs-icon-only) button at a given width.
//
// IMPORTANT: set the size via `tester.view` (NOT setSurfaceSize) — only the view
// updates `MediaQuery.size`, which the responsive AppButton reads to decide
// icon-only-on-mobile. setSurfaceSize shrinks the render surface but leaves
// MediaQuery at its 800x600 default, so a button would render its WIDE variant
// inside a narrow surface and falsely overflow.
void _useView(WidgetTester tester, Size logical) {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = logical;
  addTearDown(() {
    tester.view.resetDevicePixelRatio();
    tester.view.resetPhysicalSize();
  });
}

Widget _wrap(Widget child) {
  final appState = AppState();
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
      Provider<ImportApi>(create: (ctx) => ImportApi(ctx.read<ApiClient>())),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );
}

void main() {
  testWidgets('golden: upload step @ mobile (icon-only primary)', (
    tester,
  ) async {
    _useView(tester, const Size(390, 844));
    await tester.pumpWidget(_wrap(const ImportWizardPage()));
    await tester.pump();
    await expectLater(
      find.byType(ImportWizardPage),
      matchesGoldenFile('goldens/import_wizard_upload_mobile.png'),
    );
  });

  testWidgets('golden: upload step @ desktop (labeled buttons)', (
    tester,
  ) async {
    _useView(tester, const Size(1000, 800));
    await tester.pumpWidget(_wrap(const ImportWizardPage()));
    await tester.pump();
    await expectLater(
      find.byType(ImportWizardPage),
      matchesGoldenFile('goldens/import_wizard_upload_desktop.png'),
    );
  });

  testWidgets('golden: encoding step @ mobile', (tester) async {
    _useView(tester, const Size(390, 844));
    await tester.pumpWidget(
      _wrap(
        const ImportWizardPage(
          debugInitialRun: ImportRun(
            id: 'imp1',
            status: 'queued',
            encoding: 'UTF-8',
          ),
        ),
      ),
    );
    await tester.pump();
    await expectLater(
      find.byType(ImportWizardPage),
      matchesGoldenFile('goldens/import_wizard_encoding_mobile.png'),
    );
  });

  testWidgets('golden: column-mapping step @ mobile (no overflow)', (
    tester,
  ) async {
    _useView(tester, const Size(390, 844));
    await tester.pumpWidget(
      _wrap(const ImportWizardPage(debugInitialPreview: _previewFixture)),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 260));
    await expectLater(
      find.byType(ImportWizardPage),
      matchesGoldenFile('goldens/import_wizard_columns_mobile.png'),
    );
  });
}

// A canned preview (Naam/Mobile/DOB/City) for golden-ing the column step — the
// DOB column is intentionally ambiguous to exercise the date-confirm path too.
const _previewFixture = ImportPreview(
  headers: ['Name', 'Mobile No', 'DOB', 'City'],
  sampleRows: [
    ['Ravi Kumar', '9876543210', '03/04/1990', 'Pune'],
  ],
  totalSample: 1,
  suggestedMapping: {
    'Name': 'name',
    'Mobile No': 'phone',
    'DOB': 'dob',
    'City': 'city',
  },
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
    ImportFieldTarget(field: 'city', label: 'City'),
  ],
);
