import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/google_sheets_connect_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/auth_api.dart';
import 'package:anvatrix_crm/services/google_sheets_connect_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

/// A GoogleSheetsConnectApi that returns canned state instantly (no network) so the multi-sheet
/// Connect page can be driven in a widget test.
class _FakeGsApi extends GoogleSheetsConnectApi {
  _FakeGsApi(super.client, {required this.connection});

  GsConnection connection;

  @override
  Future<GsConnection> get() async => connection;

  @override
  Future<List<String>> headers({
    required String url,
    required String tab,
    int headerRow = 1,
  }) async => const ['Name', 'Phone', 'Email', 'City', 'Notes'];
}

const _superAdmin = AppUser(
  id: 'u1',
  tenantId: 't1',
  role: 'super_admin',
  name: 'Owner',
  isCrmUser: true,
);

GsConnection _connected({List<GsBinding> bindings = const []}) => GsConnection(
  connected: true,
  status: 'active',
  accountEmail: 'admin@anvatrix.org',
  googleConfigured: true,
  notMigrated: false,
  pollIntervalSeconds: 300,
  outboundAvailable: true,
  bindings: bindings,
);

GsBinding _binding({
  required String id,
  required String tab,
  required String file,
  required String status,
  required bool isDefault,
  required int columns,
  int rows = 0,
}) => GsBinding(
  id: id,
  spreadsheetId: 'sid_$id',
  spreadsheetUrl: 'https://docs.google.com/spreadsheets/d/sid_$id/edit',
  spreadsheetTitle: file,
  isDefault: isDefault,
  columnCount: columns,
  sheetTitle: tab,
  headerRow: 1,
  columnMap: const {'Name': 'name', 'Phone': 'phone'},
  status: status,
  lastRowsRead: rows,
  lastSyncedAt: DateTime.now().subtract(const Duration(minutes: 4)),
);

Widget _host(GsConnection connection) {
  final appState = AppState()..updateCurrentUser(_superAdmin);
  final api = ApiClient(appState);
  final notificationApi = NotificationApi(api);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ApiClient>.value(value: api),
      Provider<AuthApi>.value(value: AuthApi(api)),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notificationApi, appState),
      ),
      Provider<GoogleSheetsConnectApi>(
        create: (_) => _FakeGsApi(api, connection: connection),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: const GoogleSheetsConnectPage(),
    ),
  );
}

Future<void> _pump(WidgetTester tester, GsConnection connection) async {
  await tester.pumpWidget(_host(connection));
  await tester.pump(); // _fetch resolves
  await tester.pump(const Duration(milliseconds: 50));
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('not connected → Connect CTA + status banner (no blank screen)', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pump(
      tester,
      const GsConnection(
        connected: false,
        status: null,
        accountEmail: null,
        googleConfigured: true,
        notMigrated: false,
        pollIntervalSeconds: 300,
        bindings: [],
      ),
    );

    expect(find.text('Connect Google account'), findsOneWidget);
    expect(find.textContaining('Not connected yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'connected with multiple sheets → list of cards, Default chip, status pills',
    (tester) async {
      // A true desktop width (>900) set deterministically so the header keeps its labelled
      // Disconnect / Sync now actions (setSurfaceSize maps to a narrower effective width here).
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 1100);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await _pump(
        tester,
        _connected(
          bindings: [
            _binding(
              id: 'b1',
              tab: 'Sheet1',
              file: 'Leads',
              status: 'active',
              isDefault: true,
              columns: 5,
              rows: 248,
            ),
            _binding(
              id: 'b2',
              tab: 'Sheet2',
              file: 'Walk-ins',
              status: 'paused',
              isDefault: false,
              columns: 3,
              rows: 36,
            ),
          ],
        ),
      );

      // Connection summary
      expect(find.text('Connected'), findsOneWidget);
      expect(find.text('Sync now'), findsWidgets);
      expect(find.textContaining('admin@anvatrix.org'), findsOneWidget);
      expect(
        find.byIcon(Icons.arrow_back_rounded),
        findsNothing,
        reason: 'no back button — the navbar handles navigation',
      );

      // Two sheet cards, two-part "File — Tab" titles
      expect(find.text('Leads — Sheet1'), findsOneWidget);
      expect(find.text('Walk-ins — Sheet2'), findsOneWidget);

      // Default chip + status pills
      expect(find.text('Default'), findsOneWidget);
      expect(find.text('Syncing'), findsOneWidget);
      expect(find.text('Paused'), findsOneWidget);

      // Per-card info chips
      expect(find.text('5 columns mapped'), findsOneWidget);
      expect(find.text('Auto-sync on'), findsOneWidget);
      expect(find.text('Auto-sync off'), findsOneWidget);
      expect(find.text('Opt-in required'), findsWidgets);

      // Add-another-sheet section
      expect(find.text('Add another sheet'), findsOneWidget);

      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('connected → search box filters the connected-sheet list', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pump(
      tester,
      _connected(
        bindings: [
          _binding(
            id: 'b1',
            tab: 'Sheet1',
            file: 'Leads',
            status: 'active',
            isDefault: true,
            columns: 5,
            rows: 248,
          ),
          _binding(
            id: 'b2',
            tab: 'Sheet2',
            file: 'Walk-ins',
            status: 'paused',
            isDefault: false,
            columns: 3,
            rows: 36,
          ),
        ],
      ),
    );

    final searchField = find.byWidgetPredicate(
      (w) =>
          w is TextField && w.decoration?.hintText == 'Search connected sheets',
    );
    expect(
      searchField,
      findsOneWidget,
      reason: 'shared FilterToolbar search must render above the list',
    );

    // Both cards visible before searching.
    expect(find.text('Leads — Sheet1'), findsOneWidget);
    expect(find.text('Walk-ins — Sheet2'), findsOneWidget);

    // Typing narrows the list to the matching sheet only.
    await tester.enterText(searchField, 'walk');
    await tester.pump();
    expect(find.text('Leads — Sheet1'), findsNothing);
    expect(find.text('Walk-ins — Sheet2'), findsOneWidget);

    // A query that matches nothing shows the empty-results hint, not a blank gap.
    await tester.enterText(searchField, 'zzzzz');
    await tester.pump();
    expect(find.text('No sheets match your search'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('connected with no sheets → "Add a sheet" + empty hint', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pump(tester, _connected(bindings: const []));

    expect(find.text('Add a sheet'), findsOneWidget);
    expect(find.text('No sheets connected yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a card opens the per-sheet editor (15-field mapping)', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await _pump(
      tester,
      _connected(
        bindings: [
          _binding(
            id: 'b1',
            tab: 'Sheet1',
            file: 'Leads',
            status: 'active',
            isDefault: true,
            columns: 5,
            rows: 248,
          ),
        ],
      ),
    );

    await tester.tap(find.text('Leads — Sheet1'));
    await tester.pump(); // open dialog
    await tester.pump(); // fake headers resolve
    await tester.pump(const Duration(milliseconds: 50));

    expect(find.text('Map your columns'), findsOneWidget);
    expect(find.text('Auto-sync'), findsOneWidget); // pause control (edit mode)
    expect(find.text('Remove this sheet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile width renders the multi-sheet list without overflow', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 1400);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await _pump(
      tester,
      _connected(
        bindings: [
          _binding(
            id: 'b1',
            tab: 'Sheet1',
            file: 'Leads',
            status: 'active',
            isDefault: true,
            columns: 5,
            rows: 248,
          ),
        ],
      ),
    );

    expect(find.text('Leads — Sheet1'), findsOneWidget);
    // Header actions collapse to icon-only on a phone (Vipin's universal rule); labels become tooltips.
    expect(find.text('Disconnect'), findsNothing);
    expect(find.text('Sync now'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'compact tablet (800px) → header actions are icon-only, no back button',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await _pump(
        tester,
        _connected(
          bindings: [
            _binding(
              id: 'b1',
              tab: 'Sheet1',
              file: 'Leads',
              status: 'active',
              isDefault: true,
              columns: 5,
              rows: 248,
            ),
          ],
        ),
      );

      // 600–900 band: the nav is already mobile, so the header actions must be icons too
      // (this is the regression Vipin reported — labels lingered between 600 and 900).
      expect(find.text('Disconnect'), findsNothing);
      expect(find.text('Sync now'), findsNothing);
      expect(
        find.byIcon(Icons.link_off_rounded),
        findsOneWidget,
        reason: 'Disconnect collapsed to its icon',
      );
      // No back button anywhere — the navbar handles navigation.
      expect(find.byIcon(Icons.arrow_back_rounded), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'short landscape (850×420) → controls scroll, list panel stays, no overflow',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(850, 420);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await _pump(
        tester,
        _connected(
          bindings: [
            _binding(
              id: 'b1',
              tab: 'Sheet1',
              file: 'Leads',
              status: 'active',
              isDefault: true,
              columns: 5,
              rows: 248,
            ),
          ],
        ),
      );

      // The fixed controls cap + scroll instead of overflowing on a very short viewport.
      expect(tester.takeException(), isNull);
      // The connected-sheets list is still present inside its scroll panel.
      expect(find.text('Leads — Sheet1'), findsOneWidget);
    },
  );

  testWidgets(
    'many sheets (60) → windowed list renders the first page without overflow',
    (tester) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(1280, 1400);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      await _pump(
        tester,
        _connected(
          bindings: [
            for (var i = 0; i < 60; i++)
              _binding(
                id: 'b$i',
                tab: 'Sheet$i',
                file: 'File$i',
                status: 'active',
                isDefault: i == 0,
                columns: 3,
              ),
          ],
        ),
      );

      // The infinite-scroll window (50/page) renders the first page; the top card is present and nothing overflows.
      expect(find.text('File0 — Sheet0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
