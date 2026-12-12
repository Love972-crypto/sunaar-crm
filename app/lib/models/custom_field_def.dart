/// A custom-field DEFINITION. Returned by `GET /v1/customers/field-defs` (the lead-form
/// schema: `{industry, fields:[...]}`) and by `GET /v1/custom-fields` (the admin list, which
/// also carries `id`, `sort_order`, `is_active`, `is_preset`). The VALUES live on the
/// customer's `customFields` map. Tenant-editable from the admin "Custom fields" screen (§7.23).
enum CustomFieldType {
  string,
  number,
  currencyInr,
  enumChoice,
  multiSelect,
  boolean,
  date,
  unknown,
}

extension CustomFieldTypeX on CustomFieldType {
  /// Backend wire value.
  String get api => switch (this) {
        CustomFieldType.string => 'string',
        CustomFieldType.number => 'number',
        CustomFieldType.currencyInr => 'currency_inr',
        CustomFieldType.enumChoice => 'enum',
        CustomFieldType.multiSelect => 'multi_select',
        CustomFieldType.boolean => 'boolean',
        CustomFieldType.date => 'date',
        CustomFieldType.unknown => 'string',
      };

  /// Short human label for the admin UI.
  String get label => switch (this) {
        CustomFieldType.string => 'Text',
        CustomFieldType.number => 'Number',
        CustomFieldType.currencyInr => 'Amount (₹)',
        CustomFieldType.enumChoice => 'Dropdown',
        CustomFieldType.multiSelect => 'Multi-select',
        CustomFieldType.boolean => 'Yes / No',
        CustomFieldType.date => 'Date',
        CustomFieldType.unknown => 'Text',
      };

  /// enum / multi_select carry a list of choices.
  bool get hasOptions =>
      this == CustomFieldType.enumChoice || this == CustomFieldType.multiSelect;
}

/// The seven user-selectable types (excludes [CustomFieldType.unknown]).
const List<CustomFieldType> kCustomFieldTypes = [
  CustomFieldType.string,
  CustomFieldType.number,
  CustomFieldType.currencyInr,
  CustomFieldType.enumChoice,
  CustomFieldType.multiSelect,
  CustomFieldType.boolean,
  CustomFieldType.date,
];

class CustomFieldDef {
  const CustomFieldDef({
    required this.key,
    required this.label,
    required this.type,
    this.options = const [],
    this.required = false,
    this.id,
    this.sortOrder = 0,
    this.isActive = true,
    this.isPreset = false,
  });

  final String key;
  final String label;
  final CustomFieldType type;

  /// For `enum` / `multi_select`. MAY be empty → render a free-text / free-tag input
  /// (the backend accepts any string when a field's `options` list is empty).
  final List<String> options;

  /// Advisory only in V1 — enforced by the FORM (the backend does not 400 a missing
  /// required custom field, to keep the generic create path working).
  final bool required;

  /// Admin/editable metadata. Present on `GET /v1/custom-fields`; null `id` on the
  /// lead-form field-defs fallback (an old tenant before any rows exist).
  final String? id;
  final int sortOrder;
  final bool isActive;
  final bool isPreset;

  static CustomFieldType _type(String? raw) {
    switch (raw) {
      case 'string':
        return CustomFieldType.string;
      case 'number':
        return CustomFieldType.number;
      case 'currency_inr':
        return CustomFieldType.currencyInr;
      case 'enum':
        return CustomFieldType.enumChoice;
      case 'multi_select':
        return CustomFieldType.multiSelect;
      case 'boolean':
        return CustomFieldType.boolean;
      case 'date':
        return CustomFieldType.date;
      default:
        return CustomFieldType.unknown;
    }
  }

  factory CustomFieldDef.fromJson(Map<String, dynamic> j) {
    final key = (j['key'] ?? '').toString();
    return CustomFieldDef(
      key: key,
      label: (j['label'] ?? key).toString(),
      type: _type(j['type'] as String?),
      options:
          (j['options'] as List?)?.map((e) => e.toString()).toList() ?? const [],
      required: j['required'] == true,
      id: j['id']?.toString(),
      sortOrder: (j['sort_order'] as num?)?.toInt() ?? 0,
      isActive: j['is_active'] == null ? true : j['is_active'] == true,
      isPreset: j['is_preset'] == true,
    );
  }
}
