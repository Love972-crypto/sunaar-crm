import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../models/asset_management.dart';
import 'app_button.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'dynamic_schema_field.dart';
import 'form_section.dart';

class AssetRegisterViewConfig {
  const AssetRegisterViewConfig({
    required this.visibleColumnIds,
    required this.fieldFilters,
  });

  final Set<String> visibleColumnIds;
  final Map<String, Object?> fieldFilters;
}

Future<AssetRegisterViewConfig?> showAssetRegisterViewSheet(
  BuildContext context, {
  required List<AssetFieldDefinition> fields,
  required Set<String> visibleColumnIds,
  required Map<String, Object?> fieldFilters,
}) => showAppSideSheet<AssetRegisterViewConfig>(
  context,
  child: AssetRegisterViewSheet(
    fields: fields,
    visibleColumnIds: visibleColumnIds,
    fieldFilters: fieldFilters,
  ),
);

/// One attached configuration surface for optional atomic columns and typed
/// custom-field filters in the Asset Register. Data tables expose no
/// user-facing sorting, so this sheet deliberately offers none.
class AssetRegisterViewSheet extends StatefulWidget {
  const AssetRegisterViewSheet({
    super.key,
    required this.fields,
    required this.visibleColumnIds,
    required this.fieldFilters,
  });

  final List<AssetFieldDefinition> fields;
  final Set<String> visibleColumnIds;
  final Map<String, Object?> fieldFilters;

  @override
  State<AssetRegisterViewSheet> createState() => _AssetRegisterViewSheetState();
}

class _AssetRegisterViewSheetState extends State<AssetRegisterViewSheet> {
  late final Set<String> _visible = {...widget.visibleColumnIds};
  final Map<String, Object?> _values = {};
  final Map<String, String> _operators = {};

  List<AssetFieldDefinition> get _filterFields =>
      widget.fields.where((field) => field.filterable).toList();

  @override
  void initState() {
    super.initState();
    for (final entry in widget.fieldFilters.entries) {
      final raw = entry.value;
      if (raw is Map) {
        _operators[entry.key] = raw['operator']?.toString() ?? 'equals';
        if (raw.containsKey('value')) _values[entry.key] = raw['value'];
      } else {
        _operators[entry.key] = 'equals';
        _values[entry.key] = raw;
      }
    }
  }

  void _apply() {
    final filters = <String, Object?>{};
    for (final field in _filterFields) {
      final operator = _operators[field.id];
      if (operator == null) continue;
      if (operator == 'is_set' || operator == 'is_not_set') {
        filters[field.id] = {'operator': operator};
        continue;
      }
      final value = _values[field.id];
      if (_isEmpty(value)) continue;
      filters[field.id] = {'operator': operator, 'value': value};
    }
    Navigator.of(context).pop(
      AssetRegisterViewConfig(
        visibleColumnIds: {..._visible},
        fieldFilters: filters,
      ),
    );
  }

  void _clearFilters() {
    setState(() {
      _operators.clear();
      _values.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Register columns & filters',
      onClose: () => Navigator.of(context).maybePop(),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: 'Apply view',
                icon: Icons.check_rounded,
                keepLabelOnMobile: true,
                onPressed: _apply,
              ),
            ),
          ],
        ),
      ),
      body: ListView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        padding: EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.lg,
          AppSpacing.xxl + MediaQuery.viewInsetsOf(context).bottom,
        ),
        children: [
          FormSection(
            title: 'Optional atomic columns',
            icon: Icons.view_column_outlined,
            children: [
              Text(
                'These fields appear only after one asset type is selected.',
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final field in widget.fields)
                CheckboxListTile(
                  value: _visible.contains(field.id),
                  onChanged: (selected) => setState(() {
                    if (selected == true) {
                      _visible.add(field.id);
                    } else {
                      _visible.remove(field.id);
                    }
                  }),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  title: Text(field.label),
                  subtitle: Text(field.type.label),
                ),
            ],
          ),
          if (_filterFields.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            FormSection(
              title: 'Custom-field filters',
              icon: Icons.filter_alt_outlined,
              children: [
                for (var index = 0; index < _filterFields.length; index++) ...[
                  if (index > 0) const SizedBox(height: AppSpacing.lg),
                  _filterEditor(_filterFields[index]),
                ],
              ],
            ),
          ],
          if (_operators.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            AppButton(
              label: 'Clear custom filters',
              icon: Icons.filter_alt_off_outlined,
              variant: AppButtonVariant.tertiary,
              fullWidth: true,
              keepLabelOnMobile: true,
              onPressed: _clearFilters,
            ),
          ],
        ],
      ),
    );
  }

  Widget _filterEditor(AssetFieldDefinition field) {
    final operator = _operators[field.id];
    final operatorItems = _operatorsFor(field);
    final presenceOnly = operator == 'is_set' || operator == 'is_not_set';
    final filterField = field.copyWith(
      validation: field.validation.copyWith(
        required: false,
        clearDefaultValue: true,
      ),
      clearConditionalRule: true,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                field.label,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            if (_operators.containsKey(field.id))
              IconButton(
                tooltip: 'Clear ${field.label} filter',
                onPressed: () => setState(() {
                  _operators.remove(field.id);
                  _values.remove(field.id);
                }),
                icon: const Icon(Icons.close_rounded, size: 18),
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        AppSearchableSelect<String?>(
          value: operator,
          label: 'Filter rule',
          icon: Icons.rule_outlined,
          items: [
            const AppSearchableItem<String?>(null, 'No filter'),
            for (final item in operatorItems)
              AppSearchableItem<String?>(item.value, item.label),
          ],
          onChanged: (value) {
            setState(() {
              if (value == null) {
                _operators.remove(field.id);
                _values.remove(field.id);
                return;
              }
              _operators[field.id] = value;
              if (value == 'is_set' || value == 'is_not_set') {
                _values.remove(field.id);
              }
            });
          },
        ),
        if (operator != null && !presenceOnly) ...[
          const SizedBox(height: AppSpacing.md),
          DynamicSchemaField(
            key: ValueKey('${field.id}:$operator'),
            definition: filterField,
            initialValue: _values[field.id],
            values: _values,
            onChanged: (value) => setState(() {
              _operators[field.id] = operator;
              if (_isEmpty(value)) {
                _values.remove(field.id);
              } else {
                _values[field.id] = value;
              }
            }),
          ),
        ],
      ],
    );
  }

  List<AppSearchableItem<String>> _operatorsFor(AssetFieldDefinition field) {
    final items = <AppSearchableItem<String>>[];
    if (field.type == AssetFieldType.shortText ||
        field.type == AssetFieldType.longText) {
      items.addAll(const [
        AppSearchableItem('contains', 'Contains'),
        AppSearchableItem('equals', 'Equals'),
        AppSearchableItem('not_equals', 'Does not equal'),
      ]);
    } else if ({
      AssetFieldType.integer,
      AssetFieldType.decimal,
      AssetFieldType.currencyInr,
      AssetFieldType.date,
      AssetFieldType.dateTime,
    }.contains(field.type)) {
      items.addAll(const [
        AppSearchableItem('equals', 'Equals'),
        AppSearchableItem('not_equals', 'Does not equal'),
        AppSearchableItem('greater_than', 'Greater than / after'),
        AppSearchableItem(
          'greater_than_or_equal',
          'Greater than or equal / on or after',
        ),
        AppSearchableItem('less_than', 'Less than / before'),
        AppSearchableItem(
          'less_than_or_equal',
          'Less than or equal / on or before',
        ),
      ]);
    } else if (field.type == AssetFieldType.multiSelect) {
      items.add(const AppSearchableItem('any_of', 'Has any selected value'));
    } else if (field.type != AssetFieldType.image &&
        field.type != AssetFieldType.privateDocument) {
      items.addAll(const [
        AppSearchableItem('equals', 'Equals'),
        AppSearchableItem('not_equals', 'Does not equal'),
      ]);
    }
    items.addAll(const [
      AppSearchableItem('is_set', 'Has a value'),
      AppSearchableItem('is_not_set', 'Has no value'),
    ]);
    return items;
  }
}

bool _isEmpty(Object? value) =>
    value == null ||
    (value is String && value.trim().isEmpty) ||
    (value is Iterable && value.isEmpty);
