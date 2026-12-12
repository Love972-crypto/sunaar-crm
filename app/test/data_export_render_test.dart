import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/data_export_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/dpdp_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/attendance_ui.dart';
import 'package:anvatrix_crm/widgets/empty_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifications extends NotificationsController {
  _FakeNotifications(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _FakeDpdpApi extends DpdpApi {
  _FakeDpdpApi(this.exports) : super(_DummyClient());

  final List<TenantExport> exports;

  @override
  Future<List<TenantExport>> listExports() async => exports;
}

AppState _adminState() {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'admin-1',
      tenantId: 'tenant-1',
      role: 'admin',
      name: 'Admin',
      isCrmUser: true,
    ),
    accessToken: 'token',
    refreshToken: 'refresh',
  );
  return state;
}

Widget _host({required bool dark, List<TenantExport>? exports}) {
  final state = _adminState();
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotifications(notificationApi, state);
  addTearDown(notifications.dispose);
  final api = _FakeDpdpApi(
    exports ??
        [
          TenantExport(
            id: 'export-1',
            status: 'completed',
            expired: false,
            requestedBy: 'admin-1',
            downloadUrl: 'https://example.test/export.zip',
            sizeBytes: 2 * 1024 * 1024,
            createdAt: DateTime(2026, 7, 17, 10, 30),
          ),
          TenantExport(
            id: 'export-2',
            status: 'completed',
            expired: true,
            requestedBy: 'admin-1',
            sizeBytes: 512,
            createdAt: DateTime(2026, 7, 16, 9),
          ),
        ],
  );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<DpdpApi>.value(value: api),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: const DataExportPage(),
    ),
  );
}

void _size(WidgetTester tester, double width) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 1000);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
  await tester.pump(const Duration(milliseconds: 80));
}

void main() {
  for (final dark in [false, true]) {
    for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
      testWidgets('data exports render without overflow at ${width.toInt()}px '
          'in ${dark ? 'dark' : 'light'} mode', (tester) async {
        _size(tester, width);
        await tester.pumpWidget(_host(dark: dark));
        await _settle(tester);

        expect(find.text('Data exports'), findsOneWidget);
        // History is framed in the titled shared card shell, not a floating
        // heading (23-Jul-2026 addendum).
        expect(
          find.widgetWithText(AttendanceCard, 'Export history'),
          findsOneWidget,
        );
        expect(find.text('Expired'), findsOneWidget);
        expect(find.byTooltip('Back'), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets(
    'empty history keeps the titled card with an embedded empty state',
    (tester) async {
      _size(tester, 1440);
      await tester.pumpWidget(_host(dark: false, exports: const []));
      await _settle(tester);

      // The Export history section never disappears — genuine-empty renders
      // the shared EmptyState INSIDE the titled card (23-Jul-2026 addendum).
      expect(find.text('Export history'), findsOneWidget);
      expect(find.text('No exports yet'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(AttendanceCard),
          matching: find.byType(EmptyState),
        ),
        findsOneWidget,
      );
      expect(find.text('Request export'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty history renders the 320px matrix without overflow', (
    tester,
  ) async {
    _size(tester, 320);
    await tester.pumpWidget(_host(dark: true, exports: const []));
    await _settle(tester);
    expect(find.text('No exports yet'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
