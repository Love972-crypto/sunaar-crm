import '../models/asset_management.dart';
import '../models/custom_field_def.dart';
import 'dynamic_schema_value.dart';

/// Compatibility bridge from the legacy Lead custom-field schema to the shared
/// dynamic-schema runtime. It deliberately keeps Lead storage unchanged:
/// values remain keyed by [CustomFieldDef.key], fixed option labels remain the
/// stored values, and free multi-select values remain `List<String>`.
abstract final class LeadCustomFieldSchemaAdapter {
  static bool isFreeEnum(CustomFieldDef def) =>
      def.type == CustomFieldType.enumChoice && def.options.isEmpty;

  static bool isFreeMulti(CustomFieldDef def) =>
      def.type == CustomFieldType.multiSelect && def.options.isEmpty;

  static AssetFieldDefinition definition(
    CustomFieldDef def, {
    Object? currentValue,
  }) {
    final optionLabels = <String>[];
    if (!isFreeEnum(def) && !isFreeMulti(def)) {
      for (final option in def.options) {
        if (!optionLabels.contains(option)) optionLabels.add(option);
      }
      for (final stored in _storedStrings(currentValue)) {
        if (stored.isNotEmpty && !optionLabels.contains(stored)) {
          optionLabels.add(stored);
        }
      }
    }

    return AssetFieldDefinition(
      id: (def.id ?? '').isNotEmpty ? def.id! : def.key,
      key: def.key,
      label: isFreeMulti(def) ? '${def.label} (comma-separated)' : def.label,
      scope: AssetFieldScope.assetDetails,
      type: _runtimeType(def),
      validation: AssetFieldValidation(required: def.required),
      options: [
        for (var index = 0; index < optionLabels.length; index++)
          AssetFieldOption(
            id: optionLabels[index],
            label: optionLabels[index],
            sortOrder: index,
          ),
      ],
      sortOrder: def.sortOrder,
      isActive: def.isActive,
    );
  }

  static Object? initialValue(CustomFieldDef def, Object? value) {
    if (isFreeMulti(def) && value is Iterable && value is! String) {
      return value
          .map(_storedString)
          .where((item) => item.isNotEmpty)
          .join(', ');
    }
    return value;
  }

  static Object? toLeadValue(CustomFieldDef def, Object? runtimeValue) {
    if (runtimeValue == null) return null;
    if (isFreeMulti(def)) {
      final values = runtimeValue is Iterable && runtimeValue is! String
          ? runtimeValue.map(_storedString)
          : runtimeValue.toString().split(',').map((item) => item.trim());
      final normalized = values.where((item) => item.isNotEmpty).toList();
      return normalized.isEmpty ? null : normalized;
    }
    if (def.type == CustomFieldType.multiSelect) {
      final values = _storedStrings(runtimeValue);
      return values.isEmpty ? null : values;
    }
    if (def.type == CustomFieldType.enumChoice) {
      final value = _storedString(runtimeValue);
      return value.isEmpty ? null : value;
    }
    return runtimeValue;
  }

  static String display(
    CustomFieldDef def,
    Object? value, {
    String empty = '—',
  }) {
    var runtimeDefinition = definition(def, currentValue: value);
    var runtimeValue = value;
    if (def.type == CustomFieldType.currencyInr) {
      runtimeDefinition = runtimeDefinition.copyWith(
        type: AssetFieldType.currencyInr,
      );
    } else if (isFreeMulti(def)) {
      final values = _storedStrings(value);
      runtimeDefinition = runtimeDefinition.copyWith(
        type: AssetFieldType.multiSelect,
        options: [
          for (var index = 0; index < values.length; index++)
            AssetFieldOption(
              id: values[index],
              label: values[index],
              sortOrder: index,
            ),
        ],
      );
      runtimeValue = values;
    }
    return DynamicSchemaValueFormatter.display(
      runtimeDefinition,
      runtimeValue,
      empty: empty,
    );
  }

  static AssetFieldType _runtimeType(CustomFieldDef def) => switch (def.type) {
    CustomFieldType.string ||
    CustomFieldType.unknown => AssetFieldType.shortText,
    CustomFieldType.number => AssetFieldType.decimal,
    // Lead editing historically paints the exact stored number without forcing
    // two decimal places. Read-only display upgrades this to currency above.
    CustomFieldType.currencyInr => AssetFieldType.decimal,
    CustomFieldType.enumChoice =>
      isFreeEnum(def) ? AssetFieldType.shortText : AssetFieldType.singleSelect,
    CustomFieldType.multiSelect =>
      isFreeMulti(def) ? AssetFieldType.shortText : AssetFieldType.multiSelect,
    CustomFieldType.boolean => AssetFieldType.yesNo,
    CustomFieldType.date => AssetFieldType.date,
  };

  static List<String> _storedStrings(Object? value) {
    if (value == null) return const [];
    final values = value is Iterable && value is! String ? value : [value];
    return values.map(_storedString).where((item) => item.isNotEmpty).toList();
  }

  static String _storedString(Object? value) {
    if (value is Map) {
      final candidate =
          value['label'] ?? value['value'] ?? value['id'] ?? value['option_id'];
      return candidate?.toString().trim() ?? '';
    }
    return value?.toString().trim() ?? '';
  }
}
