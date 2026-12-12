import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:anvatrix_crm/core/router.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/audit_log_page.dart';
import 'package:anvatrix_crm/pages/app/import_history_page.dart';
import 'package:anvatrix_crm/state/app_state.dart';

AppState _stateFor({required String role, required bool isCrmUser}) {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'user-1',
      tenantId: 'tenant-1',
      role: role,
      name: 'Router tester',
      isCrmUser: isCrmUser,
    ),
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
  );
  return state;
}

GoRoute _route(GoRouter router, String path) => router.configuration.routes
    .whereType<GoRoute>()
    .singleWhere((route) => route.path == path);

GoRouterState _routerState(GoRouter router, String location) {
  final uri = Uri.parse(location);
  return GoRouterState(
    router.configuration,
    uri: uri,
    matchedLocation: uri.path,
    fullPath: uri.path,
    pathParameters: const {},
    pageKey: ValueKey(location),
  );
}

void main() {
  testWidgets('CRM audit source is accepted only for eligible CRM admins', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: SizedBox(key: ValueKey('context'))),
    );
    final context = tester.element(find.byKey(const ValueKey('context')));

    final crmRouter = createAppRouter(
      _stateFor(role: 'admin', isCrmUser: true),
    );
    addTearDown(crmRouter.dispose);
    final crmPage =
        _route(crmRouter, '/app/settings/audit-log').builder!(
              context,
              _routerState(crmRouter, '/app/settings/audit-log?source=crm'),
            )
            as AuditLogPage;
    expect(crmPage.activeNav, 'crm-settings');

    final hrRouter = createAppRouter(
      _stateFor(role: 'admin', isCrmUser: false),
    );
    addTearDown(hrRouter.dispose);
    final hrPage =
        _route(hrRouter, '/app/settings/audit-log').builder!(
              context,
              _routerState(hrRouter, '/app/settings/audit-log?source=crm'),
            )
            as AuditLogPage;
    expect(hrPage.activeNav, 'audit-log');
  });

  testWidgets(
    'Import history preserves CRM Settings source only for eligible admins',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: SizedBox(key: ValueKey('context'))),
      );
      final context = tester.element(find.byKey(const ValueKey('context')));

      final crmRouter = createAppRouter(
        _stateFor(role: 'admin', isCrmUser: true),
      );
      addTearDown(crmRouter.dispose);
      final sourced =
          _route(crmRouter, '/app/imports').builder!(
                context,
                _routerState(crmRouter, '/app/imports?source=crm-settings'),
              )
              as ImportHistoryPage;
      expect(sourced.source, 'crm-settings');

      final direct =
          _route(crmRouter, '/app/imports').builder!(
                context,
                _routerState(crmRouter, '/app/imports'),
              )
              as ImportHistoryPage;
      expect(direct.source, isNull);

      final hrRouter = createAppRouter(
        _stateFor(role: 'admin', isCrmUser: false),
      );
      addTearDown(hrRouter.dispose);
      final rejectedHrSource =
          _route(hrRouter, '/app/imports').builder!(
                context,
                _routerState(hrRouter, '/app/imports?source=crm-settings'),
              )
              as ImportHistoryPage;
      expect(rejectedHrSource.source, isNull);
    },
  );
}
