import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/models/branch.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/services/branch_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/asset_record_sheets.dart';

class _AssetUpdateCall {
  const _AssetUpdateCall({
    required this.expectedRevision,
    required this.schemaVersionId,
    required this.branchId,
    required this.location,
    required this.operationalStatus,
    required this.fieldValues,
  });

  final int expectedRevision;
  final String schemaVersionId;
  final String? branchId;
  final String? location;
  final String? operationalStatus;
  final Map<String, Object?> fieldValues;
}

class _FakeAssetApi extends AssetApi {
  _FakeAssetApi({
    required this.asset,
    required this.publishedSchema,
    this.updateError,
  }) : super(ApiClient(AppState()));

  AssetRecord asset;
  AssetSchemaVersion publishedSchema;
  Object? updateError;
  _AssetUpdateCall? lastUpdate;

  @override
  Future<AssetRecord> getAsset(String id) async => asset;

  @override
  Future<AssetSchemaVersion> getTypeSchema(
    String id, {
    String mode = 'published',
  }) async => publishedSchema;

  @override
  Future<List<AssetTimelineEvent>> assetTimeline(String id) async => const [];

  @override
  Future<AssetRecord> updateAsset(
    String id, {
    required int expectedRevision,
    required String schemaVersionId,
    String? branchId,
    String? location,
    String? operationalStatus,
    Map<String, Object?> fieldValues = const {},
    String? idempotencyKey,
  }) async {
    lastUpdate = _AssetUpdateCall(
      expectedRevision: expectedRevision,
      schemaVersionId: schemaVersionId,
      branchId: branchId,
      location: location,
      operationalStatus: operationalStatus,
      fieldValues: Map<String, Object?>.from(fieldValues),
    );
    final error = updateError;
    if (error != null) throw error;
    asset = _asset(
      schema: publishedSchema,
      schemaVersionId: schemaVersionId,
      revision: expectedRevision + 1,
      branchId: branchId,
      location: location,
      operationalStatus: operationalStatus ?? asset.operationalStatus,
      fieldValues: fieldValues,
    );
    return asset;
  }
}

class _FakeBranchApi extends BranchApi {
  _FakeBranchApi(this.branches) : super(ApiClient(AppState()));

  final List<Branch> branches;

  @override
  Future<List<Branch>> listAll({
    String? search,
    bool? active,
    int pageSize = 200,
  }) async => [...branches];
}

const _branch = Branch(id: 'branch-1', name: 'Head Office', code: 'HO');

const _oldSerial = AssetFieldDefinition(
  id: 'serial-id',
  key: 'serial',
  label: 'Serial number',
  scope: AssetFieldScope.assetDetails,
  type: AssetFieldType.shortText,
);

const _retiredLegacy = AssetFieldDefinition(
  id: 'retired-id',
  key: 'legacy',
  label: 'Legacy field',
  scope: AssetFieldScope.assetDetails,
  type: AssetFieldType.shortText,
  isActive: false,
);

const _newRequired = AssetFieldDefinition(
  id: 'new-id',
  key: 'classification',
  label: 'Classification',
  scope: AssetFieldScope.assetDetails,
  type: AssetFieldType.shortText,
  validation: AssetFieldValidation(required: true, defaultValue: 'Standard'),
);

const _showSensitive = AssetFieldDefinition(
  id: 'show-sensitive-id',
  key: 'show_sensitive',
  label: 'Show sensitive field',
  scope: AssetFieldScope.assetDetails,
  type: AssetFieldType.yesNo,
  validation: AssetFieldValidation(defaultValue: false),
);

const _hiddenSensitive = AssetFieldDefinition(
  id: 'hidden-id',
  key: 'sensitive',
  label: 'Sensitive value',
  scope: AssetFieldScope.assetDetails,
  type: AssetFieldType.shortText,
  conditionalRule: AssetConditionalRule(
    raw: {
      'show_when': {
        'combinator': 'all',
        'conditions': [
          {
            'field_id': 'show-sensitive-id',
            'operator': 'equals',
            'value': true,
          },
        ],
      },
    },
  ),
);

const _frozenSchema = AssetSchemaVersion(
  id: 'schema-old',
  assetTypeId: 'type-1',
  revision: 1,
  status: 'published',
  fields: [_oldSerial, _retiredLegacy],
);

const _currentSchema = AssetSchemaVersion(
  id: 'schema-current',
  assetTypeId: 'type-1',
  revision: 2,
  status: 'published',
  fields: [
    _oldSerial,
    _newRequired,
    _showSensitive,
    _hiddenSensitive,
    _retiredLegacy,
  ],
);

AssetRecord _asset({
  AssetSchemaVersion schema = _frozenSchema,
  String schemaVersionId = 'schema-old',
  int revision = 7,
  String? branchId = 'branch-1',
  String? location = 'IT room',
  String operationalStatus = 'available',
  Map<String, Object?> fieldValues = const {
    'serial-id': 'SN-OLD',
    'retired-id': 'legacy value',
    'unknown-id': 'must not submit',
    'show-sensitive-id': false,
    'hidden-id': 'must be pruned while hidden',
  },
}) => AssetRecord(
  id: 'asset-1',
  assetCode: 'LAP-001',
  assetTypeId: 'type-1',
  assetTypeName: 'Laptop',
  trackingMode: AssetTrackingMode.serialized,
  branchId: branchId,
  branchName: 'Head Office',
  location: location,
  schemaVersionId: schemaVersionId,
  schema: schema,
  operationalStatus: operationalStatus,
  revision: revision,
  onHandQuantity: 1,
  availableQuantity: 1,
  fieldValues: fieldValues,
);

Widget _host({
  required AssetApi assetApi,
  required BranchApi branchApi,
  required Widget child,
}) => MultiProvider(
  providers: [
    Provider<AssetApi>.value(value: assetApi),
    Provider<BranchApi>.value(value: branchApi),
  ],
  child: MaterialApp(
    theme: buildAppTheme(),
    darkTheme: buildDarkTheme(),
    home: child,
  ),
);

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets(
    'detail upgrade action submits latest schema defaults and prunes stale hidden values',
    (tester) async {
      _useViewport(tester, const Size(320, 760));
      final api = _FakeAssetApi(
        asset: _asset(),
        publishedSchema: _currentSchema,
      );

      await tester.pumpWidget(
        _host(
          assetApi: api,
          branchApi: _FakeBranchApi(const [_branch]),
          child: const AssetDetailSheet(assetId: 'asset-1'),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('SN-OLD'), findsOneWidget);
      expect(find.byKey(const ValueKey('asset-detail-edit')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('asset-detail-edit')));
      await tester.pumpAndSettle();

      expect(find.text('Schema upgrade required'), findsOneWidget);
      expect(find.text('Revision 1 → 2'), findsOneWidget);
      final editSheet = find.byType(AssetEditSheet);
      final editScroll = find.descendant(
        of: find.byKey(const ValueKey('asset-edit-form')),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('Classification *'),
        240,
        scrollable: editScroll.first,
      );
      expect(find.text('Classification *'), findsOneWidget);
      expect(
        find.descendant(of: editSheet, matching: find.text('Legacy field')),
        findsNothing,
      );
      expect(
        find.descendant(of: editSheet, matching: find.text('Sensitive value')),
        findsNothing,
      );

      await tester.tap(find.byKey(const ValueKey('asset-edit-submit')));
      await tester.pumpAndSettle();

      final update = api.lastUpdate;
      expect(update, isNotNull);
      expect(update!.expectedRevision, 7);
      expect(update.schemaVersionId, 'schema-current');
      expect(update.branchId, 'branch-1');
      expect(update.location, 'IT room');
      expect(update.operationalStatus, isNull);
      expect(update.fieldValues, {
        'serial-id': 'SN-OLD',
        'new-id': 'Standard',
        'show-sensitive-id': false,
      });
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('409 keeps entered values and maps stable server field errors', (
    tester,
  ) async {
    _useViewport(tester, const Size(390, 800));
    final request = RequestOptions(path: '/v1/assets/asset-1');
    final conflict = DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 409,
        data: {
          'error': 'asset_revision_conflict',
          'errors': [
            {'field_id': 'serial-id', 'code': 'not_unique'},
          ],
        },
      ),
    );
    final currentAsset = _asset(
      schema: _currentSchema,
      schemaVersionId: 'schema-current',
      fieldValues: const {'serial-id': 'SERVER-VALUE'},
    );
    final api = _FakeAssetApi(
      asset: currentAsset,
      publishedSchema: _currentSchema,
      updateError: conflict,
    );

    await tester.pumpWidget(
      _host(
        assetApi: api,
        branchApi: _FakeBranchApi(const [_branch]),
        child: AssetEditSheet(
          asset: currentAsset,
          frozenSchema: _currentSchema,
          publishedSchema: _currentSchema,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final serialField = find.descendant(
      of: find.byKey(const ValueKey('asset-edit-field-serial-id')),
      matching: find.byType(EditableText),
    );
    expect(serialField, findsOneWidget);
    await tester.enterText(serialField, 'USER-ENTRY');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('asset-edit-submit')));
    await tester.pumpAndSettle();

    expect(find.text('Latest revision required'), findsOneWidget);
    final editScroll = find.descendant(
      of: find.byKey(const ValueKey('asset-edit-form')),
      matching: find.byType(Scrollable),
    );
    await tester.scrollUntilVisible(
      find.text('This value is already in use.'),
      240,
      scrollable: editScroll.first,
    );
    expect(find.text('This value is already in use.'), findsOneWidget);
    expect(
      tester.widget<EditableText>(serialField).controller.text,
      'USER-ENTRY',
    );
    expect(
      find.byKey(const ValueKey('asset-edit-refresh-conflict')),
      findsOneWidget,
    );
    expect(api.lastUpdate?.fieldValues['serial-id'], 'USER-ENTRY');
    expect(tester.takeException(), isNull);
  });
}
