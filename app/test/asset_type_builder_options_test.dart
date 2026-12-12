import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/widgets/app_text_field.dart';
import 'package:anvatrix_crm/widgets/asset_type_builder.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'structured option rename and reorder preserve stable option IDs at 320px',
    (tester) async {
      tester.view.physicalSize = const Size(320, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final key = GlobalKey<_FieldHarnessState>();
      await tester.pumpWidget(
        MaterialApp(
          home: _FieldHarness(
            key: key,
            initial: const AssetFieldDefinition(
              id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
              key: 'condition',
              label: 'Condition',
              scope: AssetFieldScope.assetDetails,
              type: AssetFieldType.singleSelect,
              options: [
                AssetFieldOption(
                  id: '11111111-1111-4111-8111-111111111111',
                  label: 'Good',
                  sortOrder: 0,
                ),
                AssetFieldOption(
                  id: '22222222-2222-4222-8222-222222222222',
                  label: 'Damaged',
                  sortOrder: 1,
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open editor'));
      await tester.pumpAndSettle();

      final firstOption = find.byWidgetPredicate(
        (widget) => widget is AppTextField && widget.label == 'Option 1',
      );
      expect(firstOption, findsOneWidget);
      tester.widget<AppTextField>(firstOption).controller.text = 'Reusable';
      await tester.pump();

      final moveDown = find.byTooltip('Move option down').first;
      await tester.ensureVisible(moveDown);
      await tester.pumpAndSettle();
      await tester.tap(moveDown);
      await tester.pump();
      expect(tester.takeException(), isNull);

      await tester.tap(find.text('Save field'));
      await tester.pumpAndSettle();

      final saved = key.currentState!.saved;
      expect(saved, isNotNull);
      expect(saved!.options.map((option) => option.id), [
        '22222222-2222-4222-8222-222222222222',
        '11111111-1111-4111-8111-111111111111',
      ]);
      expect(saved.options.last.label, 'Reusable');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('condition builder keeps multiple ANY conditions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final key = GlobalKey<_FieldHarnessState>();
    await tester.pumpWidget(
      MaterialApp(
        home: _FieldHarness(
          key: key,
          initial: const AssetFieldDefinition(
            id: 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
            key: 'inspection_note',
            label: 'Inspection note',
            scope: AssetFieldScope.returnInspection,
            type: AssetFieldType.shortText,
            conditionalRule: AssetConditionalRule(
              raw: {
                'show_when': {
                  'combinator': 'any',
                  'conditions': [
                    {
                      'field_id': '11111111-1111-4111-8111-111111111111',
                      'operator': 'equals',
                      'value': 'true',
                    },
                    {
                      'field_id': '22222222-2222-4222-8222-222222222222',
                      'operator': 'greater_than',
                      'value': '500',
                    },
                  ],
                },
              },
            ),
          ),
          earlierFields: const [
            AssetFieldDefinition(
              id: '11111111-1111-4111-8111-111111111111',
              key: 'damaged',
              label: 'Damaged',
              scope: AssetFieldScope.returnInspection,
              type: AssetFieldType.yesNo,
              sortOrder: 0,
            ),
            AssetFieldDefinition(
              id: '22222222-2222-4222-8222-222222222222',
              key: 'repair_cost',
              label: 'Repair cost',
              scope: AssetFieldScope.returnInspection,
              type: AssetFieldType.currencyInr,
              sortOrder: 1,
            ),
          ],
        ),
      ),
    );

    await tester.tap(find.text('Open editor'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save field'));
    await tester.pumpAndSettle();

    final showWhen =
        key.currentState!.saved!.conditionalRule!.raw['show_when'] as Map;
    expect(showWhen['combinator'], 'any');
    expect((showWhen['conditions'] as List), hasLength(2));
    expect(tester.takeException(), isNull);
  });
}

class _FieldHarness extends StatefulWidget {
  const _FieldHarness({
    super.key,
    required this.initial,
    this.earlierFields = const [],
  });

  final AssetFieldDefinition initial;
  final List<AssetFieldDefinition> earlierFields;

  @override
  State<_FieldHarness> createState() => _FieldHarnessState();
}

class _FieldHarnessState extends State<_FieldHarness> {
  AssetFieldDefinition? saved;

  Future<void> _open() async {
    final result = await Navigator.of(context).push<AssetFieldDefinition>(
      MaterialPageRoute(
        builder: (_) => AssetFieldEditorSheet(
          initial: widget.initial,
          initialScope: AssetFieldScope.assetDetails,
          earlierFields: widget.earlierFields,
          immutable: false,
        ),
      ),
    );
    if (mounted) setState(() => saved = result);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: ElevatedButton(onPressed: _open, child: const Text('Open editor')),
    ),
  );
}
