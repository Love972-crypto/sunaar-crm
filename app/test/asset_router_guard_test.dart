import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

import 'package:anvatrix_crm/core/router.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/asset_management_page.dart';
import 'package:anvatrix_crm/pages/app/my_assets_page.dart';
import 'package:anvatrix_crm/state/app_state.dart';

AppState _stateFor(String role) {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'user-1',
      tenantId: 'tenant-1',
      role: role,
      name: 'Router Tester',
      isCrmUser: true,
    ),
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
  );
  return state;
}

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

GoRoute _route(GoRouter router, String path) => router.configuration.routes
    .whereType<GoRoute>()
    .singleWhere((route) => route.path == path);

void main() {
  testWidgets('asset route guards enforce own/admin/manager surfaces', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: SizedBox(key: ValueKey('context'))),
    );
    final context = tester.element(find.byKey(const ValueKey('context')));

    final employeeRouter = createAppRouter(_stateFor('user'));
    addTearDown(employeeRouter.dispose);
    expect(
      await employeeRouter.configuration.topRedirect(
        context,
        _routerState(
          employeeRouter,
          '/app/assets?workspace=register&asset=asset-1',
        ),
      ),
      '/app/my-assets',
    );

    final managerRouter = createAppRouter(_stateFor('manager'));
    addTearDown(managerRouter.dispose);
    expect(
      await managerRouter.configuration.topRedirect(
        context,
        _routerState(managerRouter, '/app/assets?workspace=types&type=type-1'),
      ),
      '/app/assets?workspace=register',
    );
    expect(
      await managerRouter.configuration.topRedirect(
        context,
        _routerState(managerRouter, '/app/assets?workspace=requests'),
      ),
      isNull,
    );

    final adminRouter = createAppRouter(_stateFor('admin'));
    addTearDown(adminRouter.dispose);
    expect(
      await adminRouter.configuration.topRedirect(
        context,
        _routerState(adminRouter, '/app/assets?workspace=types&type=type-1'),
      ),
      isNull,
    );

    final ownerRouter = createAppRouter(_stateFor('super_admin'));
    addTearDown(ownerRouter.dispose);
    expect(
      await ownerRouter.configuration.topRedirect(
        context,
        _routerState(ownerRouter, '/app/my-assets'),
      ),
      '/app/org',
    );
  });

  testWidgets('asset route builders preserve query-opened entity IDs', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(home: SizedBox(key: ValueKey('context'))),
    );
    final context = tester.element(find.byKey(const ValueKey('context')));
    final router = createAppRouter(_stateFor('admin'));
    addTearDown(router.dispose);

    final assetState = _routerState(
      router,
      '/app/assets?workspace=requests&asset=asset-1&request=request-1&recovery=recovery-admin-1&type=type-1',
    );
    final assetPage =
        _route(router, '/app/assets').builder!(context, assetState)
            as AssetManagementPage;
    expect(assetPage.workspace, 'requests');
    expect(assetPage.assetId, 'asset-1');
    expect(assetPage.requestId, 'request-1');
    expect(assetPage.recoveryId, 'recovery-admin-1');
    expect(assetPage.typeId, 'type-1');

    final mineState = _routerState(
      router,
      '/app/my-assets?assignment=assignment-1&request=request-2&recovery=recovery-1',
    );
    final myAssetsPage =
        _route(router, '/app/my-assets').builder!(context, mineState)
            as MyAssetsPage;
    expect(myAssetsPage.assignmentId, 'assignment-1');
    expect(myAssetsPage.requestId, 'request-2');
    expect(myAssetsPage.recoveryId, 'recovery-1');
  });
}
