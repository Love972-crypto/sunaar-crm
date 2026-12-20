import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/home_route.dart';
import 'package:anvatrix_crm/core/router.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/tenant_settings.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/app_shell.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// Owner menu preference — "hide the HR section" (workspace setting
// `hr_hidden_for_owner`). Locks three things:
//   1. it only ever applies to the super_admin, and only when switched on;
//   2. the HR module leaves the owner's menu / landing / routes, while Live
//      Tracking, Assets, Employees and the whole CRM stay;
//   3. with the switch off (the default) nothing changes for anyone.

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

AppState _stateFor({required String role, bool hrHidden = false}) {
  final s = AppState();
  s.setSession(
    user: AppUser(
      id: 'u1',
      tenantId: 't1',
      role: role,
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  s.setOwnerHrHidden(hrHidden);
  return s;
}

Widget _host(AppState state, {required String active}) {
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      home: AppShell(
        activeNav: active,
        child: const Center(child: Text('BODY')),
      ),
    ),
  );
}

Future<void> _openMore(WidgetTester tester, AppState state) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = const Size(390, 844);
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  // active=users → the Organization group + its Employees sub-group auto-open,
  // so the sibling HR sub-groups (Team / Payroll / …) are on screen when shown.
  await tester.pumpWidget(_host(state, active: 'users'));
  await tester.pump();
  await tester.tap(find.text('More'));
  await tester.pumpAndSettle();
}

void main() {
  group('AppState.ownerHrHidden', () {
    test('is off by default and only the owner can hold it', () {
      expect(_stateFor(role: 'super_admin').ownerHrHidden, isFalse);
      expect(
        _stateFor(role: 'super_admin', hrHidden: true).ownerHrHidden,
        isTrue,
      );
      for (final role in ['admin', 'manager', 'user']) {
        expect(
          _stateFor(role: role, hrHidden: true).ownerHrHidden,
          isFalse,
          reason: '$role must never have the HR section hidden',
        );
      }
    });

    test('notifies once on a real change and can be switched back', () {
      final s = _stateFor(role: 'super_admin');
      var notified = 0;
      s.addListener(() => notified++);
      s.setOwnerHrHidden(true);
      s.setOwnerHrHidden(true); // no change → no second notify
      expect(s.ownerHrHidden, isTrue);
      expect(notified, 1);
      s.setOwnerHrHidden(false);
      expect(s.ownerHrHidden, isFalse);
      expect(notified, 2);
    });

    test('does not carry over to a different workspace or role', () {
      final s = _stateFor(role: 'super_admin', hrHidden: true);
      s.setSession(
        user: const AppUser(
          id: 'u2',
          tenantId: 't2',
          role: 'super_admin',
          name: 'Other owner',
        ),
        accessToken: 'tok2',
        refreshToken: 'ref2',
      );
      expect(s.ownerHrHidden, isFalse);
      s.setSession(
        user: const AppUser(
          id: 'u3',
          tenantId: 't1',
          role: 'admin',
          name: 'Admin of the first workspace',
        ),
        accessToken: 'tok3',
        refreshToken: 'ref3',
      );
      expect(s.ownerHrHidden, isFalse);
    });
  });

  group('TenantSettings.hrHiddenForOwner', () {
    test('reads the flag; absent (old backend) means off', () {
      expect(
        TenantSettings.fromJson(const {'name': 'W'}).hrHiddenForOwner,
        isFalse,
      );
      expect(
        TenantSettings.fromJson(const {
          'name': 'W',
          'hr_hidden_for_owner': true,
        }).hrHiddenForOwner,
        isTrue,
      );
    });
  });

  group('homeRouteFor with the HR section hidden', () {
    test('the owner lands on the CRM dashboard instead of Organisation', () {
      expect(
        homeRouteFor(isCrmUser: true, role: 'super_admin', hrHidden: true),
        '/app/dashboard',
      );
      expect(homeRouteFor(isCrmUser: true, role: 'super_admin'), '/app/org');
    });

    test('no other role is affected', () {
      for (final role in ['admin', 'manager', 'user', '']) {
        expect(
          homeRouteFor(isCrmUser: true, role: role, hrHidden: true),
          '/app/attendance',
        );
      }
    });
  });

  group('ownerHrRedirect', () {
    const hrPaths = [
      '/app/org',
      '/app/attendance',
      '/app/attendance/register',
      '/app/attendance/permissions',
      '/app/attendance/corrections/queue',
      '/app/leave/queue',
      '/app/leave/balance-summary',
      '/app/leave-types',
      '/app/holidays',
      '/app/shifts',
      '/app/shifts/new',
      '/app/hr-policy',
      '/app/my-payslips',
      '/app/payroll',
      '/app/payroll/finalized',
      '/app/payroll-groups',
      '/app/loan-advance',
      '/app/arrears',
      '/app/fnf',
      '/app/reports',
      '/app/reports/daily-punch',
      '/app/reports/working-hours',
      '/app/reports/leave-taken',
      '/app/reports/corrections',
      '/app/reports/overtime',
    ];
    // What the owner asked to KEEP, plus the CRM and its sales reports.
    const keptPaths = [
      '/app',
      '/app/dashboard',
      '/app/pipeline',
      '/app/tasks',
      '/app/leads/abc',
      '/app/movement/live',
      '/app/movement/queue',
      '/app/movement/history',
      '/app/movement/settings',
      '/app/assets',
      '/app/users',
      '/app/users/abc',
      '/app/branches',
      '/app/departments',
      '/app/designations',
      '/app/reports/crm',
      '/app/reports/funnel',
      '/app/reports/source-performance',
      '/app/reports/agent-productivity',
      '/app/settings',
      '/app/billing',
      '/app/integrations',
      // lookalikes must not inherit the HR policy
      '/app/organisation',
      '/app/leaves',
      '/app/payrolls',
    ];

    test('sends the owner to the dashboard from every HR screen', () {
      for (final path in hrPaths) {
        expect(isHrModulePath(path), isTrue, reason: path);
        expect(
          ownerHrRedirect(path: path, role: 'super_admin', hrHidden: true),
          '/app/dashboard',
          reason: path,
        );
      }
    });

    test('keeps Live Tracking, Assets, Employees and the CRM reachable', () {
      for (final path in keptPaths) {
        expect(isHrModulePath(path), isFalse, reason: path);
        expect(
          ownerHrRedirect(path: path, role: 'super_admin', hrHidden: true),
          isNull,
          reason: path,
        );
      }
    });

    test('does nothing when the switch is off, or for any other role', () {
      for (final path in hrPaths) {
        expect(
          ownerHrRedirect(path: path, role: 'super_admin', hrHidden: false),
          isNull,
          reason: path,
        );
        for (final role in ['admin', 'manager', 'user']) {
          expect(
            ownerHrRedirect(path: path, role: role, hrHidden: true),
            isNull,
            reason: '$role $path',
          );
        }
      }
    });
  });

  group('navigation', () {
    testWidgets('owner with the switch OFF still sees every HR sub-group', (
      tester,
    ) async {
      await _openMore(tester, _stateFor(role: 'super_admin'));

      expect(find.text('Organization'), findsOneWidget);
      expect(find.text('Team'), findsOneWidget);
      expect(find.text('Payroll'), findsOneWidget);
      expect(find.text('HR Config'), findsOneWidget);
      expect(find.text('HR Reports'), findsOneWidget);
      expect(find.text('Employees'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'owner with the switch ON loses the HR sub-groups and keeps the rest',
      (tester) async {
        await _openMore(tester, _stateFor(role: 'super_admin', hrHidden: true));

        // Hidden: the HR module.
        expect(find.text('Team'), findsNothing);
        expect(find.text('Payroll'), findsNothing);
        expect(find.text('HR Config'), findsNothing);
        expect(find.text('HR Reports'), findsNothing);
        expect(find.text('Overview'), findsNothing);
        // Kept: people directory + Assets, Live Tracking, the CRM, Settings.
        // Employees is now the Organization group's ONLY entry, so the nav's
        // existing single-item rule promotes it to a top-level tile (no
        // redundant "Organization" header above it).
        expect(find.text('Organization'), findsNothing);
        expect(find.text('Employees'), findsOneWidget);
        expect(find.text('Users'), findsWidgets);
        expect(find.text('Branches'), findsWidgets);
        expect(find.text('Assets'), findsWidgets);
        expect(find.text('Departments'), findsWidgets);
        expect(find.text('Designations'), findsWidgets);
        expect(find.text('Live Tracking'), findsOneWidget);
        expect(find.text('CRM'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('an admin keeps the HR sub-groups whatever the owner chose', (
      tester,
    ) async {
      await _openMore(tester, _stateFor(role: 'admin', hrHidden: true));

      expect(find.text('Team'), findsOneWidget);
      expect(find.text('Payroll'), findsOneWidget);
      expect(find.text('HR Config'), findsOneWidget);
      expect(find.text('HR Reports'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('owner bottom bar leads with CRM work when HR is hidden', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1.0;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      await tester.pumpWidget(
        _host(
          _stateFor(role: 'super_admin', hrHidden: true),
          active: 'dashboard',
        ),
      );
      await tester.pump();

      final bar = find.byType(NavigationBar);
      expect(bar, findsOneWidget);
      expect(
        find.descendant(of: bar, matching: find.text('Leads')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: bar, matching: find.text('Muster')),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    });
  });
}
