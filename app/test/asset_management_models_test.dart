import 'package:anvatrix_crm/models/asset_management.dart';
import 'package:anvatrix_crm/widgets/dynamic_schema_field.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('asset schema transport', () {
    test('draft envelope preserves projected type when schema is absent', () {
      final envelope = AssetTypeSchemaEnvelope.fromJson({
        'type': {
          'id': 'type-1',
          'name': 'Laptop',
          'type_code': 'LAPTOP',
          'tracking_mode': 'serialized',
          'return_policy': 'required',
          'acknowledgement_policy': 'optional',
          'revision': 7,
        },
        'schema': null,
      });

      expect(envelope.schema, isNull);
      expect(envelope.type.name, 'Laptop');
      expect(envelope.type.draftRevision, 7);
      expect(
        envelope.type.acknowledgementPolicy,
        AssetAcknowledgementPolicy.optional,
      );
    });

    test('register page preserves custom columns and decimal quantities', () {
      final page = AssetPage<AssetRecord>.fromJson({
        'page': 1,
        'limit': 50,
        'total': 1,
        'custom_columns': [
          {
            'stable_field_id': 'field-serial',
            'field_key': 'serial_number',
            'label': 'Serial number',
            'scope': 'asset_details',
            'field_type': 'short_text',
          },
        ],
        'data': [
          {
            'id': 'asset-1',
            'asset_code': 'LAP-001',
            'asset_type_id': 'type-1',
            'asset_type_name': 'Laptop',
            'tracking_mode': 'quantity',
            'on_hand_quantity': '12.375',
            'assigned_quantity': '1.125',
            'available_quantity': '11.250',
            'custom_field_values': [
              {'field_id': 'field-serial', 'value': 'ABC123'},
            ],
          },
        ],
      }, AssetRecord.fromJson);

      expect(page.customColumns.single.id, 'field-serial');
      expect(page.data.single.onHandQuantity, 12.375);
      expect(page.data.single.fieldValues['field-serial'], 'ABC123');
    });

    test('legacy tenant uniqueness serializes as backend company scope', () {
      final validation = AssetFieldValidation.fromJson({
        'unique_scope': 'tenant',
      });

      expect(validation.uniqueScope, 'company');
      expect(validation.toJson()['unique_scope'], 'company');
    });
  });

  test('submission pruning removes only known active hidden fields', () {
    const dependency = AssetFieldDefinition(
      id: 'dependency',
      key: 'condition',
      label: 'Condition',
      scope: AssetFieldScope.issue,
      type: AssetFieldType.shortText,
    );
    final hidden = AssetFieldDefinition(
      id: 'hidden',
      key: 'damage_note',
      label: 'Damage note',
      scope: AssetFieldScope.issue,
      type: AssetFieldType.longText,
      conditionalRule: AssetConditionalRule.fromJson({
        'show_when': {
          'combinator': 'all',
          'conditions': [
            {
              'field_id': 'dependency',
              'operator': 'equals',
              'value': 'damaged',
            },
          ],
        },
      }),
    );
    final retired = AssetFieldDefinition(
      id: 'retired',
      key: 'legacy_note',
      label: 'Legacy note',
      scope: AssetFieldScope.issue,
      type: AssetFieldType.shortText,
      isActive: false,
      conditionalRule: hidden.conditionalRule,
    );

    final submitted = DynamicSchemaRules.submissionValues(
      [dependency, hidden, retired],
      const {
        'dependency': 'good',
        'hidden': 'stale value',
        'retired': 'historical value',
        'unknown': 'server-visible drift',
      },
      scope: AssetFieldScope.issue,
    );

    expect(submitted, isNot(contains('hidden')));
    expect(submitted['retired'], 'historical value');
    expect(submitted['unknown'], 'server-visible drift');
  });
}
