/// Typed client models for tenant-defined asset custody and stock management.
///
/// The parsers are intentionally tolerant of PostgreSQL numeric/count values
/// arriving as either JSON numbers or strings. Wire keys stay snake_case so
/// schema drafts can round-trip without changing stable field/option IDs.
library;

enum AssetTrackingMode { serialized, quantity }

enum AssetReturnPolicy { required, optional, nonReturnable }

enum AssetAcknowledgementPolicy { required, optional, notRequired }

enum AssetFieldScope { assetDetails, issue, returnInspection, incident }

enum AssetFieldType {
  shortText,
  longText,
  integer,
  decimal,
  currencyInr,
  yesNo,
  date,
  dateTime,
  singleSelect,
  multiSelect,
  image,
  privateDocument,
}

enum AssetFieldVisibility { adminOnly, managerAdmin, assignedEmployee }

enum AssetWorkspace { register, assignments, requests, types }

extension AssetTrackingModeX on AssetTrackingMode {
  String get api => switch (this) {
    AssetTrackingMode.serialized => 'serialized',
    AssetTrackingMode.quantity => 'quantity',
  };

  String get label => switch (this) {
    AssetTrackingMode.serialized => 'Serialized',
    AssetTrackingMode.quantity => 'Quantity',
  };

  static AssetTrackingMode parse(Object? value) =>
      value?.toString() == 'quantity'
      ? AssetTrackingMode.quantity
      : AssetTrackingMode.serialized;
}

extension AssetReturnPolicyX on AssetReturnPolicy {
  String get api => switch (this) {
    AssetReturnPolicy.required => 'required',
    AssetReturnPolicy.optional => 'optional',
    AssetReturnPolicy.nonReturnable => 'non_returnable',
  };

  String get label => switch (this) {
    AssetReturnPolicy.required => 'Return required',
    AssetReturnPolicy.optional => 'Return optional',
    AssetReturnPolicy.nonReturnable => 'Non-returnable',
  };

  static AssetReturnPolicy parse(Object? value) => switch (value?.toString()) {
    'optional' => AssetReturnPolicy.optional,
    'non_returnable' => AssetReturnPolicy.nonReturnable,
    _ => AssetReturnPolicy.required,
  };
}

extension AssetAcknowledgementPolicyX on AssetAcknowledgementPolicy {
  String get api => switch (this) {
    AssetAcknowledgementPolicy.required => 'required',
    AssetAcknowledgementPolicy.optional => 'optional',
    AssetAcknowledgementPolicy.notRequired => 'not_required',
  };

  String get label => switch (this) {
    AssetAcknowledgementPolicy.required => 'Required',
    AssetAcknowledgementPolicy.optional => 'Optional',
    AssetAcknowledgementPolicy.notRequired => 'Not required',
  };

  static AssetAcknowledgementPolicy parse(Object? value) =>
      switch (value?.toString()) {
        'optional' => AssetAcknowledgementPolicy.optional,
        'not_required' => AssetAcknowledgementPolicy.notRequired,
        _ => AssetAcknowledgementPolicy.required,
      };
}

extension AssetFieldScopeX on AssetFieldScope {
  String get api => switch (this) {
    AssetFieldScope.assetDetails => 'asset_details',
    AssetFieldScope.issue => 'issue_handover',
    AssetFieldScope.returnInspection => 'return_inspection',
    AssetFieldScope.incident => 'incident_replacement',
  };

  String get label => switch (this) {
    AssetFieldScope.assetDetails => 'Asset Details',
    AssetFieldScope.issue => 'Issue / Handover',
    AssetFieldScope.returnInspection => 'Return / Inspection',
    AssetFieldScope.incident => 'Incident / Replacement',
  };

  static AssetFieldScope parse(Object? value) => switch (value?.toString()) {
    'issue' || 'handover' || 'issue_handover' => AssetFieldScope.issue,
    'return' || 'return_inspection' => AssetFieldScope.returnInspection,
    'incident' ||
    'replacement' ||
    'incident_replacement' => AssetFieldScope.incident,
    _ => AssetFieldScope.assetDetails,
  };
}

extension AssetFieldTypeX on AssetFieldType {
  String get api => switch (this) {
    AssetFieldType.shortText => 'short_text',
    AssetFieldType.longText => 'long_text',
    AssetFieldType.integer => 'integer',
    AssetFieldType.decimal => 'decimal',
    AssetFieldType.currencyInr => 'currency_inr',
    AssetFieldType.yesNo => 'boolean',
    AssetFieldType.date => 'date',
    AssetFieldType.dateTime => 'datetime',
    AssetFieldType.singleSelect => 'single_select',
    AssetFieldType.multiSelect => 'multi_select',
    AssetFieldType.image => 'image',
    AssetFieldType.privateDocument => 'private_document',
  };

  String get label => switch (this) {
    AssetFieldType.shortText => 'Short text',
    AssetFieldType.longText => 'Long text',
    AssetFieldType.integer => 'Integer',
    AssetFieldType.decimal => 'Decimal',
    AssetFieldType.currencyInr => 'INR amount',
    AssetFieldType.yesNo => 'Yes / No',
    AssetFieldType.date => 'Date',
    AssetFieldType.dateTime => 'Date & time',
    AssetFieldType.singleSelect => 'Single select',
    AssetFieldType.multiSelect => 'Multi-select',
    AssetFieldType.image => 'Image',
    AssetFieldType.privateDocument => 'Private document',
  };

  bool get hasOptions =>
      this == AssetFieldType.singleSelect || this == AssetFieldType.multiSelect;

  bool get isFile =>
      this == AssetFieldType.image || this == AssetFieldType.privateDocument;

  bool get isNumeric =>
      this == AssetFieldType.integer ||
      this == AssetFieldType.decimal ||
      this == AssetFieldType.currencyInr;

  static AssetFieldType parse(Object? value) => switch (value?.toString()) {
    'long_text' => AssetFieldType.longText,
    'integer' => AssetFieldType.integer,
    'decimal' || 'number' => AssetFieldType.decimal,
    'currency_inr' || 'inr_amount' => AssetFieldType.currencyInr,
    'boolean' || 'yes_no' => AssetFieldType.yesNo,
    'date' => AssetFieldType.date,
    'datetime' || 'date_time' => AssetFieldType.dateTime,
    'single_select' || 'enum' => AssetFieldType.singleSelect,
    'multi_select' => AssetFieldType.multiSelect,
    'image' => AssetFieldType.image,
    'private_document' || 'document' => AssetFieldType.privateDocument,
    _ => AssetFieldType.shortText,
  };
}

extension AssetFieldVisibilityX on AssetFieldVisibility {
  String get api => switch (this) {
    AssetFieldVisibility.adminOnly => 'admin_only',
    AssetFieldVisibility.managerAdmin => 'manager_admin',
    AssetFieldVisibility.assignedEmployee => 'assigned_employee_manager_admin',
  };

  String get label => switch (this) {
    AssetFieldVisibility.adminOnly => 'Admin only',
    AssetFieldVisibility.managerAdmin => 'Manager and admin',
    AssetFieldVisibility.assignedEmployee =>
      'Assigned employee, manager and admin',
  };

  static AssetFieldVisibility parse(Object? value) => switch (value
      ?.toString()) {
    'manager_admin' || 'manager_and_admin' => AssetFieldVisibility.managerAdmin,
    'assigned_employee' ||
    'employee_manager_admin' ||
    'assigned_employee_manager_admin' => AssetFieldVisibility.assignedEmployee,
    _ => AssetFieldVisibility.adminOnly,
  };
}

extension AssetWorkspaceX on AssetWorkspace {
  String get api => switch (this) {
    AssetWorkspace.register => 'register',
    AssetWorkspace.assignments => 'assignments',
    AssetWorkspace.requests => 'requests',
    AssetWorkspace.types => 'types',
  };

  String get label => switch (this) {
    AssetWorkspace.register => 'Register',
    AssetWorkspace.assignments => 'Assignments',
    AssetWorkspace.requests => 'Requests',
    AssetWorkspace.types => 'Types & Fields',
  };

  static AssetWorkspace parse(Object? value) => switch (value?.toString()) {
    'assignments' => AssetWorkspace.assignments,
    'requests' => AssetWorkspace.requests,
    'types' => AssetWorkspace.types,
    _ => AssetWorkspace.register,
  };
}

class AssetFieldOption {
  const AssetFieldOption({
    required this.id,
    required this.label,
    this.definitionId,
    this.key,
    this.sortOrder = 0,
    this.isActive = true,
    this.isRetired = false,
  });

  final String id;
  final String label;
  final String? definitionId;
  final String? key;
  final int sortOrder;
  final bool isActive;
  final bool isRetired;

  factory AssetFieldOption.fromJson(Map<String, dynamic> json) =>
      AssetFieldOption(
        id: _string(
          json['stable_option_id'] ?? json['option_id'] ?? json['id'],
        ),
        label: _string(json['label']),
        definitionId: _nullableString(json['id']),
        key: _nullableString(json['option_key']),
        sortOrder: _int(json['sort_order']) ?? 0,
        isActive: json['is_active'] != false,
        isRetired: json['is_retired'] == true || json['retired_at'] != null,
      );

  Map<String, dynamic> toJson() => {
    if (id.isNotEmpty) 'stable_option_id': id,
    if ((key ?? '').isNotEmpty) 'option_key': key,
    'label': label.trim(),
    'sort_order': sortOrder,
    'is_active': isActive,
  };

  AssetFieldOption copyWith({
    String? id,
    String? label,
    String? definitionId,
    String? key,
    int? sortOrder,
    bool? isActive,
    bool? isRetired,
  }) => AssetFieldOption(
    id: id ?? this.id,
    label: label ?? this.label,
    definitionId: definitionId ?? this.definitionId,
    key: key ?? this.key,
    sortOrder: sortOrder ?? this.sortOrder,
    isActive: isActive ?? this.isActive,
    isRetired: isRetired ?? this.isRetired,
  );
}

class AssetFieldValidation {
  const AssetFieldValidation({
    this.required = false,
    this.defaultValue,
    this.minValue,
    this.maxValue,
    this.decimalPrecision,
    this.minLength,
    this.maxLength,
    this.format,
    this.uniqueScope,
    this.minChoices,
    this.maxChoices,
    this.allowedFileTypes = const [],
    this.maxFileSizeMb,
    this.maxFileCount,
  });

  final bool required;
  final Object? defaultValue;
  final num? minValue;
  final num? maxValue;
  final int? decimalPrecision;
  final int? minLength;
  final int? maxLength;
  final String? format;
  final String? uniqueScope;
  final int? minChoices;
  final int? maxChoices;
  final List<String> allowedFileTypes;
  final num? maxFileSizeMb;
  final int? maxFileCount;

  factory AssetFieldValidation.fromJson(Map<String, dynamic>? json) {
    final j = json ?? const <String, dynamic>{};
    return AssetFieldValidation(
      required: j['required'] == true,
      defaultValue: j['default_value'],
      minValue: _num(j['min_value']),
      maxValue: _num(j['max_value']),
      decimalPrecision: _int(j['decimal_precision']),
      minLength: _int(j['min_length']),
      maxLength: _int(j['max_length']),
      format: _nullableString(j['format']),
      uniqueScope: _nullableString(j['unique_scope']) == 'tenant'
          ? 'company'
          : _nullableString(j['unique_scope']),
      minChoices: _int(j['min_choices']),
      maxChoices: _int(j['max_choices']),
      allowedFileTypes: _stringList(j['file_types'] ?? j['allowed_file_types']),
      maxFileSizeMb: _num(j['max_file_size_mb']),
      maxFileCount: _int(j['max_files'] ?? j['max_file_count']),
    );
  }

  Map<String, dynamic> toJson() => {
    'required': required,
    if (defaultValue != null) 'default_value': defaultValue,
    if (minValue != null) 'min_value': minValue,
    if (maxValue != null) 'max_value': maxValue,
    if (decimalPrecision != null) 'decimal_precision': decimalPrecision,
    if (minLength != null) 'min_length': minLength,
    if (maxLength != null) 'max_length': maxLength,
    if ((format ?? '').isNotEmpty) 'format': format,
    if ((uniqueScope ?? '').isNotEmpty)
      'unique_scope': uniqueScope == 'tenant' ? 'company' : uniqueScope,
    if (minChoices != null) 'min_choices': minChoices,
    if (maxChoices != null) 'max_choices': maxChoices,
    if (allowedFileTypes.isNotEmpty) 'file_types': allowedFileTypes,
    if (maxFileSizeMb != null) 'max_file_size_mb': maxFileSizeMb,
    if (maxFileCount != null) 'max_files': maxFileCount,
  };

  AssetFieldValidation copyWith({
    bool? required,
    Object? defaultValue,
    bool clearDefaultValue = false,
    num? minValue,
    num? maxValue,
    int? decimalPrecision,
    int? minLength,
    int? maxLength,
    String? format,
    String? uniqueScope,
    int? minChoices,
    int? maxChoices,
    List<String>? allowedFileTypes,
    num? maxFileSizeMb,
    int? maxFileCount,
  }) => AssetFieldValidation(
    required: required ?? this.required,
    defaultValue: clearDefaultValue ? null : defaultValue ?? this.defaultValue,
    minValue: minValue ?? this.minValue,
    maxValue: maxValue ?? this.maxValue,
    decimalPrecision: decimalPrecision ?? this.decimalPrecision,
    minLength: minLength ?? this.minLength,
    maxLength: maxLength ?? this.maxLength,
    format: format ?? this.format,
    uniqueScope: uniqueScope ?? this.uniqueScope,
    minChoices: minChoices ?? this.minChoices,
    maxChoices: maxChoices ?? this.maxChoices,
    allowedFileTypes: allowedFileTypes ?? this.allowedFileTypes,
    maxFileSizeMb: maxFileSizeMb ?? this.maxFileSizeMb,
    maxFileCount: maxFileCount ?? this.maxFileCount,
  );
}

/// A structured conditional rule. [conditions] contain stable field IDs and
/// never executable code. Nested `all`/`any` groups are preserved in [raw].
class AssetConditionalRule {
  const AssetConditionalRule({
    this.mode = 'all',
    this.conditions = const [],
    this.raw = const {},
  });

  final String mode;
  final List<Map<String, dynamic>> conditions;
  final Map<String, dynamic> raw;

  bool get isEmpty => conditions.isEmpty && raw.isEmpty;

  factory AssetConditionalRule.fromJson(Map<String, dynamic>? json) {
    final j = json ?? const <String, dynamic>{};
    final show = j['show_when'];
    final require = j['require_when'] ?? j['required_when'];
    final group = show is Map
        ? Map<String, dynamic>.from(show)
        : require is Map
        ? Map<String, dynamic>.from(require)
        : j;
    final rawConditions =
        (group['conditions'] as List?) ??
        (group[(group['combinator'] ?? group['mode']) == 'any' ? 'any' : 'all']
            as List?) ??
        const [];
    return AssetConditionalRule(
      mode: (group['combinator'] ?? group['mode'])?.toString() == 'any'
          ? 'any'
          : 'all',
      conditions: rawConditions
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
      raw: Map<String, dynamic>.from(j),
    );
  }

  Map<String, dynamic> toJson() {
    if (raw.isNotEmpty && conditions.isEmpty) {
      return _canonicalConditional(raw);
    }
    return {'combinator': mode, 'conditions': conditions};
  }

  static Map<String, dynamic> _canonicalConditional(
    Map<String, dynamic> source,
  ) {
    Map<String, dynamic> canonicalGroup(Map group) {
      final result = Map<String, dynamic>.from(group)..remove('mode');
      result['combinator'] =
          (group['combinator'] ?? group['mode'])?.toString() == 'any'
          ? 'any'
          : 'all';
      return result;
    }

    final result = Map<String, dynamic>.from(source);
    for (final key in ['show_when', 'require_when', 'required_when']) {
      final group = source[key];
      if (group is! Map) continue;
      final canonicalKey = key == 'required_when' ? 'require_when' : key;
      result[canonicalKey] = canonicalGroup(group);
      if (canonicalKey != key) result.remove(key);
    }
    return result;
  }
}

class AssetFieldDefinition {
  const AssetFieldDefinition({
    required this.id,
    required this.key,
    required this.label,
    required this.scope,
    required this.type,
    this.definitionId,
    this.helpText,
    this.placeholder,
    this.validation = const AssetFieldValidation(),
    this.visibility = AssetFieldVisibility.adminOnly,
    this.conditionalRule,
    this.options = const [],
    this.sortOrder = 0,
    this.employeeInput = false,
    this.isActive = true,
    this.showInList = false,
    this.filterable = false,
    this.searchable = false,
    this.exportable = true,
  });

  final String id;
  final String key;
  final String label;
  final AssetFieldScope scope;
  final AssetFieldType type;
  final String? definitionId;
  final String? helpText;
  final String? placeholder;
  final AssetFieldValidation validation;
  final AssetFieldVisibility visibility;
  final AssetConditionalRule? conditionalRule;
  final List<AssetFieldOption> options;
  final int sortOrder;
  final bool employeeInput;
  final bool isActive;
  final bool showInList;
  final bool filterable;
  final bool searchable;
  final bool exportable;

  bool get required => validation.required;

  factory AssetFieldDefinition.fromJson(Map<String, dynamic> json) {
    final validation = json['validation'] is Map
        ? Map<String, dynamic>.from(json['validation'] as Map)
        : <String, dynamic>{};
    if (!validation.containsKey('required') && json['required'] != null) {
      validation['required'] = json['required'];
    }
    return AssetFieldDefinition(
      id: _string(json['stable_field_id'] ?? json['field_id'] ?? json['id']),
      key: _string(json['key'] ?? json['field_key']),
      label: _string(json['label']),
      scope: AssetFieldScopeX.parse(json['scope']),
      type: AssetFieldTypeX.parse(json['field_type'] ?? json['type']),
      definitionId: _nullableString(json['id']),
      helpText: _nullableString(json['help_text']),
      placeholder: _nullableString(json['placeholder']),
      validation: AssetFieldValidation.fromJson(validation),
      visibility: AssetFieldVisibilityX.parse(json['visibility']),
      conditionalRule: json['conditional_rule'] is Map
          ? AssetConditionalRule.fromJson(
              Map<String, dynamic>.from(json['conditional_rule'] as Map),
            )
          : null,
      options: ((json['options'] as List?) ?? const [])
          .whereType<Map>()
          .map((e) => AssetFieldOption.fromJson(Map<String, dynamic>.from(e)))
          .toList(),
      sortOrder: _int(json['sort_order']) ?? 0,
      employeeInput: json['employee_input'] == true,
      isActive: json['is_active'] != false,
      showInList: json['show_in_list'] == true,
      filterable: json['is_filterable'] == true || json['filterable'] == true,
      searchable: json['is_searchable'] == true || json['searchable'] == true,
      exportable: json['is_exportable'] != false && json['exportable'] != false,
    );
  }

  Map<String, dynamic> toJson() => {
    if (id.isNotEmpty) 'stable_field_id': id,
    if (key.isNotEmpty) 'field_key': key,
    'label': label.trim(),
    'scope': scope.api,
    'field_type': type.api,
    if ((helpText ?? '').trim().isNotEmpty) 'help_text': helpText!.trim(),
    if ((placeholder ?? '').trim().isNotEmpty)
      'placeholder': placeholder!.trim(),
    'validation': validation.toJson(),
    'visibility': visibility.api,
    if (conditionalRule != null && !conditionalRule!.isEmpty)
      'conditional_rule': conditionalRule!.toJson(),
    'options': options.map((e) => e.toJson()).toList(),
    'sort_order': sortOrder,
    'employee_input': employeeInput,
    'is_active': isActive,
    'show_in_list': showInList,
    'is_filterable': filterable,
    'is_searchable': searchable,
    'is_exportable': exportable,
  };

  AssetFieldDefinition copyWith({
    String? id,
    String? key,
    String? label,
    String? definitionId,
    AssetFieldScope? scope,
    AssetFieldType? type,
    String? helpText,
    String? placeholder,
    AssetFieldValidation? validation,
    AssetFieldVisibility? visibility,
    AssetConditionalRule? conditionalRule,
    bool clearConditionalRule = false,
    List<AssetFieldOption>? options,
    int? sortOrder,
    bool? employeeInput,
    bool? isActive,
    bool? showInList,
    bool? filterable,
    bool? searchable,
    bool? exportable,
  }) => AssetFieldDefinition(
    id: id ?? this.id,
    key: key ?? this.key,
    label: label ?? this.label,
    scope: scope ?? this.scope,
    type: type ?? this.type,
    definitionId: definitionId ?? this.definitionId,
    helpText: helpText ?? this.helpText,
    placeholder: placeholder ?? this.placeholder,
    validation: validation ?? this.validation,
    visibility: visibility ?? this.visibility,
    conditionalRule: clearConditionalRule
        ? null
        : conditionalRule ?? this.conditionalRule,
    options: options ?? this.options,
    sortOrder: sortOrder ?? this.sortOrder,
    employeeInput: employeeInput ?? this.employeeInput,
    isActive: isActive ?? this.isActive,
    showInList: showInList ?? this.showInList,
    filterable: filterable ?? this.filterable,
    searchable: searchable ?? this.searchable,
    exportable: exportable ?? this.exportable,
  );
}

class AssetSchemaVersion {
  const AssetSchemaVersion({
    required this.id,
    required this.assetTypeId,
    required this.revision,
    required this.status,
    this.fields = const [],
    this.createdAt,
    this.publishedAt,
  });

  final String id;
  final String assetTypeId;
  final int revision;
  final String status;
  final List<AssetFieldDefinition> fields;
  final DateTime? createdAt;
  final DateTime? publishedAt;

  bool get isDraft => status == 'draft';
  bool get isPublished => status == 'published';

  factory AssetSchemaVersion.fromJson(Map<String, dynamic> json) =>
      AssetSchemaVersion(
        id: _string(json['id'] ?? json['schema_version_id']),
        assetTypeId: _string(json['asset_type_id'] ?? json['type_id']),
        revision: _int(json['revision']) ?? 0,
        status: _string(json['status'], fallback: 'draft'),
        fields:
            ((json['fields'] as List?) ?? const [])
                .whereType<Map>()
                .map(
                  (e) => AssetFieldDefinition.fromJson(
                    Map<String, dynamic>.from(e),
                  ),
                )
                .toList()
              ..sort((a, b) => a.sortOrder.compareTo(b.sortOrder)),
        createdAt: _dateTime(json['created_at']),
        publishedAt: _dateTime(json['published_at']),
      );

  Map<String, dynamic> toJson() => {
    if (id.isNotEmpty) 'id': id,
    if (assetTypeId.isNotEmpty) 'asset_type_id': assetTypeId,
    'revision': revision,
    'status': status,
    'fields': fields.map((e) => e.toJson()).toList(),
  };
}

class AssetType {
  const AssetType({
    required this.id,
    required this.name,
    required this.code,
    required this.trackingMode,
    required this.returnPolicy,
    this.codePrefix,
    this.acknowledgementPolicy = AssetAcknowledgementPolicy.required,
    this.isActive = true,
    this.currentPublishedVersionId,
    this.currentPublishedRevision,
    this.draftRevision,
    this.schema,
    this.assetCount = 0,
    this.availableQuantity = 0,
    this.updatedAt,
  });

  final String id;
  final String name;
  final String code;
  final AssetTrackingMode trackingMode;
  final AssetReturnPolicy returnPolicy;
  final String? codePrefix;
  final AssetAcknowledgementPolicy acknowledgementPolicy;
  final bool isActive;
  final String? currentPublishedVersionId;
  final int? currentPublishedRevision;
  final int? draftRevision;
  final AssetSchemaVersion? schema;
  final int assetCount;
  final num availableQuantity;
  final DateTime? updatedAt;

  bool get acknowledgementRequired =>
      acknowledgementPolicy != AssetAcknowledgementPolicy.notRequired;

  factory AssetType.fromJson(Map<String, dynamic> json) => AssetType(
    id: _string(json['id']),
    name: _string(json['name']),
    code: _string(json['code'] ?? json['type_code']),
    trackingMode: AssetTrackingModeX.parse(json['tracking_mode']),
    returnPolicy: AssetReturnPolicyX.parse(json['return_policy']),
    codePrefix: _nullableString(json['code_prefix']),
    acknowledgementPolicy: AssetAcknowledgementPolicyX.parse(
      json['acknowledgement_policy'] ??
          (json['acknowledgement_required'] == false
              ? 'not_required'
              : 'required'),
    ),
    isActive: json['is_active'] != false,
    currentPublishedVersionId: _nullableString(
      json['current_published_version_id'] ?? json['current_schema_version_id'],
    ),
    currentPublishedRevision: _int(
      json['current_published_revision'] ??
          json['published_revision'] ??
          json['current_published_version'],
    ),
    draftRevision: _int(json['draft_revision'] ?? json['revision']),
    schema: json['schema'] is Map
        ? AssetSchemaVersion.fromJson(
            Map<String, dynamic>.from(json['schema'] as Map),
          )
        : null,
    assetCount: _int(json['asset_count']) ?? 0,
    availableQuantity: _num(json['available_quantity']) ?? 0,
    updatedAt: _dateTime(json['updated_at']),
  );

  Map<String, dynamic> toDraftJson({List<AssetFieldDefinition>? fields}) => {
    'name': name.trim(),
    'code': code.trim(),
    'tracking_mode': trackingMode.api,
    'return_policy': returnPolicy.api,
    if ((codePrefix ?? '').trim().isNotEmpty) 'code_prefix': codePrefix!.trim(),
    'acknowledgement_policy': acknowledgementPolicy.api,
    if (fields != null) 'fields': fields.map((e) => e.toJson()).toList(),
  };
}

/// Response envelope for `GET /v1/asset-types/:id/schema`.
///
/// A draft read deliberately returns `schema: null` after publish. The projected
/// [type] remains useful because it carries the live optimistic-concurrency
/// revision, while a real draft projects its unpublished type configuration.
class AssetTypeSchemaEnvelope {
  const AssetTypeSchemaEnvelope({
    required this.type,
    this.liveType,
    this.schema,
  });

  final AssetType type;
  final AssetType? liveType;
  final AssetSchemaVersion? schema;

  factory AssetTypeSchemaEnvelope.fromJson(Map<String, dynamic> json) =>
      AssetTypeSchemaEnvelope(
        type: AssetType.fromJson(_objectMap(json['type'])),
        liveType: json['live_type'] is Map
            ? AssetType.fromJson(_objectMap(json['live_type']))
            : null,
        schema: json['schema'] is Map
            ? AssetSchemaVersion.fromJson(_objectMap(json['schema']))
            : null,
      );
}

class AssetMetrics {
  const AssetMetrics({
    this.availableUnits = 0,
    this.activeAssignments = 0,
    this.pendingAcknowledgements = 0,
    this.openRequests = 0,
  });

  final num availableUnits;
  final int activeAssignments;
  final int pendingAcknowledgements;
  final int openRequests;

  factory AssetMetrics.fromJson(Map<String, dynamic> json) => AssetMetrics(
    availableUnits: _num(json['available_units']) ?? 0,
    activeAssignments: _int(json['active_assignments']) ?? 0,
    pendingAcknowledgements: _int(json['pending_acknowledgements']) ?? 0,
    openRequests: _int(json['open_requests']) ?? 0,
  );
}

class AssetRecord {
  const AssetRecord({
    required this.id,
    required this.assetCode,
    required this.assetTypeId,
    required this.assetTypeName,
    required this.trackingMode,
    this.branchId,
    this.branchName,
    this.location,
    this.schemaVersionId,
    this.schema,
    this.operationalStatus = 'active',
    this.revision = 0,
    this.onHandQuantity = 0,
    this.assignedQuantity = 0,
    this.availableQuantity = 0,
    this.fieldValues = const {},
    this.updatedAt,
  });

  final String id;
  final String assetCode;
  final String assetTypeId;
  final String assetTypeName;
  final AssetTrackingMode trackingMode;
  final String? branchId;
  final String? branchName;
  final String? location;
  final String? schemaVersionId;
  final AssetSchemaVersion? schema;
  final String operationalStatus;
  final int revision;
  final num onHandQuantity;
  final num assignedQuantity;
  final num availableQuantity;
  final Map<String, Object?> fieldValues;
  final DateTime? updatedAt;

  bool get isSerialized => trackingMode == AssetTrackingMode.serialized;
  bool get isAvailable => availableQuantity > 0;

  factory AssetRecord.fromJson(Map<String, dynamic> json) => AssetRecord(
    id: _string(json['id']),
    assetCode: _string(json['asset_code'] ?? json['code']),
    assetTypeId: _string(json['asset_type_id'] ?? json['type_id']),
    assetTypeName: _string(
      json['asset_type_name'] ?? json['type_name'],
      fallback: 'Asset',
    ),
    trackingMode: AssetTrackingModeX.parse(json['tracking_mode']),
    branchId: _nullableString(json['branch_id']),
    branchName: _nullableString(json['branch_name']),
    location: _nullableString(json['location']),
    schemaVersionId: _nullableString(json['schema_version_id']),
    schema: json['schema'] is Map
        ? AssetSchemaVersion.fromJson(
            Map<String, dynamic>.from(json['schema'] as Map),
          )
        : null,
    operationalStatus: _string(
      json['operational_status'] ?? json['status'],
      fallback: 'active',
    ),
    revision: _int(json['revision']) ?? 0,
    onHandQuantity: _num(json['on_hand_quantity'] ?? json['on_hand']) ?? 0,
    assignedQuantity: _num(json['assigned_quantity']) ?? 0,
    availableQuantity:
        _num(json['available_quantity'] ?? json['availability']) ?? 0,
    fieldValues: _objectMap(
      json['field_values'] ??
          json['custom_field_values'] ??
          json['custom_values'] ??
          json['values'],
    ),
    updatedAt: _dateTime(json['updated_at']),
  );
}

class AssetAssignment {
  const AssetAssignment({
    required this.id,
    required this.assetId,
    required this.assetCode,
    required this.assetTypeId,
    required this.assetTypeName,
    required this.employeeId,
    required this.employeeName,
    this.employeeCode,
    this.branchName,
    this.status = 'pending_acknowledgement',
    this.acknowledgementState = 'pending',
    this.quantity = 1,
    this.returnPolicy = AssetReturnPolicy.required,
    this.issueDate,
    this.expectedReturnDate,
    this.acknowledgedAt,
    this.closedAt,
    this.closureReason,
    this.schemaVersionId,
    this.schema,
    this.fieldValues = const {},
    this.assetFieldValues = const {},
    this.revision = 0,
    this.assetRevision = 0,
  });

  final String id;
  final String assetId;
  final String assetCode;
  final String assetTypeId;
  final String assetTypeName;
  final String employeeId;
  final String employeeName;
  final String? employeeCode;
  final String? branchName;
  final String status;
  final String acknowledgementState;
  final num quantity;
  final AssetReturnPolicy returnPolicy;
  final DateTime? issueDate;
  final DateTime? expectedReturnDate;
  final DateTime? acknowledgedAt;
  final DateTime? closedAt;
  final String? closureReason;
  final String? schemaVersionId;
  final AssetSchemaVersion? schema;
  final Map<String, Object?> fieldValues;
  final Map<String, Object?> assetFieldValues;
  final int revision;
  final int assetRevision;

  bool get acknowledgementPending =>
      status == 'pending_acknowledgement' || acknowledgementState == 'pending';
  bool get isOpen => status != 'closed';

  factory AssetAssignment.fromJson(Map<String, dynamic> json) =>
      AssetAssignment(
        id: _string(json['id']),
        assetId: _string(json['asset_id'] ?? json['asset_record_id']),
        assetCode: _string(json['asset_code']),
        assetTypeId: _string(json['asset_type_id'] ?? json['type_id']),
        assetTypeName: _string(
          json['asset_type_name'] ?? json['type_name'],
          fallback: 'Asset',
        ),
        employeeId: _string(json['employee_id'] ?? json['user_id']),
        employeeName: _string(
          json['employee_name'] ??
              json['employee_name_snapshot'] ??
              json['user_name'],
          fallback: 'Employee',
        ),
        employeeCode: _nullableString(
          json['employee_code'] ?? json['employee_code_snapshot'],
        ),
        branchName: _nullableString(
          json['employee_branch_name'] ??
              json['branch_name'] ??
              json['branch_name_snapshot'],
        ),
        status: _string(json['status'], fallback: 'pending_acknowledgement'),
        acknowledgementState: _string(
          json['acknowledgement_state'],
          fallback: 'pending',
        ),
        quantity: _num(json['quantity']) ?? 1,
        returnPolicy: AssetReturnPolicyX.parse(json['return_policy']),
        issueDate: _dateTime(json['issue_date'] ?? json['issued_at']),
        expectedReturnDate: _dateTime(json['expected_return_date']),
        acknowledgedAt: _dateTime(json['acknowledged_at']),
        closedAt: _dateTime(json['closed_at']),
        closureReason: _nullableString(json['closure_reason']),
        schemaVersionId: _nullableString(json['schema_version_id']),
        schema: json['schema'] is Map
            ? AssetSchemaVersion.fromJson(
                Map<String, dynamic>.from(json['schema'] as Map),
              )
            : null,
        fieldValues: _objectMap(
          json['field_values'] ?? json['custom_values'] ?? json['values'],
        ),
        assetFieldValues: _objectMap(json['asset_field_values']),
        revision: _int(json['revision']) ?? 0,
        assetRevision: _int(json['asset_revision']) ?? 0,
      );
}

class AssetRequest {
  const AssetRequest({
    required this.id,
    required this.requestType,
    required this.status,
    required this.employeeId,
    required this.employeeName,
    this.employeeCode,
    this.branchName,
    this.assignmentId,
    this.assetId,
    this.assetCode,
    this.assetTypeId,
    this.assetTypeName,
    this.decisionReason,
    this.schemaVersionId,
    this.schema,
    this.fieldValues = const {},
    this.createdAt,
    this.decidedAt,
    this.fulfilledAt,
    this.revision = 0,
  });

  final String id;
  final String requestType;
  final String status;
  final String employeeId;
  final String employeeName;
  final String? employeeCode;
  final String? branchName;
  final String? assignmentId;
  final String? assetId;
  final String? assetCode;
  final String? assetTypeId;
  final String? assetTypeName;
  final String? decisionReason;
  final String? schemaVersionId;
  final AssetSchemaVersion? schema;
  final Map<String, Object?> fieldValues;
  final DateTime? createdAt;
  final DateTime? decidedAt;
  final DateTime? fulfilledAt;
  final int revision;

  bool get isOpen => status == 'pending' || status == 'approved';

  factory AssetRequest.fromJson(Map<String, dynamic> json) => AssetRequest(
    id: _string(json['id']),
    requestType: _string(json['request_type'] ?? json['type']),
    status: _string(json['status'], fallback: 'pending'),
    employeeId: _string(json['employee_id'] ?? json['user_id']),
    employeeName: _string(
      json['employee_name'] ??
          json['employee_name_snapshot'] ??
          json['user_name'],
      fallback: 'Employee',
    ),
    employeeCode: _nullableString(
      json['employee_code'] ?? json['employee_code_snapshot'],
    ),
    branchName: _nullableString(
      json['branch_name'] ?? json['branch_name_snapshot'],
    ),
    assignmentId: _nullableString(json['assignment_id']),
    assetId: _nullableString(json['asset_id'] ?? json['asset_record_id']),
    assetCode: _nullableString(json['asset_code']),
    assetTypeId: _nullableString(json['asset_type_id'] ?? json['type_id']),
    assetTypeName: _nullableString(json['asset_type_name']),
    decisionReason: _nullableString(json['decision_reason']),
    schemaVersionId: _nullableString(json['schema_version_id']),
    schema: json['schema'] is Map
        ? AssetSchemaVersion.fromJson(
            Map<String, dynamic>.from(json['schema'] as Map),
          )
        : null,
    fieldValues: _objectMap(
      json['field_values'] ?? json['custom_values'] ?? json['values'],
    ),
    createdAt: _dateTime(json['created_at']),
    decidedAt: _dateTime(json['decided_at']),
    fulfilledAt: _dateTime(json['fulfilled_at']),
    revision: _int(json['revision']) ?? 0,
  );
}

class AssetRecovery {
  const AssetRecovery({
    required this.id,
    required this.employeeId,
    required this.status,
    this.proposedAmount,
    this.outstandingAmount,
    this.assignmentId,
    this.assetCode,
    this.reasonCategory,
    this.employeeResponse,
    this.revision = 0,
    this.proposedAt,
    this.decidedAt,
  });

  final String id;
  final String employeeId;
  final String? assignmentId;
  final String? assetCode;
  final String status;
  final String? proposedAmount;
  final String? outstandingAmount;
  final String? reasonCategory;
  final String? employeeResponse;
  final int revision;
  final DateTime? proposedAt;
  final DateTime? decidedAt;

  factory AssetRecovery.fromJson(Map<String, dynamic> json) => AssetRecovery(
    id: _string(json['id']),
    employeeId: _string(json['employee_id'] ?? json['user_id']),
    assignmentId: _nullableString(json['assignment_id']),
    assetCode: _nullableString(json['asset_code']),
    status: _string(json['status'], fallback: 'proposed'),
    proposedAmount: _nullableMoneyString(
      json['proposed_amount'] ?? json['amount'],
    ),
    outstandingAmount: _nullableMoneyString(
      json['outstanding_amount'] ?? json['amount'],
    ),
    reasonCategory: _nullableString(json['reason_category'] ?? json['reason']),
    employeeResponse: _nullableString(json['employee_response']),
    revision: _int(json['revision']) ?? 0,
    proposedAt: _dateTime(json['proposed_at'] ?? json['created_at']),
    decidedAt: _dateTime(json['decided_at']),
  );
}

class AssetTimelineEvent {
  const AssetTimelineEvent({
    required this.id,
    required this.eventType,
    this.assignmentId,
    this.status,
    this.reasonCategory,
    this.actorName,
    this.occurredAt,
  });

  final String id;
  final String eventType;
  final String? assignmentId;
  final String? status;
  final String? reasonCategory;
  final String? actorName;
  final DateTime? occurredAt;

  factory AssetTimelineEvent.fromJson(Map<String, dynamic> json) =>
      AssetTimelineEvent(
        id: _string(json['id']),
        eventType: _string(json['event_type'] ?? json['type']),
        assignmentId: _nullableString(json['assignment_id']),
        status: _nullableString(
          json['status'] ??
              (json['payload'] is Map
                  ? (json['payload'] as Map)['status']
                  : null),
        ),
        reasonCategory: _nullableString(
          json['reason_category'] ??
              (json['payload'] is Map
                  ? (json['payload'] as Map)['reason_category']
                  : null),
        ),
        actorName: _nullableString(json['actor_name']),
        occurredAt: _dateTime(json['occurred_at'] ?? json['created_at']),
      );
}

class AssetAttachmentValue {
  const AssetAttachmentValue({
    required this.id,
    required this.fileName,
    required this.contentType,
    required this.sizeBytes,
    this.downloadUrl,
  });

  final String id;
  final String fileName;
  final String contentType;
  final int sizeBytes;
  final String? downloadUrl;

  factory AssetAttachmentValue.fromJson(Map<String, dynamic> json) =>
      AssetAttachmentValue(
        id: _string(json['id'] ?? json['attachment_id']),
        fileName: _string(json['file_name'] ?? json['name']),
        contentType: _string(
          json['content_type'],
          fallback: 'application/octet-stream',
        ),
        sizeBytes: _int(json['size_bytes']) ?? 0,
        downloadUrl: _nullableString(json['download_url']),
      );

  Map<String, dynamic> toJson() => {
    'id': id,
    'file_name': fileName,
    'content_type': contentType,
    'size_bytes': sizeBytes,
  };
}

class AssetPublishImpact {
  const AssetPublishImpact({
    this.recordsNeedingReview = 0,
    this.usedOptionsRetiring = 0,
    this.validationConflicts = const [],
    this.expectedRevision = 0,
  });

  final int recordsNeedingReview;
  final int usedOptionsRetiring;
  final List<String> validationConflicts;
  final int expectedRevision;

  bool get hasBlockingConflicts => validationConflicts.isNotEmpty;

  factory AssetPublishImpact.fromJson(Map<String, dynamic> json) =>
      AssetPublishImpact(
        recordsNeedingReview: _int(json['records_needing_review']) ?? 0,
        usedOptionsRetiring: _int(json['used_options_retiring']) ?? 0,
        validationConflicts: _stringList(json['validation_conflicts']),
        expectedRevision: _int(json['expected_revision']) ?? 0,
      );
}

/// One authoritative choice returned by an Asset registry filter-options API.
///
/// Asset/branch rows use `id` + `name`, while fixed catalogues use `value` +
/// `label`. Normalising both here keeps every desktop header and compact FAB on
/// the exact same stable value/label pair.
class AssetFilterOption {
  const AssetFilterOption({required this.value, required this.label});

  final String value;
  final String label;

  factory AssetFilterOption.fromJson(Map<String, dynamic> json) =>
      AssetFilterOption(
        value: _string(json['value'] ?? json['id']),
        label: _string(json['label'] ?? json['name']),
      );
}

/// Complete role-scoped catalogues for one Asset Management workspace.
///
/// The server derives these independently from the visible 50-row page. Lists
/// not used by a particular workspace remain empty.
class AssetFilterCatalog {
  const AssetFilterCatalog({
    this.assetTypes = const [],
    this.branches = const [],
    this.trackingModes = const [],
    this.operationalStatuses = const [],
    this.statuses = const [],
    this.requestTypes = const [],
  });

  final List<AssetFilterOption> assetTypes;
  final List<AssetFilterOption> branches;
  final List<AssetFilterOption> trackingModes;
  final List<AssetFilterOption> operationalStatuses;
  final List<AssetFilterOption> statuses;
  final List<AssetFilterOption> requestTypes;

  factory AssetFilterCatalog.fromJson(Map<String, dynamic> json) =>
      AssetFilterCatalog(
        assetTypes: _filterOptions(json['asset_types']),
        branches: _filterOptions(json['branches']),
        trackingModes: _filterOptions(json['tracking_modes']),
        operationalStatuses: _filterOptions(json['operational_statuses']),
        statuses: _filterOptions(json['statuses']),
        requestTypes: _filterOptions(json['request_types']),
      );
}

class AssetPage<T> {
  const AssetPage({
    required this.data,
    required this.page,
    required this.limit,
    required this.total,
    this.customColumns = const [],
  });

  final List<T> data;
  final int page;
  final int limit;
  final int total;
  final List<AssetFieldDefinition> customColumns;

  factory AssetPage.fromJson(
    Map<String, dynamic> json,
    T Function(Map<String, dynamic>) parse,
  ) {
    final rows = ((json['data'] as List?) ?? const [])
        .whereType<Map>()
        .map((e) => parse(Map<String, dynamic>.from(e)))
        .toList();
    return AssetPage<T>(
      data: rows,
      page: _int(json['page']) ?? 1,
      limit: _int(json['limit']) ?? 50,
      total: _int(json['total']) ?? rows.length,
      customColumns: ((json['custom_columns'] as List?) ?? const [])
          .whereType<Map>()
          .map(
            (column) => AssetFieldDefinition.fromJson(
              Map<String, dynamic>.from(column),
            ),
          )
          .toList(),
    );
  }
}

List<AssetFilterOption> _filterOptions(Object? value) =>
    ((value as List?) ?? const [])
        .whereType<Map>()
        .map(
          (option) =>
              AssetFilterOption.fromJson(Map<String, dynamic>.from(option)),
        )
        .where((option) => option.value.isNotEmpty && option.label.isNotEmpty)
        .toList();

int? _int(Object? value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  final raw = value?.toString() ?? '';
  return int.tryParse(raw) ?? double.tryParse(raw)?.toInt();
}

num? _num(Object? value) {
  if (value is num) return value;
  return num.tryParse(value?.toString() ?? '');
}

String _string(Object? value, {String fallback = ''}) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? fallback : text;
}

String? _nullableString(Object? value) {
  final text = value?.toString().trim() ?? '';
  return text.isEmpty ? null : text;
}

DateTime? _dateTime(Object? value) =>
    value is DateTime ? value : DateTime.tryParse(value?.toString() ?? '');

List<String> _stringList(Object? value) => value is List
    ? value.map((e) => e.toString()).where((e) => e.isNotEmpty).toList()
    : const [];

Map<String, Object?> _objectMap(Object? value) {
  if (value is Map) return Map<String, Object?>.from(value);
  if (value is List) {
    final normalized = <String, Object?>{};
    for (final item in value.whereType<Map>()) {
      final fieldId = _string(
        item['field_id'] ?? item['stable_field_id'] ?? item['id'],
      );
      if (fieldId.isEmpty) continue;
      normalized[fieldId] = item.containsKey('value') ? item['value'] : item;
    }
    return normalized;
  }
  return const <String, Object?>{};
}

String _moneyString(Object? value) {
  final number = _num(value) ?? 0;
  return number.toStringAsFixed(2);
}

String? _nullableMoneyString(Object? value) {
  if (value == null || value.toString().trim().isEmpty) return null;
  return _moneyString(value);
}
