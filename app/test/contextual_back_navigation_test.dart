import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/nav_source.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

class _FakeNotifications extends NotificationsController {
  _FakeNotifications(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

AppUser _user(String role) => AppUser(
  id: 'u-$role',
  tenantId: 't1',
  role: role,
  name: 'Back tester',
  isCrmUser: role == 'admin',
);

GoRouter _router(String initialLocation) => GoRouter(
  initialLocation: initialLocation,
  routes: [
    GoRoute(
      path: '/app/payroll',
      builder: (context, state) => AppShell(
        activeNav: 'payroll',
        title: 'Payroll workspace',
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('PAYROLL ${state.uri.queryParameters['panel'] ?? 'root'}'),
              TextButton(
                onPressed: () => context.push('/app/payroll-groups?source=payroll'),
                child: const Text('Open payroll groups'),
              ),
            ],
          ),
        ),
      ),
    ),
    GoRoute(
      path: '/app/payroll-groups',
      builder: (_, _) => const AppShell(
        activeNav: 'payroll-groups',
        title: 'Payroll groups',
        child: Center(child: Text('PAYROLL GROUPS PAGE')),
      ),
    ),
  ],
);

Widget _host({required AppUser user, required GoRouter router}) {
  final appState = AppState()..updateCurrentUser(user);
  final api = ApiClient(appState);
  final notificationApi = NotificationApi(api);
  final notifications = _FakeNotifications(notificationApi, appState);
  addTearDown(notifications.dispose);

  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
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
    child: MaterialApp.router(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      routerConfig: router,
    ),
  );
}

void _desktop(WidgetTester tester) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1024, 900);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('Back pops to the exact widget source, including its query', (
    tester,
  ) async {
    _desktop(tester);
    final router = _router('/app/payroll?panel=salary');
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('admin'), router: router));
    await tester.pumpAndSettle();

    expect(find.text('PAYROLL salary'), findsOneWidget);
    await tester.tap(find.text('Open payroll groups'));
    await tester.pumpAndSettle();
    expect(find.text('PAYROLL GROUPS PAGE'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);

    // Regression (17-Jul-2026 P1): after a context.push the framework's
    // post-frame report reverts routeInformationProvider to the BASE
    // location, so a shell reading that mirror would silently drop the Back
    // arrow on its next rebuild (rail hover, resize, status refresh, theme
    // toggle). The shell must read the route's own stable uri — Back has to
    // survive an ordinary rebuild.
    tester.view.physicalSize = const Size(1100, 900);
    await tester.pump();
    expect(find.text('PAYROLL GROUPS PAGE'), findsOneWidget);
    expect(
      find.byTooltip('Back'),
      findsOneWidget,
      reason: 'pushed-source Back vanished on a plain shell rebuild',
    );

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('PAYROLL salary'), findsOneWidget);
    expect(
      router.routeInformationProvider.value.uri.toString(),
      '/app/payroll?panel=salary',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('cold source deep link falls back to its validated source hub', (
    tester,
  ) async {
    _desktop(tester);
    final router = _router('/app/payroll-groups?source=payroll');
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('admin'), router: router));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Back'), findsOneWidget);
    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('PAYROLL root'), findsOneWidget);
    expect(router.routeInformationProvider.value.uri.path, '/app/payroll');
    expect(tester.takeException(), isNull);
  });

  testWidgets('forged payroll source does not expose Back to a manager', (
    tester,
  ) async {
    _desktop(tester);
    final router = _router('/app/payroll-groups?source=payroll');
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('manager'), router: router));
    await tester.pumpAndSettle();

    expect(find.text('PAYROLL GROUPS PAGE'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Generalized source validation: ANY nav-destination id the signed-in user
  // can see in the rail is an acceptable `source`, with its route as the
  // exact-hub fallback (hub cards push `?source=<nav-id>`).
  GoRouter hubRouter(String initialLocation) => GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/app/reports',
        builder: (_, _) => const AppShell(
          activeNav: 'reports',
          title: 'HR Reports',
          child: Center(child: Text('REPORTS HUB')),
        ),
      ),
      GoRoute(
        path: '/app/attendance/register',
        builder: (_, _) => const AppShell(
          activeNav: 'attendance-register',
          title: 'Attendance register',
          child: Center(child: Text('REGISTER PAGE')),
        ),
      ),
    ],
  );

  testWidgets('generalized hub source renders Back and falls back to the hub', (
    tester,
  ) async {
    _desktop(tester);
    final router = hubRouter('/app/attendance/register?source=reports');
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('manager'), router: router));
    await tester.pumpAndSettle();

    expect(find.text('REGISTER PAGE'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();

    expect(find.text('REPORTS HUB'), findsOneWidget);
    expect(router.routeInformationProvider.value.uri.path, '/app/reports');
    expect(tester.takeException(), isNull);
  });

  testWidgets('a role-invisible source id never manufactures Back', (
    tester,
  ) async {
    _desktop(tester);
    // 'reports' is manager-tier — a plain employee deep-linking with that
    // source must not get a Back into a hub they cannot open.
    final router = hubRouter('/app/attendance/register?source=reports');
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('user'), router: router));
    await tester.pumpAndSettle();

    expect(find.text('REGISTER PAGE'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  // Regression (17-Jul-2026 P2): the attendance Leave cards push the
  // '/app/leave/history' LEAF directly — the bare '/app/leave' redirect
  // strips queries, which silently killed the source tag. This locks the
  // leaf-push wiring end to end for a plain employee.
  testWidgets('Leave history pushed from attendance keeps Back and pops home', (
    tester,
  ) async {
    _desktop(tester);
    final router = GoRouter(
      initialLocation: '/app/attendance',
      routes: [
        GoRoute(
          path: '/app/attendance',
          builder: (context, state) => AppShell(
            activeNav: 'attendance',
            title: 'Punch In / Out',
            child: Center(
              child: TextButton(
                onPressed: () => context.push(
                  withNavSource('/app/leave/history', 'attendance'),
                ),
                child: const Text('Open leave'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/app/leave/history',
          builder: (_, _) => const AppShell(
            activeNav: 'leave',
            title: 'Leave',
            child: Center(child: Text('LEAVE HISTORY PAGE')),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('user'), router: router));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Open leave'));
    await tester.pumpAndSettle();
    expect(find.text('LEAVE HISTORY PAGE'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);

    // Survives a rebuild (P1 lock on the leaf-push path too).
    tester.view.physicalSize = const Size(1100, 900);
    await tester.pump();
    expect(find.byTooltip('Back'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('Open leave'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Regression (17-Jul-2026): 'wa-usage' is the one route-open-but-nav-
  // conditional source — its nav id renders only under a connected WhatsApp
  // group, but the WA usage page is reachable by every admin from Billing.
  // The shell validates it by the route's own role gate instead of nav
  // visibility, so 'See plans' Back works with WhatsApp NOT connected.
  GoRouter billingRouter(String initialLocation) => GoRouter(
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/app/billing',
        builder: (_, _) => const AppShell(
          activeNav: 'billing',
          title: 'Billing',
          child: Center(child: Text('BILLING PAGE')),
        ),
      ),
      GoRoute(
        path: '/app/billing/wa-usage',
        builder: (_, _) => const AppShell(
          activeNav: 'wa-usage',
          title: 'WhatsApp usage',
          child: Center(child: Text('WA USAGE PAGE')),
        ),
      ),
    ],
  );

  testWidgets('wa-usage source shows Back for an admin without WhatsApp', (
    tester,
  ) async {
    _desktop(tester);
    // No IntegrationStatusController provider = not connected.
    final router = billingRouter('/app/billing?source=wa-usage');
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('admin'), router: router));
    await tester.pumpAndSettle();

    expect(find.text('BILLING PAGE'), findsOneWidget);
    expect(find.byTooltip('Back'), findsOneWidget);

    await tester.tap(find.byTooltip('Back'));
    await tester.pumpAndSettle();
    expect(find.text('WA USAGE PAGE'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('wa-usage source stays invalid for a non-admin', (tester) async {
    _desktop(tester);
    final router = billingRouter('/app/billing?source=wa-usage');
    addTearDown(router.dispose);
    await tester.pumpWidget(_host(user: _user('user'), router: router));
    await tester.pumpAndSettle();

    expect(find.text('BILLING PAGE'), findsOneWidget);
    expect(find.byTooltip('Back'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
