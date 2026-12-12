import 'package:flutter/material.dart';

import '../models/custom_field_def.dart';
import 'dynamic_schema_field.dart';
import 'lead_custom_field_schema_adapter.dart';

/// Lead custom-field compatibility adapter.
///
/// The public contract and Lead payload/storage shape remain unchanged while
/// rendering is delegated to the shared [DynamicSchemaField] runtime.
class DynamicCustomField extends StatelessWidget {
  const DynamicCustomField({
    super.key,
    required this.def,
    required this.initialValue,
    required this.onChanged,
  });

  final CustomFieldDef def;
  final Object? initialValue;
  final ValueChanged<Object?> onChanged;

  @override
  Widget build(BuildContext context) {
    final definition = LeadCustomFieldSchemaAdapter.definition(
      def,
      currentValue: initialValue,
    );
    return DynamicSchemaField(
      definition: definition,
      initialValue: LeadCustomFieldSchemaAdapter.initialValue(
        def,
        initialValue,
      ),
      values: const <String, Object?>{},
      onChanged: (value) =>
          onChanged(LeadCustomFieldSchemaAdapter.toLeadValue(def, value)),
    );
  }
}
