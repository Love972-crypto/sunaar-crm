import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_paged_picker.dart';
import 'package:anvatrix_crm/widgets/employee_assets_panel.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeUserApi extends UserApi {
  _FakeUserApi() : super(_DummyClient());

  final calls = <({String search, int page, int limit, bool active})>[];

  @override
  Future<UserPage> list({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    String? empCode,
    String? name,
    String? email,
    String? mobile,
    String? status,
    bool? active,
    bool excludeOwner = false,
    bool unassigned = false,
    String? payrollGroupId,
    int page = 1,
    int limit = 200,
    dynamic cancelToken,
  }) async {
    calls.add((
      search: search ?? '',
      page: page,
      limit: limit,
      active: active ?? false,
    ));
    return const UserPage(
      items: [
        ManagedUser(
          id: 'employee-1',
          name: 'Aarav Sharma',
          empCode: 'EMP-1042',
          branchName: 'Head Office',
        ),
      ],
      page: 1,
      limit: 50,
      total: 1,
    );
  }
}

class _FakeAssetApi extends AssetApi {
  _FakeAssetApi() : super(_DummyClient());

  final assetCalls =
      <({String search, bool availableOnly, int page, int limit})>[];
  final assignmentCalls = <({String? employeeId, int page, int limit})>[];
  final recoveryCalls = <({String? employeeId, int page, int limit})>[];
  int schemaCalls = 0;

  static const schema = AssetSchemaVersion(
    id: 'schema-laptop-v1',
    assetTypeId: 'type-laptop',
    revision: 1,
    status: 'published',
  );

  static final availableAsset = AssetRecord(
    id: 'asset-laptop-1',
    assetCode: 'LAP-001',
    assetTypeId: 'type-laptop',
    assetTypeName: 'Laptop',
    trackingMode: AssetTrackingMode.serialized,
    branchName: 'Head Office',
    schemaVersionId: schema.id,
    operationalStatus: 'available',
    revision: 2,
    onHandQuantity: 1,
    availableQuantity: 1,
  );

  @override
  Future<AssetPage<AssetRecord>> listAssets({
    String? search,
    String? assetTypeId,
    String? branchId,
    String? trackingMode,
    String? status,
    String? updatedFrom,
    String? updatedTo,
    String? sort,
    String? direction,
    String? sortFieldId,
    String? sortDirection,
    Map<String, Object?> fieldFilters = const {},
    bool availableOnly = false,
    int page = 1,
    int limit = 50,
    dynamic cancelToken,
  }) async {
    assetCalls.add((
      search: search ?? '',
      availableOnly: availableOnly,
      page: page,
      limit: limit,
    ));
    return AssetPage(
      data: availableOnly ? [availableAsset] : const [],
      page: page,
      limit: limit,
      total: availableOnly ? 1 : 0,
    );
  }

  @override
  Future<AssetSchemaVersion> getTypeSchema(
    String id, {
    String mode = 'published',
  }) async {
    schemaCalls++;
    return schema;
  }

  @override
  Future<AssetPage<AssetAssignment>> listAssignments({
    String? search,
    String? status,
    String? assetTypeId,
    String? branchId,
    String? issueFrom,
    String? issueTo,
    String? employeeId,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async {
    assignmentCalls.add((employeeId: employeeId, page: page, limit: limit));
    return AssetPage(
      data: const [
        AssetAssignment(
          id: 'assignment-1',
          assetId: 'asset-laptop-1',
          assetCode: 'LAP-001',
          assetTypeId: 'type-laptop',
          assetTypeName: 'Laptop',
          employeeId: 'employee-1',
          employeeName: 'Aarav Sharma',
          status: 'active',
          acknowledgementState: 'acknowledged',
        ),
      ],
      page: page,
      limit: limit,
      total: 1,
    );
  }

  @override
  Future<AssetPage<AssetRecovery>> listRecoveries({
    String? employeeId,
    String? status,
    bool ownOnly = false,
    int page = 1,
    int limit = 50,
  }) async {
    recoveryCalls.add((employeeId: employeeId, page: page, limit: limit));
    return AssetPage(
      data: const [
        AssetRecovery(
          id: 'recovery-1',
          employeeId: 'employee-1',
          assetCode: 'LAP-001',
          status: 'proposed',
        ),
      ],
      page: page,
      limit: limit,
      total: 1,
    );
  }
}

Widget _wrap(
  Widget child, {
  AssetApi? assetApi,
  UserApi? userApi,
  Size size = const Size(1024, 768),
}) {
  final providers = <SingleChildWidget>[
    if (assetApi != null) Provider<AssetApi>.value(value: assetApi),
    if (userApi != null) Provider<UserApi>.value(value: userApi),
  ];
  final app = MaterialApp(
    theme: buildLightTheme(),
    home: Scaffold(body: child),
  );
  return MediaQuery(
    data: MediaQueryData(size: size),
    child: providers.isEmpty
        ? app
        : MultiProvider(providers: providers, child: app),
  );
}

void main() {
  testWidgets('paged picker cancels a superseded server search', (
    tester,
  ) async {
    final first = Completer<PagedResult<String>>();
    CancelToken? firstToken;
    final calls = <String>[];

    await tester.pumpWidget(
      _wrap(
        AppPagedPicker<String>(
          title: 'Choose record',
          searchLabel: 'Search records',
          searchHint: 'Search',
          debugId: 'picker-under-test',
          fetch: (search, page, limit, cancelToken) {
            calls.add(search);
            if (calls.length == 1) {
              firstToken = cancelToken;
              return first.future;
            }
            return Future.value(const PagedResult(['Laptop'], 1));
          },
          itemKey: (item) => item,
          titleFor: (item) => item,
        ),
      ),
    );
    await tester.pump();

    expect(
      find.byKey(const ValueKey('picker-under-test-close')),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('picker-under-test-search')),
      'lap',
    );
    await tester.pump(const Duration(milliseconds: 360));
    await tester.pump();

    expect(firstToken?.isCancelled, isTrue);
    expect(calls, ['', 'lap']);
    expect(find.text('Laptop'), findsOneWidget);
    first.complete(const PagedResult([], 0));
  });

  testWidgets('batch issue loads available assets only after the user asks', (
    tester,
  ) async {
    final api = _FakeAssetApi();
    await tester.pumpWidget(
      _wrap(
        const BatchAssetIssueSheet(
          employeeId: 'employee-1',
          employeeName: 'Aarav Sharma',
        ),
        assetApi: api,
      ),
    );
    await tester.pumpAndSettle();

    expect(api.assetCalls, isEmpty);
    await tester.tap(find.text('Add available asset'));
    await tester.pumpAndSettle();

    expect(api.assetCalls, hasLength(1));
    expect(api.assetCalls.single.availableOnly, isTrue);
    expect(api.assetCalls.single.limit, 50);
    await tester.tap(find.text('LAP-001'));
    await tester.pumpAndSettle();

    expect(api.schemaCalls, 1);
    expect(find.text('1. LAP-001'), findsOneWidget);
  });

  testWidgets('Employee 360 pages assignments and recoveries independently', (
    tester,
  ) async {
    final api = _FakeAssetApi();
    await tester.pumpWidget(
      _wrap(
        const EmployeeAssetsPanel(
          employeeId: 'employee-1',
          employeeName: 'Aarav Sharma',
          readOnly: true,
        ),
        assetApi: api,
      ),
    );
    await tester.pumpAndSettle();

    expect(api.assignmentCalls, hasLength(1));
    expect(api.assignmentCalls.single.employeeId, 'employee-1');
    expect(api.assignmentCalls.single.limit, 50);
    expect(api.recoveryCalls, isEmpty);
    expect(find.text('LAP-001'), findsWidgets);

    await tester.tap(find.text('Recoveries'));
    await tester.pumpAndSettle();

    expect(api.recoveryCalls, hasLength(1));
    expect(api.recoveryCalls.single.employeeId, 'employee-1');
    expect(api.recoveryCalls.single.limit, 50);
    expect(find.text('No asset recoveries'), findsNothing);
  });

  testWidgets('asset issue launcher uses one 50-row employee page', (
    tester,
  ) async {
    final userApi = _FakeUserApi();
    final assetApi = _FakeAssetApi();
    await tester.pumpWidget(
      _wrap(
        Builder(
          builder: (context) => TextButton(
            onPressed: () => unawaited(showAssetIssueLauncher(context)),
            child: const Text('Open issue'),
          ),
        ),
        userApi: userApi,
        assetApi: assetApi,
      ),
    );

    await tester.tap(find.text('Open issue'));
    await tester.pumpAndSettle();

    expect(userApi.calls, hasLength(1));
    expect(userApi.calls.single.active, isTrue);
    expect(userApi.calls.single.page, 1);
    expect(userApi.calls.single.limit, 50);
    expect(
      find.byKey(const ValueKey('asset-employee-picker-close')),
      findsOneWidget,
    );
  });
}
