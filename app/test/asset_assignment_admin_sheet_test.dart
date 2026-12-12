import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/models/managed_user.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/services/user_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';
import 'package:anvatrix_crm/widgets/asset_assignment_admin_sheet.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeUserApi extends UserApi {
  _FakeUserApi() : super(_DummyClient());

  @override
  Future<List<ManagedUser>> listAll({
    String? branchId,
    String? departmentId,
    String? designationId,
    String? shiftId,
    String? role,
    String? search,
    String? status,
    bool? active,
    bool excludeOwner = false,
    int maxRecords = 5000,
  }) async => const [];
}

class _FakeAssetApi extends AssetApi {
  _FakeAssetApi({required this.assignment, required this.recovery})
    : super(_DummyClient());

  final AssetAssignment assignment;
  final AssetRecovery recovery;
  bool failRecoveryDecision = false;
  int recoveryDecisionCalls = 0;
  String? lastDecision;
  String? lastReason;
  String? lastOverrideReason;
  int? lastExpectedRevision;

  @override
  Future<AssetAssignment> getAssignment(String id) async => assignment;

  @override
  Future<AssetRecovery> getRecovery(String id) async => recovery;

  @override
  Future<AssetRecovery> decideRecovery(
    String id, {
    required int expectedRevision,
    required String decision,
    String? reason,
    String? overrideReason,
    String? idempotencyKey,
  }) async {
    recoveryDecisionCalls += 1;
    lastDecision = decision;
    lastReason = reason;
    lastOverrideReason = overrideReason;
    lastExpectedRevision = expectedRevision;
    if (failRecoveryDecision) {
      final request = RequestOptions(path: '/v1/asset-recoveries/$id/decision');
      throw DioException(
        requestOptions: request,
        response: Response<Object?>(
          requestOptions: request,
          statusCode: 409,
          data: const {'error': 'recovery_revision_conflict'},
        ),
        type: DioExceptionType.badResponse,
      );
    }
    return AssetRecovery(
      id: recovery.id,
      employeeId: recovery.employeeId,
      assignmentId: recovery.assignmentId,
      assetCode: recovery.assetCode,
      status: decision == 'approve' ? 'approved' : 'waived',
      proposedAmount: recovery.proposedAmount,
      outstandingAmount: decision == 'approve'
          ? recovery.proposedAmount
          : '0.00',
      reasonCategory: recovery.reasonCategory,
      employeeResponse: recovery.employeeResponse,
      revision: recovery.revision + 1,
    );
  }
}

const _assignment = AssetAssignment(
  id: 'assignment-1',
  assetId: 'asset-1',
  assetCode: 'LAP-0001',
  assetTypeId: 'type-1',
  assetTypeName: 'Laptop',
  employeeId: 'employee-1',
  employeeName: 'Asha Rao',
  employeeCode: 'EMP-001',
  branchName: 'Mumbai',
  status: 'active',
  acknowledgementState: 'acknowledged',
  revision: 7,
  assetRevision: 11,
);

AssetRecovery _recovery({
  String status = 'proposed',
  String? employeeResponse,
}) => AssetRecovery(
  id: 'recovery-1',
  employeeId: 'employee-1',
  assignmentId: 'assignment-1',
  assetCode: 'LAP-0001',
  status: status,
  proposedAmount: '1250.00',
  outstandingAmount: '1250.00',
  reasonCategory: 'Damaged display',
  employeeResponse: employeeResponse,
  revision: 4,
);

AppState _state(String role) {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'actor-1',
      tenantId: 'tenant-1',
      role: role,
      name: 'Asset Admin',
    ),
    accessToken: 'access-token',
    refreshToken: 'refresh-token',
  );
  return state;
}

Widget _host({
  required String role,
  required _FakeAssetApi api,
  required Widget child,
}) => MultiProvider(
  providers: [
    ChangeNotifierProvider<AppState>.value(value: _state(role)),
    Provider<AssetApi>.value(value: api),
    Provider<UserApi>.value(value: _FakeUserApi()),
  ],
  child: MaterialApp(theme: buildLightTheme(), home: child),
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

void _setLargeViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(900, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

List<dynamic> _selectItems(WidgetTester tester, Key key) {
  final dynamic select = tester.widget(find.byKey(key));
  return List<dynamic>.from(select.items as Iterable);
}

List<String> _selectLabels(WidgetTester tester, Key key) => _selectItems(
  tester,
  key,
).map((dynamic item) => item.label as String).toList();

class _AdminSheetLauncher extends StatefulWidget {
  const _AdminSheetLauncher({required this.open});

  final Future<bool?> Function(BuildContext context) open;

  @override
  State<_AdminSheetLauncher> createState() => _AdminSheetLauncherState();
}

class _AdminSheetLauncherState extends State<_AdminSheetLauncher> {
  int closedCount = 0;

  Future<void> _open() async {
    await widget.open(context);
    if (mounted) setState(() => closedCount += 1);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ElevatedButton(
            key: const Key('open-admin-sheet'),
            onPressed: _open,
            child: const Text('Open admin sheet'),
          ),
          Text('Closed $closedCount'),
        ],
      ),
    ),
  );
}

void main() {
  testWidgets('assignment admin exposes all operations and honours read-only', (
    tester,
  ) async {
    _setLargeViewport(tester);
    final api = _FakeAssetApi(assignment: _assignment, recovery: _recovery());

    await tester.pumpWidget(
      _host(
        role: 'admin',
        api: api,
        child: const AssetAssignmentAdminSheet(assignmentId: 'assignment-1'),
      ),
    );
    await _settle(tester);

    expect(find.text('EMP-001'), findsOneWidget);
    expect(
      _selectLabels(tester, const Key('asset_assignment_action')),
      containsAll(<String>[
        'Direct return',
        'Transfer custody',
        'Replace asset',
        'Propose recovery',
      ]),
    );
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      _host(
        role: 'manager',
        api: api,
        child: const AssetAssignmentAdminSheet(
          assignmentId: 'assignment-1',
          readOnly: true,
        ),
      ),
    );
    await _settle(tester);

    expect(find.text('LAP-0001'), findsWidgets);
    expect(find.byKey(const Key('asset_assignment_action')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('normal approval appears only after employee acknowledgement', (
    tester,
  ) async {
    _setLargeViewport(tester);
    final proposedApi = _FakeAssetApi(
      assignment: _assignment,
      recovery: _recovery(),
    );
    await tester.pumpWidget(
      _host(
        role: 'admin',
        api: proposedApi,
        child: AssetRecoveryAdminSheet(
          key: UniqueKey(),
          recoveryId: 'recovery-1',
        ),
      ),
    );
    await _settle(tester);

    expect(
      _selectLabels(tester, const Key('asset_recovery_admin_decision')),
      equals(<String>['Waive recovery']),
    );
    expect(find.text('Employee acknowledgement pending'), findsWidgets);

    final acknowledgedApi = _FakeAssetApi(
      assignment: _assignment,
      recovery: _recovery(
        status: 'acknowledged',
        employeeResponse: 'acknowledged',
      ),
    );
    await tester.pumpWidget(
      _host(
        role: 'admin',
        api: acknowledgedApi,
        child: AssetRecoveryAdminSheet(
          key: UniqueKey(),
          recoveryId: 'recovery-1',
        ),
      ),
    );
    await _settle(tester);

    expect(
      _selectLabels(tester, const Key('asset_recovery_admin_decision')),
      equals(<String>['Approve recovery', 'Waive recovery']),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('super-admin override keeps entered reason on a 409 conflict', (
    tester,
  ) async {
    _setLargeViewport(tester);
    final api = _FakeAssetApi(
      assignment: _assignment,
      recovery: _recovery(status: 'disputed', employeeResponse: 'disputed'),
    )..failRecoveryDecision = true;
    await tester.pumpWidget(
      _host(
        role: 'super_admin',
        api: api,
        child: const AssetRecoveryAdminSheet(recoveryId: 'recovery-1'),
      ),
    );
    await _settle(tester);

    final items = _selectItems(
      tester,
      const Key('asset_recovery_admin_decision'),
    );
    final dynamic overrideItem = items.firstWhere(
      (dynamic item) => item.label == 'Approve with super-admin override',
    );
    final dynamic select = tester.widget(
      find.byKey(const Key('asset_recovery_admin_decision')),
    );
    select.onChanged(overrideItem.value);
    await tester.pump();

    const reason = 'Immediate clearance is required after documented loss.';
    await tester.enterText(
      find.byKey(const Key('asset_recovery_override_reason')),
      reason,
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('asset_recovery_decision_submit')));
    await _settle(tester);

    expect(api.recoveryDecisionCalls, 1);
    expect(api.lastDecision, 'approve');
    expect(api.lastExpectedRevision, 4);
    expect(api.lastOverrideReason, reason);
    expect(find.text('Refresh required'), findsOneWidget);
    final field = tester.widget<TextField>(
      find.descendant(
        of: find.byKey(const Key('asset_recovery_override_reason')),
        matching: find.byType(TextField),
      ),
    );
    expect(field.controller?.text, reason);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'dirty assignment discard closes one route without re-prompting',
    (tester) async {
      _setLargeViewport(tester);
      final api = _FakeAssetApi(assignment: _assignment, recovery: _recovery());
      await tester.pumpWidget(
        _host(
          role: 'admin',
          api: api,
          child: _AdminSheetLauncher(
            open: (context) => showAssetAssignmentAdminSheet(
              context,
              assignmentId: 'assignment-1',
            ),
          ),
        ),
      );

      await tester.tap(find.byKey(const Key('open-admin-sheet')));
      await tester.pumpAndSettle();
      final dynamic actionSelect = tester.widget(
        find.byKey(const Key('asset_assignment_action')),
      );
      final dynamic directReturn = List<dynamic>.from(
        actionSelect.items as Iterable,
      ).singleWhere((dynamic item) => item.label == 'Direct return');
      actionSelect.onChanged(directReturn.value);
      await tester.pump();

      final actionNoteShell = find.byWidgetPredicate(
        (widget) => widget is AppTextField && widget.label == 'Action note',
      );
      final actionNote = find.descendant(
        of: actionNoteShell,
        matching: find.byType(TextField),
      );
      await tester.ensureVisible(actionNote);
      await tester.pumpAndSettle();
      await tester.enterText(actionNote, 'Inspected before return');
      await tester.pump();

      expect(find.byTooltip('Close'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Close without submitting?'), findsOneWidget);

      await tester.tap(find.text('Discard changes'));
      await tester.pumpAndSettle();

      expect(find.text('Close without submitting?'), findsNothing);
      expect(find.byKey(const Key('asset_assignment_action')), findsNothing);
      expect(find.text('Closed 1'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('dirty recovery back discard closes without re-prompting', (
    tester,
  ) async {
    _setLargeViewport(tester);
    final api = _FakeAssetApi(
      assignment: _assignment,
      recovery: _recovery(
        status: 'acknowledged',
        employeeResponse: 'acknowledged',
      ),
    );
    await tester.pumpWidget(
      _host(
        role: 'admin',
        api: api,
        child: _AdminSheetLauncher(
          open: (context) =>
              showAssetRecoveryAdminSheet(context, recoveryId: 'recovery-1'),
        ),
      ),
    );

    await tester.tap(find.byKey(const Key('open-admin-sheet')));
    await tester.pumpAndSettle();
    final dynamic decisionSelect = tester.widget(
      find.byKey(const Key('asset_recovery_admin_decision')),
    );
    final dynamic waive = List<dynamic>.from(
      decisionSelect.items as Iterable,
    ).singleWhere((dynamic item) => item.label == 'Waive recovery');
    decisionSelect.onChanged(waive.value);
    await tester.pump();

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Close without deciding?'), findsOneWidget);

    await tester.tap(find.text('Discard changes'));
    await tester.pumpAndSettle();

    expect(find.text('Close without deciding?'), findsNothing);
    expect(
      find.byKey(const Key('asset_recovery_admin_decision')),
      findsNothing,
    );
    expect(find.text('Closed 1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
