import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/models/custom_field_def.dart';
import 'package:anvatrix_crm/widgets/dynamic_custom_field.dart';
import 'package:anvatrix_crm/widgets/dynamic_schema_field.dart';
import 'package:anvatrix_crm/widgets/lead_custom_field_schema_adapter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('LeadCustomFieldSchemaAdapter', () {
    test('preserves server field ID and fixed enum label storage', () {
      const def = CustomFieldDef(
        id: 'server-field-id',
        key: 'vehicle_type',
        label: 'Vehicle type',
        type: CustomFieldType.enumChoice,
        options: ['SUV', 'Sedan'],
        required: true,
      );

      final runtime = LeadCustomFieldSchemaAdapter.definition(
        def,
        currentValue: 'Legacy',
      );

      expect(runtime.id, 'server-field-id');
      expect(runtime.key, 'vehicle_type');
      expect(runtime.type, AssetFieldType.singleSelect);
      expect(runtime.required, isTrue);
      expect(runtime.options.map((option) => option.id), [
        'SUV',
        'Sedan',
        'Legacy',
      ]);
      expect(LeadCustomFieldSchemaAdapter.toLeadValue(def, 'SUV'), 'SUV');
    });

    test('preserves free enum and free multi storage contracts', () {
      const freeEnum = CustomFieldDef(
        key: 'other_type',
        label: 'Other type',
        type: CustomFieldType.enumChoice,
      );
      const freeMulti = CustomFieldDef(
        key: 'interests',
        label: 'Interests',
        type: CustomFieldType.multiSelect,
      );

      expect(
        LeadCustomFieldSchemaAdapter.definition(freeEnum).type,
        AssetFieldType.shortText,
      );
      expect(
        LeadCustomFieldSchemaAdapter.toLeadValue(freeEnum, 'Custom'),
        'Custom',
      );
      expect(
        LeadCustomFieldSchemaAdapter.initialValue(freeMulti, const [
          'Sales',
          'Support',
        ]),
        'Sales, Support',
      );
      expect(
        LeadCustomFieldSchemaAdapter.toLeadValue(
          freeMulti,
          ' Sales, Support,  ',
        ),
        ['Sales', 'Support'],
      );
    });

    test('fixed multi values remain option-label lists', () {
      const def = CustomFieldDef(
        key: 'products',
        label: 'Products',
        type: CustomFieldType.multiSelect,
        options: ['CRM', 'Payroll'],
      );

      final runtime = LeadCustomFieldSchemaAdapter.definition(def);
      expect(runtime.type, AssetFieldType.multiSelect);
      expect(
        LeadCustomFieldSchemaAdapter.toLeadValue(def, const ['CRM', 'Payroll']),
        ['CRM', 'Payroll'],
      );
      expect(
        LeadCustomFieldSchemaAdapter.display(def, const ['CRM', 'Payroll']),
        'CRM, Payroll',
      );
    });

    test('read-only INR values use the shared value formatter', () {
      const def = CustomFieldDef(
        key: 'budget',
        label: 'Budget',
        type: CustomFieldType.currencyInr,
      );

      expect(
        LeadCustomFieldSchemaAdapter.display(def, 5000000),
        startsWith('₹'),
      );
    });
  });

  testWidgets('legacy widget delegates rendering to DynamicSchemaField', (
    tester,
  ) async {
    const def = CustomFieldDef(
      id: 'field-id',
      key: 'segment',
      label: 'Segment',
      type: CustomFieldType.enumChoice,
      options: ['Retail', 'Enterprise'],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DynamicCustomField(
            def: def,
            initialValue: 'Retail',
            onChanged: (_) {},
          ),
        ),
      ),
    );

    expect(find.byType(DynamicSchemaField), findsOneWidget);
    expect(find.text('Retail'), findsOneWidget);
  });

  group('DynamicSchemaRules comparisons', () {
    AssetFieldDefinition conditional(String operator, Object? expected) =>
        AssetFieldDefinition(
          id: 'dependent',
          key: 'dependent',
          label: 'Dependent',
          scope: AssetFieldScope.assetDetails,
          type: AssetFieldType.shortText,
          conditionalRule: AssetConditionalRule.fromJson({
            'show_when': {
              'combinator': 'all',
              'conditions': [
                {'field_id': 'source', 'operator': operator, 'value': expected},
              ],
            },
          }),
        );

    test('invalid dates never satisfy before/after conditions', () {
      const values = <String, Object?>{'source': 'not-a-date'};

      for (final operator in const [
        'before',
        'after',
        'less_than',
        'less_than_or_equal',
        'greater_than',
        'greater_than_or_equal',
      ]) {
        expect(
          DynamicSchemaRules.isVisible(
            conditional(operator, '2026-07-13'),
            values,
          ),
          isFalse,
          reason: '$operator must reject an invalid date operand',
        );
      }
    });

    test('date-time wire value is normalized to UTC ISO-8601', () {
      final localWithOffset = DateTime.parse('2026-07-13T10:00:00+05:30');

      expect(
        DynamicSchemaRules.utcIsoDateTime(localWithOffset),
        '2026-07-13T04:30:00.000Z',
      );
    });
  });
}
