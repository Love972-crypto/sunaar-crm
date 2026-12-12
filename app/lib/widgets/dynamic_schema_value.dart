import '../core/date_format.dart';
import '../core/inr_format.dart';
import '../models/asset_management.dart';

/// Domain-neutral, schema-aware display/export formatting for dynamic values.
///
/// UI callers use [display] so dates, times, INR amounts and stable option IDs
/// render consistently. CSV/PDF callers use [export] to retain exact values and
/// separate multi-select options without compacting money.
abstract final class DynamicSchemaValueFormatter {
  static String display(
    AssetFieldDefinition field,
    Object? value, {
    String empty = '—',
  }) {
    if (_isEmpty(value)) return empty;
    return switch (field.type) {
      AssetFieldType.yesNo => value == true ? 'Yes' : 'No',
      AssetFieldType.date => _fallback(formatDate(value), empty),
      AssetFieldType.dateTime => _fallback(formatDateTime(value), empty),
      AssetFieldType.currencyInr => _money(value, empty),
      AssetFieldType.singleSelect => _optionValueLabel(field, value),
      AssetFieldType.multiSelect => _multi(field, value, empty),
      AssetFieldType.image ||
      AssetFieldType.privateDocument => _attachments(value, empty),
      _ => value.toString(),
    };
  }

  static String export(AssetFieldDefinition field, Object? value) {
    if (_isEmpty(value)) return '';
    return switch (field.type) {
      AssetFieldType.yesNo => value == true ? 'Yes' : 'No',
      AssetFieldType.date => _fallback(formatDate(value), ''),
      AssetFieldType.dateTime => _fallback(formatDateTime(value), ''),
      AssetFieldType.currencyInr => _exactMoney(value),
      AssetFieldType.singleSelect => _optionValueLabel(field, value),
      AssetFieldType.multiSelect => _multi(field, value, ''),
      AssetFieldType.image ||
      AssetFieldType.privateDocument => _attachments(value, ''),
      _ => value.toString(),
    };
  }

  static String _money(Object? value, String empty) {
    final number = value is num ? value : num.tryParse(value?.toString() ?? '');
    return number == null ? empty : '₹${inr(number)}';
  }

  static String _exactMoney(Object? value) {
    final number = value is num ? value : num.tryParse(value?.toString() ?? '');
    return number == null ? '' : number.toStringAsFixed(2);
  }

  static String _multi(
    AssetFieldDefinition field,
    Object? value,
    String empty,
  ) {
    final values = value is Iterable ? value.toList() : <Object?>[value];
    if (values.isEmpty) return empty;
    return values.map((item) => _optionValueLabel(field, item)).join(', ');
  }

  static String _optionValueLabel(AssetFieldDefinition field, Object? value) {
    if (value is Map) {
      final label = value['label']?.toString().trim() ?? '';
      if (label.isNotEmpty) return label;
      final id =
          value['id'] ??
          value['stable_option_id'] ??
          value['option_id'] ??
          value['value'];
      return _optionLabel(field, id?.toString() ?? '');
    }
    return _optionLabel(field, value?.toString() ?? '');
  }

  static String _optionLabel(AssetFieldDefinition field, String id) {
    for (final option in field.options) {
      if (option.id == id) return option.label;
    }
    return id;
  }

  static String _attachments(Object? value, String empty) {
    final values = value is Iterable ? value : [value];
    final names = <String>[];
    for (final item in values) {
      if (item is AssetAttachmentValue) {
        names.add(item.fileName);
      } else if (item is Map) {
        final name = item['file_name'] ?? item['name'];
        if (name != null && name.toString().trim().isNotEmpty) {
          names.add(name.toString());
        }
      }
    }
    return names.isEmpty ? empty : names.join(', ');
  }

  static bool _isEmpty(Object? value) =>
      value == null ||
      (value is String && value.trim().isEmpty) ||
      (value is Iterable && value.isEmpty);

  static String _fallback(String value, String empty) =>
      value.trim().isEmpty ? empty : value;
}
