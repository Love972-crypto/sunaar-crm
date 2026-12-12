import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/widgets/asset_import_sheets.dart';

class _FakeImportGateway implements AssetImportGateway {
  _FakeImportGateway({
    List<Object>? previewResults,
    this.historyPages = const {},
  }) : previewResults = [...?previewResults];

  final List<Object> previewResults;
  final Map<int, AssetPage<Map<String, dynamic>>> historyPages;
  int createCalls = 0;
  int previewCalls = 0;
  int finalizeCalls = 0;
  int undoCalls = 0;

  @override
  Future<AssetImportUploadTicket> createAndUpload({
    required AssetType assetType,
    required AssetImportFile file,
  }) async {
    createCalls += 1;
    return AssetImportUploadTicket(
      id: 'import-$createCalls',
      uploadUrl: 'https://upload.invalid/$createCalls',
      r2Key: 'imports/$createCalls/${file.name}',
      contentType: file.contentType,
      schemaVersionId: 'schema-$createCalls',
    );
  }

  @override
  Future<Map<String, dynamic>> preview(
    String importId,
    Map<String, String> mapping,
  ) async {
    previewCalls += 1;
    final result = previewResults.removeAt(0);
    if (result is Exception) throw result;
    if (result is Error) throw result;
    return Map<String, dynamic>.from(result as Map);
  }

  @override
  Future<Map<String, dynamic>> finalize(String importId) async {
    finalizeCalls += 1;
    return {'id': importId, 'status': 'done', 'imported': 1};
  }

  @override
  Future<AssetPage<Map<String, dynamic>>> history({
    int page = 1,
    int limit = 50,
  }) async =>
      historyPages[page] ??
      AssetPage<Map<String, dynamic>>(
        data: const [],
        page: page,
        limit: limit,
        total: 0,
      );

  @override
  Future<void> undo(String importId) async {
    undoCalls += 1;
  }
}

const _assetType = AssetType(
  id: 'type-1',
  name: 'Laptop',
  code: 'LAPTOP',
  trackingMode: AssetTrackingMode.serialized,
  returnPolicy: AssetReturnPolicy.required,
  currentPublishedVersionId: 'schema-1',
);

Map<String, dynamic> _preview({
  bool canFinalize = false,
  int blockingErrors = 1,
}) => {
  'id': 'import-1',
  'headers': ['Asset Code', 'Serial Number'],
  'targets': [
    {'target': 'asset_code', 'label': 'Asset code', 'required': true},
    {
      'target': 'field:serial-id',
      'field_id': 'serial-id',
      'label': 'Serial number',
      'field_type': 'short_text',
      'required': true,
    },
  ],
  'suggested_mapping': {
    'Asset Code': 'asset_code',
    'Serial Number': 'field:serial-id',
  },
  'preview': canFinalize
      ? [
          {
            'row': 2,
            'asset_code': 'LAP-001',
            'branch_id': 'branch-1',
            'location': 'Head office',
            'opening_quantity': 1,
          },
        ]
      : const [],
  'total': 1,
  'valid': canFinalize ? 1 : 0,
  'blocking_errors': blockingErrors,
  'errors': canFinalize
      ? const []
      : [
          {
            'row': 2,
            'field_id': 'asset_code',
            'code': 'required',
            'message': 'Asset code is required.',
          },
        ],
  'can_finalize': canFinalize,
};

Widget _host(Widget child, {Size size = const Size(390, 800)}) {
  return MaterialApp(
    theme: buildAppTheme(),
    darkTheme: buildDarkTheme(),
    home: MediaQuery(
      data: MediaQueryData(size: size),
      child: child,
    ),
  );
}

void _useViewport(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  test('preview parser keeps stable field IDs and actionable errors', () {
    final parsed = AssetImportPreview.fromJson(_preview());

    expect(parsed.headers, ['Asset Code', 'Serial Number']);
    expect(parsed.targets.last.target, 'field:serial-id');
    expect(parsed.targets.last.fieldId, 'serial-id');
    expect(parsed.suggestedMapping['Asset Code'], 'asset_code');
    expect(parsed.errors.single.row, 2);
    expect(parsed.errors.single.message, 'Asset code is required.');
    expect(parsed.canFinalize, isFalse);
  });

  test('history parser exposes undo, mapping and schema metadata', () {
    final run = AssetImportRunView.fromJson({
      'id': 'run-1',
      'status': 'done',
      'file_name': 'laptops.csv',
      'file_size': 2048,
      'rows_total': '3',
      'rows_imported': 3,
      'rows_errored': 0,
      'undoable': true,
      'created_at': '2026-07-13T06:00:00Z',
      'metadata': {
        'asset_type_name': 'Laptop',
        'schema_version_number': 4,
        'mapping': {'Code': 'asset_code'},
      },
    });

    expect(run.assetTypeName, 'Laptop');
    expect(run.schemaVersion, '4');
    expect(run.mapping, {'Code': 'asset_code'});
    expect(run.rowsTotal, 3);
    expect(run.undoable, isTrue);
    expect(run.afterUndo().status, 'undone');
    expect(run.afterUndo().undoable, isFalse);
  });

  testWidgets(
    '320px import wizard maps, previews and finalizes without overflow',
    (tester) async {
      const size = Size(320, 760);
      _useViewport(tester, size);
      final gateway = _FakeImportGateway(
        previewResults: [
          _preview(),
          _preview(canFinalize: true, blockingErrors: 0),
        ],
      );

      await tester.pumpWidget(
        _host(
          AssetImportSheet(
            gateway: gateway,
            assetType: _assetType,
            pickFile: () async => AssetImportFile(
              name: 'laptops.csv',
              bytes: Uint8List.fromList([1, 2, 3]),
            ),
          ),
          size: size,
        ),
      );

      await tester.tap(find.byKey(const ValueKey('asset-import-choose-file')));
      await tester.pumpAndSettle();
      expect(find.text('laptops.csv'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('asset-import-primary-action')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Map CSV columns'), findsOneWidget);
      expect(find.text('Asset Code'), findsWidgets);

      await tester.tap(
        find.byKey(const ValueKey('asset-import-primary-action')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Ready to import'), findsOneWidget);
      expect(find.text('LAP-001'), findsOneWidget);

      await tester.tap(
        find.byKey(const ValueKey('asset-import-primary-action')),
      );
      await tester.pumpAndSettle();
      expect(find.text('Asset import completed'), findsOneWidget);
      expect(gateway.createCalls, 1);
      expect(gateway.previewCalls, 2);
      expect(gateway.finalizeCalls, 1);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('schema conflict keeps the file and refreshes stable mappings', (
    tester,
  ) async {
    _useViewport(tester, const Size(390, 800));
    final gateway = _FakeImportGateway(
      previewResults: [
        _preview(),
        const AssetImportException(
          'schema_version_conflict',
          'The published asset fields changed.',
        ),
        _preview(),
      ],
    );

    await tester.pumpWidget(
      _host(
        AssetImportSheet(
          gateway: gateway,
          assetType: _assetType,
          pickFile: () async => AssetImportFile(
            name: 'preserved.csv',
            bytes: Uint8List.fromList([1]),
          ),
        ),
      ),
    );

    await tester.tap(find.byKey(const ValueKey('asset-import-choose-file')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-import-primary-action')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('asset-import-primary-action')));
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('asset-import-schema-conflict')),
      findsOneWidget,
    );
    expect(find.text('preserved.csv'), findsNothing);

    await tester.tap(find.text('Refresh mapping'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(find.text('Map CSV columns'), findsOneWidget);
    expect(find.text('Asset code (required)'), findsWidgets);
    expect(gateway.createCalls, 2);
    expect(gateway.previewCalls, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('history cards page in 50-row chunks without compact overflow', (
    tester,
  ) async {
    const size = Size(320, 760);
    _useViewport(tester, size);
    final gateway = _FakeImportGateway(
      historyPages: {
        1: const AssetPage<Map<String, dynamic>>(
          data: [
            {
              'id': 'run-1',
              'status': 'done',
              'file_name': 'first.csv',
              'file_size': 1024,
              'rows_total': 1,
              'rows_imported': 1,
              'rows_errored': 0,
              'undoable': false,
              'metadata': {'asset_type_name': 'Laptop'},
            },
          ],
          page: 1,
          limit: 50,
          total: 2,
        ),
        2: const AssetPage<Map<String, dynamic>>(
          data: [
            {
              'id': 'run-2',
              'status': 'previewed',
              'file_name': 'second.csv',
              'file_size': 512,
              'rows_total': 1,
              'rows_imported': 0,
              'rows_errored': 1,
              'undoable': false,
              'metadata': {'asset_type_name': 'Uniform / PPE'},
            },
          ],
          page: 2,
          limit: 50,
          total: 2,
        ),
      },
    );

    await tester.pumpWidget(
      _host(AssetImportHistorySheet(gateway: gateway), size: size),
    );
    await tester.pumpAndSettle();

    expect(find.text('first.csv'), findsOneWidget);
    expect(find.text('Completed'), findsOneWidget);
    await tester.scrollUntilVisible(find.text('Load next 50'), 250);
    await tester.tap(find.text('Load next 50'));
    await tester.pumpAndSettle();
    expect(find.text('second.csv'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
