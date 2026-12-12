import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/asset_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';
import 'package:anvatrix_crm/widgets/asset_record_sheets.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _RepairApi extends AssetApi {
  _RepairApi() : super(_DummyClient());

  bool completed = false;
  int completionCalls = 0;
  String? submittedAssignmentId;
  int? submittedRevision;
  String? submittedReason;

  static const schema = AssetSchemaVersion(
    id: 'schema-1',
    assetTypeId: 'type-1',
    revision: 1,
    status: 'published',
  );

  @override
  Future<AssetRecord> getAsset(String id) async => AssetRecord(
    id: id,
    assetCode: 'LAP-001',
    assetTypeId: 'type-1',
    assetTypeName: 'Laptop',
    trackingMode: AssetTrackingMode.serialized,
    branchName: 'Head office',
    schemaVersionId: schema.id,
    schema: schema,
    operationalStatus: completed ? 'available' : 'in_repair',
    revision: completed ? 8 : 7,
    onHandQuantity: completed ? 1 : 0,
    availableQuantity: completed ? 1 : 0,
  );

  @override
  Future<AssetSchemaVersion> getTypeSchema(
    String id, {
    String mode = 'published',
  }) async => schema;

  @override
  Future<List<AssetTimelineEvent>> assetTimeline(String id) async => [
    if (completed)
      const AssetTimelineEvent(
        id: 'event-complete',
        eventType: 'asset.repair_completed',
        assignmentId: 'assignment-1',
      ),
    const AssetTimelineEvent(
      id: 'event-return',
      eventType: 'asset.returned',
      assignmentId: 'assignment-1',
      reasonCategory: 'sent_for_repair',
    ),
  ];

  @override
  Future<void> completeRepair(
    String assetId, {
    required String assignmentId,
    required int expectedRevision,
    required String reason,
    String? idempotencyKey,
  }) async {
    completionCalls += 1;
    submittedAssignmentId = assignmentId;
    submittedRevision = expectedRevision;
    submittedReason = reason;
    completed = true;
  }
}

void main() {
  testWidgets(
    'repair completion restores the proof-linked assignment once at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final api = _RepairApi();

      await tester.pumpWidget(
        Provider<AssetApi>.value(
          value: api,
          child: MaterialApp(
            theme: buildLightTheme(),
            home: const AssetDetailSheet(assetId: 'asset-1'),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpAndSettle();

      expect(find.text('Complete repair'), findsOneWidget);
      expect(find.text('Asset returned'), findsOneWidget);
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Complete repair'));
      await tester.pumpAndSettle();
      expect(find.text('Repair completion note'), findsOneWidget);
      await tester.enterText(
        find.descendant(
          of: find.byType(AppTextField),
          matching: find.byType(EditableText),
        ),
        'Repair passed inspection',
      );
      await tester.pump();
      await tester.tap(find.text('Restore to stock'));
      await tester.pumpAndSettle();

      expect(api.completionCalls, 1);
      expect(api.submittedAssignmentId, 'assignment-1');
      expect(api.submittedRevision, 7);
      expect(api.submittedReason, 'Repair passed inspection');
      expect(find.text('Repair completed'), findsOneWidget);
      expect(find.text('Complete repair'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
