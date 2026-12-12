import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/date_format.dart';
import '../core/hrms_clay.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import 'app_button.dart';
import 'app_searchable_multi_select.dart';
import 'app_searchable_select.dart';
import 'app_text_field.dart';
import 'brand_date_range_picker.dart';
import 'field_label.dart';
import 'app_time_picker_field.dart';

typedef DynamicAttachmentPicker =
    Future<List<AssetAttachmentValue>?> Function(
      AssetFieldDefinition field,
      List<AssetAttachmentValue> current,
    );

/// Schema rule evaluation and client-side validation shared by every asset
/// lifecycle form and its live preview. It only interprets structured data;
/// executable expressions, regular expressions from tenants and formulas are
/// deliberately unsupported.
abstract final class DynamicSchemaRules {
  static Map<String, Object?> initialValues(
    Iterable<AssetFieldDefinition> fields, {
    Map<String, Object?> existing = const {},
  }) {
    final values = <String, Object?>{...existing};
    for (final field in fields) {
      if (!values.containsKey(field.id) &&
          field.validation.defaultValue != null) {
        values[field.id] = field.validation.defaultValue;
      }
    }
    return values;
  }

  /// Removes values only for known, active fields that are currently hidden.
  /// Unknown IDs and retired field IDs are preserved so schema drift is never
  /// silently disguised as successful client-side cleanup.
  static Map<String, Object?> submissionValues(
    Iterable<AssetFieldDefinition> fields,
    Map<String, Object?> values, {
    AssetFieldScope? scope,
  }) {
    final submitted = <String, Object?>{...values};
    for (final field in fields) {
      if (!field.isActive || (scope != null && field.scope != scope)) continue;
      if (!isVisible(field, submitted)) submitted.remove(field.id);
    }
    return submitted;
  }

  static bool isVisible(
    AssetFieldDefinition field,
    Map<String, Object?> values,
  ) {
    final rule = field.conditionalRule;
    if (rule == null || rule.isEmpty) return true;
    final raw = rule.raw;
    final visibility = raw['show_when'] ?? raw['visible_when'];
    if (visibility is Map) {
      return _evaluateGroup(Map<String, dynamic>.from(visibility), values);
    }
    return _evaluateGroup(rule.toJson(), values);
  }

  static bool isRequired(
    AssetFieldDefinition field,
    Map<String, Object?> values,
  ) {
    if (field.validation.required) return true;
    final raw = field.conditionalRule?.raw;
    final requirement = raw?['require_when'] ?? raw?['required_when'];
    return requirement is Map &&
        _evaluateGroup(Map<String, dynamic>.from(requirement), values);
  }

  static Map<String, String> validateAll(
    Iterable<AssetFieldDefinition> fields,
    Map<String, Object?> values, {
    AssetFieldScope? scope,
  }) {
    final errors = <String, String>{};
    for (final field in fields) {
      if (!field.isActive || (scope != null && field.scope != scope)) continue;
      if (!isVisible(field, values)) continue;
      final error = validateField(field, values[field.id], values);
      if (error != null) errors[field.id] = error;
    }
    return errors;
  }

  static String? validateField(
    AssetFieldDefinition field,
    Object? value,
    Map<String, Object?> values,
  ) {
    final validation = field.validation;
    final empty = _isEmpty(value);
    if (empty) {
      return isRequired(field, values) ? 'This field is required.' : null;
    }

    if (field.type.isNumeric) {
      final number = value is num
          ? value
          : num.tryParse(value?.toString() ?? '');
      if (number == null) return 'Enter a valid number.';
      if (field.type == AssetFieldType.integer && number != number.round()) {
        return 'Enter a whole number.';
      }
      if (validation.minValue != null && number < validation.minValue!) {
        return 'Enter ${validation.minValue} or more.';
      }
      if (validation.maxValue != null && number > validation.maxValue!) {
        return 'Enter ${validation.maxValue} or less.';
      }
      final precision = validation.decimalPrecision;
      if (precision != null && precision >= 0) {
        final text = value.toString();
        final decimals = text.contains('.') ? text.split('.').last.length : 0;
        if (decimals > precision) {
          return 'Use no more than $precision decimal places.';
        }
      }
    }

    if (field.type == AssetFieldType.shortText ||
        field.type == AssetFieldType.longText) {
      final text = value.toString().trim();
      if (validation.minLength != null && text.length < validation.minLength!) {
        return 'Enter at least ${validation.minLength} characters.';
      }
      if (validation.maxLength != null && text.length > validation.maxLength!) {
        return 'Use no more than ${validation.maxLength} characters.';
      }
      final formatError = _formatError(validation.format, text);
      if (formatError != null) return formatError;
    }

    if (field.type == AssetFieldType.singleSelect) {
      final selected = _optionValueId(value);
      final option = _option(field, selected);
      if (option == null || option.isRetired || !option.isActive) {
        return 'Select an available option.';
      }
    }

    if (field.type == AssetFieldType.multiSelect) {
      final selected = value is Iterable
          ? value.map(_optionValueId).toList()
          : <String>[_optionValueId(value)];
      if (validation.minChoices != null &&
          selected.length < validation.minChoices!) {
        return 'Select at least ${validation.minChoices} choices.';
      }
      if (validation.maxChoices != null &&
          selected.length > validation.maxChoices!) {
        return 'Select no more than ${validation.maxChoices} choices.';
      }
      if (selected.any((id) {
        final option = _option(field, id);
        return option == null || option.isRetired || !option.isActive;
      })) {
        return 'One or more choices are no longer available.';
      }
    }

    if (field.type.isFile) {
      final attachments = _attachments(value);
      if (validation.maxFileCount != null &&
          attachments.length > validation.maxFileCount!) {
        return 'Attach no more than ${validation.maxFileCount} files.';
      }
      final allowed = validation.allowedFileTypes
          .map((item) => item.toLowerCase())
          .toSet();
      for (final attachment in attachments) {
        if (allowed.isNotEmpty &&
            !allowed.contains(attachment.contentType.toLowerCase())) {
          return 'This file type is not allowed.';
        }
        if (validation.maxFileSizeMb != null &&
            attachment.sizeBytes > validation.maxFileSizeMb! * 1024 * 1024) {
          return 'A file exceeds the allowed size.';
        }
      }
    }
    return null;
  }

  static bool _evaluateGroup(
    Map<String, dynamic> rule,
    Map<String, Object?> values,
  ) {
    final mode = (rule['combinator'] ?? rule['mode'])?.toString() == 'any'
        ? 'any'
        : 'all';
    final rawConditions =
        (rule['conditions'] as List?) ?? (rule[mode] as List?) ?? const [];
    final results = rawConditions.map((condition) {
      if (condition is! Map) return false;
      final map = Map<String, dynamic>.from(condition);
      if (map.containsKey('conditions') ||
          map.containsKey('all') ||
          map.containsKey('any')) {
        return _evaluateGroup(map, values);
      }
      return _evaluateCondition(map, values);
    }).toList();
    if (results.isEmpty) return true;
    return mode == 'any'
        ? results.any((value) => value)
        : results.every((value) => value);
  }

  static bool _evaluateCondition(
    Map<String, dynamic> condition,
    Map<String, Object?> values,
  ) {
    final fieldId =
        condition['field_id']?.toString() ??
        condition['field']?.toString() ??
        '';
    final actual = values[fieldId];
    final expected = condition['value'];
    return switch (condition['operator']?.toString()) {
      'not_equals' || 'neq' => !_equals(actual, expected),
      'contains' => _contains(actual, expected),
      'not_contains' => !_contains(actual, expected),
      'is_set' => !_isEmpty(actual),
      'is_not_set' => _isEmpty(actual),
      'greater_than' ||
      'gt' => _matchesComparison(actual, expected, (result) => result > 0),
      'greater_than_or_equal' ||
      'gte' => _matchesComparison(actual, expected, (result) => result >= 0),
      'less_than' ||
      'lt' => _matchesComparison(actual, expected, (result) => result < 0),
      'less_than_or_equal' ||
      'lte' => _matchesComparison(actual, expected, (result) => result <= 0),
      'after' => _matchesDateComparison(
        actual,
        expected,
        (result) => result > 0,
      ),
      'before' => _matchesDateComparison(
        actual,
        expected,
        (result) => result < 0,
      ),
      _ => _equals(actual, expected),
    };
  }

  static bool _equals(Object? actual, Object? expected) {
    if (actual is Iterable && expected is Iterable) {
      return actual.map(_optionValueId).join('|') ==
          expected.map(_optionValueId).join('|');
    }
    return _optionValueId(actual) == _optionValueId(expected);
  }

  static bool _contains(Object? actual, Object? expected) {
    if (actual is Iterable) {
      return actual.any(
        (item) => _optionValueId(item) == _optionValueId(expected),
      );
    }
    return actual?.toString().toLowerCase().contains(
          expected?.toString().toLowerCase() ?? '',
        ) ??
        false;
  }

  static bool _matchesComparison(
    Object? actual,
    Object? expected,
    bool Function(int result) predicate,
  ) {
    final result = _compare(actual, expected);
    return result != null && predicate(result);
  }

  static bool _matchesDateComparison(
    Object? actual,
    Object? expected,
    bool Function(int result) predicate,
  ) {
    final result = _dateCompare(actual, expected);
    return result != null && predicate(result);
  }

  static int? _compare(Object? actual, Object? expected) {
    final a = actual is num ? actual : num.tryParse(actual?.toString() ?? '');
    final b = expected is num
        ? expected
        : num.tryParse(expected?.toString() ?? '');
    if (a != null && b != null) return a.compareTo(b);
    return _dateCompare(actual, expected);
  }

  static int? _dateCompare(Object? actual, Object? expected) {
    final a = DateTime.tryParse(actual?.toString() ?? '');
    final b = DateTime.tryParse(expected?.toString() ?? '');
    if (a == null || b == null) return null;
    return a.compareTo(b);
  }

  /// Canonical wire representation for a date-time selected in local time.
  static String utcIsoDateTime(DateTime value) =>
      value.toUtc().toIso8601String();

  static String? _formatError(String? format, String value) {
    return switch (format) {
      'letters' =>
        RegExp(r'^[\p{L}\s]+$', unicode: true).hasMatch(value)
            ? null
            : 'Use letters only.',
      'alphanumeric' =>
        RegExp(r'^[\p{L}\p{N}\s_-]+$', unicode: true).hasMatch(value)
            ? null
            : 'Use letters and numbers only.',
      'email' =>
        RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$').hasMatch(value)
            ? null
            : 'Enter a valid email address.',
      'phone' =>
        RegExp(r'^\+?[1-9]\d{7,14}$').hasMatch(value)
            ? null
            : 'Enter a valid phone number.',
      'url' => _validUrl(value) ? null : 'Enter a valid http or https URL.',
      _ => null,
    };
  }

  static AssetFieldOption? _option(AssetFieldDefinition field, String id) {
    for (final option in field.options) {
      if (option.id == id) return option;
    }
    return null;
  }

  static bool _validUrl(String value) {
    final uri = Uri.tryParse(value);
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  static String _optionValueId(Object? value) {
    if (value is Map) {
      return (value['id'] ??
                  value['stable_option_id'] ??
                  value['option_id'] ??
                  value['value'])
              ?.toString() ??
          '';
    }
    return value?.toString() ?? '';
  }

  static bool _isEmpty(Object? value) =>
      value == null ||
      (value is String && value.trim().isEmpty) ||
      (value is Iterable && value.isEmpty);

  static List<AssetAttachmentValue> _attachments(Object? value) {
    final raw = value is Iterable ? value : [value];
    return raw
        .map((item) {
          if (item is AssetAttachmentValue) return item;
          if (item is Map) {
            return AssetAttachmentValue.fromJson(
              Map<String, dynamic>.from(item),
            );
          }
          return null;
        })
        .whereType<AssetAttachmentValue>()
        .toList();
  }
}

/// Shared renderer for one versioned dynamic field. It is domain-neutral at
/// the widget boundary: callers supply a definition, value and optional file
/// picker; the renderer owns initial-value updates, canonical inputs and stable
/// field-error presentation.
class DynamicSchemaField extends StatefulWidget {
  const DynamicSchemaField({
    super.key,
    required this.definition,
    required this.initialValue,
    required this.onChanged,
    this.values = const {},
    this.errorText,
    this.enabled = true,
    this.onPickAttachments,
  });

  final AssetFieldDefinition definition;
  final Object? initialValue;
  final Map<String, Object?> values;
  final ValueChanged<Object?> onChanged;
  final String? errorText;
  final bool enabled;
  final DynamicAttachmentPicker? onPickAttachments;

  @override
  State<DynamicSchemaField> createState() => _DynamicSchemaFieldState();
}

class _DynamicSchemaFieldState extends State<DynamicSchemaField> {
  late final TextEditingController _text = TextEditingController();
  Object? _value;
  bool _picking = false;

  AssetFieldDefinition get _field => widget.definition;

  @override
  void initState() {
    super.initState();
    _applyInitial(widget.initialValue ?? _field.validation.defaultValue);
  }

  @override
  void didUpdateWidget(covariant DynamicSchemaField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialValue != widget.initialValue ||
        oldWidget.definition.id != widget.definition.id ||
        oldWidget.definition.type != widget.definition.type) {
      _applyInitial(widget.initialValue ?? _field.validation.defaultValue);
    }
  }

  void _applyInitial(Object? value) {
    final normalized = switch (_field.type) {
      AssetFieldType.singleSelect =>
        DynamicSchemaRules._optionValueId(value).isEmpty
            ? null
            : DynamicSchemaRules._optionValueId(value),
      AssetFieldType.multiSelect when value is Iterable =>
        value.map(DynamicSchemaRules._optionValueId).toList(),
      _ => value,
    };
    _value = normalized;
    final next = _textValue(normalized);
    if (_text.text != next) {
      _text.value = TextEditingValue(
        text: next,
        selection: TextSelection.collapsed(offset: next.length),
      );
    }
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _set(Object? value) {
    setState(() => _value = value);
    widget.onChanged(value);
  }

  String get _label {
    final required = DynamicSchemaRules.isRequired(_field, widget.values);
    return required ? '${_field.label} *' : _field.label;
  }

  @override
  Widget build(BuildContext context) {
    if (!DynamicSchemaRules.isVisible(_field, widget.values)) {
      return const SizedBox.shrink();
    }
    return switch (_field.type) {
      AssetFieldType.shortText ||
      AssetFieldType.longText ||
      AssetFieldType.integer ||
      AssetFieldType.decimal ||
      AssetFieldType.currencyInr => _textField(),
      AssetFieldType.yesNo => _booleanField(),
      AssetFieldType.date => _dateField(dateTime: false),
      AssetFieldType.dateTime => _dateField(dateTime: true),
      AssetFieldType.singleSelect => _singleSelect(),
      AssetFieldType.multiSelect => _multiSelect(),
      AssetFieldType.image || AssetFieldType.privateDocument => _fileField(),
    };
  }

  Widget _textField() {
    final type = _field.type;
    final numeric = type.isNumeric;
    final integer = type == AssetFieldType.integer;
    final long = type == AssetFieldType.longText;
    final formatters = <TextInputFormatter>[
      if (integer) FilteringTextInputFormatter.allow(RegExp(r'[-0-9]')),
      if (numeric && !integer)
        FilteringTextInputFormatter.allow(RegExp(r'[-0-9.]')),
      if (_field.validation.maxLength case final max?)
        LengthLimitingTextInputFormatter(max),
    ];
    return AppTextField(
      controller: _text,
      label: _label,
      hint: _field.placeholder ?? _field.helpText,
      icon: switch (type) {
        AssetFieldType.integer => Icons.pin_outlined,
        AssetFieldType.decimal => Icons.numbers_outlined,
        AssetFieldType.currencyInr => Icons.currency_rupee_rounded,
        AssetFieldType.longText => Icons.notes_rounded,
        _ => Icons.short_text_rounded,
      },
      keyboardType: numeric
          ? TextInputType.numberWithOptions(signed: true, decimal: !integer)
          : TextInputType.text,
      textCapitalization: numeric
          ? TextCapitalization.none
          : TextCapitalization.sentences,
      minLines: long ? 3 : null,
      maxLines: long ? 5 : 1,
      alignLabelWithHint: long,
      enabled: widget.enabled,
      errorText: widget.errorText,
      inputFormatters: formatters,
      onChanged: (text) {
        final trimmed = text.trim();
        if (trimmed.isEmpty) {
          widget.onChanged(null);
        } else if (integer) {
          widget.onChanged(int.tryParse(trimmed));
        } else if (numeric) {
          widget.onChanged(num.tryParse(trimmed));
        } else {
          widget.onChanged(trimmed);
        }
      },
    );
  }

  Widget _singleSelect() {
    final current = _value?.toString();
    final options = <AssetFieldOption>[
      ..._field.options.where((option) => option.isActive && !option.isRetired),
    ];
    final stored = _field.options.where((option) => option.id == current);
    if (stored.isNotEmpty && !options.any((option) => option.id == current)) {
      options.insert(0, stored.first);
    }
    return _WithError(
      errorText: widget.errorText,
      child: IgnorePointer(
        ignoring: !widget.enabled,
        child: AppSearchableSelect<String?>(
          value: current,
          label: _label,
          icon: Icons.arrow_drop_down_circle_outlined,
          items: [
            for (final option in options)
              AppSearchableItem<String?>(option.id, option.label),
          ],
          onChanged: _set,
          onClear: current == null ? null : () => _set(null),
        ),
      ),
    );
  }

  Widget _multiSelect() {
    final selected = _value is Iterable
        ? (_value as Iterable).map((item) => item.toString()).toSet()
        : <String>{};
    final options = _field.options
        .where(
          (option) =>
              (option.isActive && !option.isRetired) ||
              selected.contains(option.id),
        )
        .toList();
    return _WithError(
      errorText: widget.errorText,
      child: IgnorePointer(
        ignoring: !widget.enabled,
        child: AppSearchableMultiSelect<String>(
          values: selected,
          label: _label,
          allLabel: 'No choices selected',
          showLabel: true,
          showSelectAll: true,
          items: [
            for (final option in options)
              AppSearchableItem(option.id, option.label),
          ],
          onChanged: (values) => _set(values.isEmpty ? null : values.toList()),
        ),
      ),
    );
  }

  Widget _booleanField() {
    final colors = context.colors;
    final clay = context.hrmsClay;
    final child = Container(
      constraints: const BoxConstraints(minHeight: 52),
      padding: const EdgeInsets.only(left: AppSpacing.md, right: AppSpacing.xs),
      decoration: context.isHrmsClay
          ? clay.recessedDecoration(
              focused: widget.errorText != null,
              focusColor: AppColors.error,
            )
          : BoxDecoration(
              color: widget.enabled ? colors.surface : colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: widget.errorText == null
                    ? colors.border
                    : AppColors.error,
              ),
            ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              _value == true ? 'Yes' : 'No',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Switch(
            value: _value == true,
            onChanged: widget.enabled ? (value) => _set(value) : null,
          ),
        ],
      ),
    );
    return _WithError(
      errorText: widget.errorText,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [FieldLabel(_label), child],
      ),
    );
  }

  Widget _dateField({required bool dateTime}) {
    final display = dateTime ? formatDateTime(_value) : formatDate(_value);
    if (_text.text != display) {
      _text.value = TextEditingValue(
        text: display,
        selection: TextSelection.collapsed(offset: display.length),
      );
    }
    return AppTextField(
      controller: _text,
      label: _label,
      hint: dateTime ? 'Select date and time' : 'Select date',
      icon: dateTime ? Icons.event_available_outlined : Icons.event_outlined,
      readOnly: true,
      enabled: widget.enabled,
      errorText: widget.errorText,
      suffixIcon: _value == null
          ? null
          : IconButton(
              tooltip: 'Clear ${_field.label}',
              icon: const Icon(Icons.close_rounded, size: 18),
              onPressed: widget.enabled ? () => _set(null) : null,
            ),
      onTap: widget.enabled ? () => _pickDate(dateTime: dateTime) : null,
    );
  }

  Future<void> _pickDate({required bool dateTime}) async {
    final now = DateTime.now();
    final current =
        DateTime.tryParse(_value?.toString() ?? '')?.toLocal() ?? now;
    final picked = await showBrandDatePicker(
      context,
      initial: current,
      firstDate: DateTime(now.year - 100),
      lastDate: DateTime(now.year + 20),
      title: _field.label,
    );
    if (!mounted || picked == null) return;
    if (!dateTime) {
      _set(
        '${picked.year.toString().padLeft(4, '0')}-'
        '${picked.month.toString().padLeft(2, '0')}-'
        '${picked.day.toString().padLeft(2, '0')}',
      );
      return;
    }
    final time = await showBrandTimePicker(
      context,
      initialTime: TimeOfDay.fromDateTime(current),
      helpText: _field.label,
    );
    if (!mounted || time == null) return;
    _set(
      DynamicSchemaRules.utcIsoDateTime(
        DateTime(picked.year, picked.month, picked.day, time.hour, time.minute),
      ),
    );
  }

  Widget _fileField() {
    final attachments = DynamicSchemaRules._attachments(_value);
    final maxCount = math.max(1, _field.validation.maxFileCount ?? 1);
    final canAdd =
        widget.enabled &&
        widget.onPickAttachments != null &&
        attachments.length < maxCount;
    final colors = context.colors;
    return _WithError(
      errorText: widget.errorText,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FieldLabel(_label),
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: context.isHrmsClay
                ? context.hrmsClay.recessedDecoration(
                    focused: widget.errorText != null,
                    focusColor: AppColors.error,
                  )
                : BoxDecoration(
                    color: colors.surface,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: widget.errorText == null
                          ? colors.border
                          : AppColors.error,
                    ),
                  ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (attachments.isEmpty)
                  Text(
                    _field.placeholder ??
                        (_field.type == AssetFieldType.image
                            ? 'No image attached'
                            : 'No document attached'),
                    style: TextStyle(color: colors.textSecondary),
                  )
                else
                  for (final attachment in attachments)
                    _AttachmentRow(
                      attachment: attachment,
                      enabled: widget.enabled,
                      onRemove: () {
                        final next = [...attachments]..remove(attachment);
                        _set(next.isEmpty ? null : next);
                      },
                    ),
                if (canAdd) ...[
                  if (attachments.isNotEmpty)
                    const SizedBox(height: AppSpacing.sm),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: AppButton(
                      label: _field.type == AssetFieldType.image
                          ? 'Add image'
                          : 'Add document',
                      icon: Icons.attach_file_rounded,
                      variant: AppButtonVariant.secondary,
                      loading: _picking,
                      keepLabelOnMobile: true,
                      onPressed: _picking
                          ? null
                          : () => _pickFiles(attachments),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _pickFiles(List<AssetAttachmentValue> current) async {
    final picker = widget.onPickAttachments;
    if (picker == null) return;
    setState(() => _picking = true);
    try {
      final next = await picker(_field, current);
      if (mounted && next != null) _set(next.isEmpty ? null : next);
    } finally {
      if (mounted) setState(() => _picking = false);
    }
  }

  String _textValue(Object? value) {
    if (value == null) return '';
    if (value is num && _field.type == AssetFieldType.currencyInr) {
      return value.toStringAsFixed(2);
    }
    return value.toString();
  }
}

class _WithError extends StatelessWidget {
  const _WithError({required this.child, required this.errorText});

  final Widget child;
  final String? errorText;

  @override
  Widget build(BuildContext context) {
    if ((errorText ?? '').trim().isEmpty) return child;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        child,
        const SizedBox(height: AppSpacing.xs),
        Padding(
          padding: const EdgeInsets.only(left: AppSpacing.xs),
          child: Text(
            errorText!,
            style: const TextStyle(
              color: AppColors.error,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}

class _AttachmentRow extends StatelessWidget {
  const _AttachmentRow({
    required this.attachment,
    required this.enabled,
    required this.onRemove,
  });

  final AssetAttachmentValue attachment;
  final bool enabled;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Icon(
          attachment.contentType.startsWith('image/')
              ? Icons.image_outlined
              : Icons.description_outlined,
          size: 19,
          color: context.colors.textSecondary,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            attachment.fileName,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        if (enabled)
          IconButton(
            tooltip: 'Remove ${attachment.fileName}',
            onPressed: onRemove,
            icon: const Icon(Icons.close_rounded, size: 18),
          ),
      ],
    );
  }
}
