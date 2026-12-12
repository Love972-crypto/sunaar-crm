import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/source_performance_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/source_performance_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

class _FakeSourceApi extends SourcePerformanceApi {
  _FakeSourceApi() : super(_DummyClient());

  @override
  Future<SourcePerfReport> fetch({
    required String from,
    required String to,
  }) async => const SourcePerfReport(
    rows: [
      SourcePerfRow(
        source: 'website',
        leads: 12,
        won: 3,
        conversion: 25,
        wonValue: 150000,
      ),
    ],
    totals: SourcePerfTotals(
      leads: 12,
      won: 3,
      conversion: 25,
      wonValue: 150000,
    ),
    hasDealValues: true,
    from: '2026-04-01',
    to: '2026-06-29',
  );
}

AppState _adminState() {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return state;
}

Widget _host(SourcePerformanceApi api, ThemeMode themeMode) {
  final state = _adminState();
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotifs(notificationApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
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
      themeMode: themeMode,
      home: SourcePerformancePage(api: api),
    ),
  );
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 60));
  }
}

void main() {
  for (final dark in [false, true]) {
    for (final width in [360.0, 900.0, 901.0, 1024.0]) {
      testWidgets(
        'date control owns the ${width < 901 ? 'floating' : 'inline'} slot at ${width.toInt()}px ${dark ? 'dark' : 'light'}',
        (tester) async {
          tester.view.devicePixelRatio = 1;
          tester.view.physicalSize = Size(width, 1200);
          addTearDown(() {
            tester.view.resetPhysicalSize();
            tester.view.resetDevicePixelRatio();
          });

          await tester.pumpWidget(
            _host(_FakeSourceApi(), dark ? ThemeMode.dark : ThemeMode.light),
          );
          await _settle(tester);

          expect(find.byIcon(Icons.date_range_rounded), findsOneWidget);
          expect(
            find.byTooltip('Select date range'),
            width < 901 ? findsOneWidget : findsNothing,
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
