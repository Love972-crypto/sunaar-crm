import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/hrms_clay.dart';
import '../core/responsive.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../services/asset_api.dart';
import 'app_button.dart';
import 'app_confirm.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'asset_ui.dart';
import 'brand_loading_view.dart';
import 'dynamic_schema_field.dart';
import 'empty_state.dart';
import 'form_section.dart';

Future<bool?> showAssetTypeBuilder(
  BuildContext context, {
  AssetType? assetType,
}) => showAppSideSheet<bool>(
  context,
  child: AssetTypeBuilderSheet(assetType: assetType),
);

/// Draft -> preview -> publish editor for versioned asset schemas.
class AssetTypeBuilderSheet extends StatefulWidget {
  const AssetTypeBuilderSheet({super.key, this.assetType});

  final AssetType? assetType;

  @override
  State<AssetTypeBuilderSheet> createState() => _AssetTypeBuilderSheetState();
}

class _AssetTypeBuilderSheetState extends State<AssetTypeBuilderSheet> {
  final _name = TextEditingController();
  final _code = TextEditingController();
  final _prefix = TextEditingController();
  String? _typeId;
  String? _starterTemplate;
  AssetTrackingMode _tracking = AssetTrackingMode.serialized;
  AssetReturnPolicy _returnPolicy = AssetReturnPolicy.required;
  AssetAcknowledgementPolicy _acknowledgementPolicy =
      AssetAcknowledgementPolicy.required;
  List<AssetFieldDefinition> _fields = [];
  Set<String> _publishedFieldIds = {};
  int _revision = 0;
  bool _loading = true;
  bool _saving = false;
  bool _publishing = false;
  bool _dirty = false;
  bool _closing = false;
  String? _error;
  Map<String, String> _serverFieldErrors = {};

  @override
  void initState() {
    super.initState();
    final type = widget.assetType;
    _typeId = type?.id;
    _name.text = type?.name ?? '';
    _code.text = type?.code ?? '';
    _prefix.text = type?.codePrefix ?? '';
    _tracking = type?.trackingMode ?? AssetTrackingMode.serialized;
    _returnPolicy = type?.returnPolicy ?? AssetReturnPolicy.required;
    _acknowledgementPolicy =
        type?.acknowledgementPolicy ?? AssetAcknowledgementPolicy.required;
    for (final controller in [_name, _code, _prefix]) {
      controller.addListener(_markDirty);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    for (final controller in [_name, _code, _prefix]) {
      controller
        ..removeListener(_markDirty)
        ..dispose();
    }
    super.dispose();
  }

  void _markDirty() {
    if (!_loading && !_dirty && mounted) setState(() => _dirty = true);
  }

  Future<void> _load() async {
    final id = _typeId;
    if (id == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<AssetApi>();
      final draftEnvelope = await api.getTypeSchemaEnvelope(id, mode: 'draft');
      AssetTypeSchemaEnvelope? publishedEnvelope;
      try {
        publishedEnvelope = await api.getTypeSchemaEnvelope(
          id,
          mode: 'published',
        );
      } catch (_) {
        publishedEnvelope = null;
      }
      if (!mounted) return;
      final draft = draftEnvelope.schema;
      final published = publishedEnvelope?.schema;
      final seedSchema = draft ?? published;
      final projectedType = draft == null && publishedEnvelope != null
          ? publishedEnvelope.type
          : draftEnvelope.type;
      _name.text = projectedType.name;
      _code.text = projectedType.code;
      _prefix.text = projectedType.codePrefix ?? '';
      setState(() {
        _tracking = projectedType.trackingMode;
        _returnPolicy = projectedType.returnPolicy;
        _acknowledgementPolicy = projectedType.acknowledgementPolicy;
        _fields = [...?seedSchema?.fields];
        _revision =
            draftEnvelope.type.draftRevision ??
            draftEnvelope.liveType?.draftRevision ??
            projectedType.draftRevision ??
            seedSchema?.revision ??
            0;
        _publishedFieldIds = {
          for (final field
              in published?.fields ?? const <AssetFieldDefinition>[])
            field.id,
        };
        _loading = false;
        _dirty = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this asset type draft. Please retry.';
      });
    }
  }

  Future<bool> _save() async {
    if (_name.text.trim().isEmpty || _code.text.trim().isEmpty) {
      AppSnack.error(context, 'Type name and type code are required.');
      return false;
    }
    setState(() {
      _saving = true;
      _serverFieldErrors = {};
    });
    try {
      final api = context.read<AssetApi>();
      if (_typeId == null) {
        final pendingFields = [..._fields];
        final created = await api.createType(
          name: _name.text,
          code: _code.text,
          trackingMode: _tracking,
          returnPolicy: _returnPolicy,
          codePrefix: _prefix.text,
          acknowledgementPolicy: _acknowledgementPolicy,
          starterTemplate: _starterTemplate,
        );
        _typeId = created.id;
        final createdEnvelope = await api.getTypeSchemaEnvelope(
          created.id,
          mode: 'draft',
        );
        var draft = createdEnvelope.schema;
        if (draft == null) {
          throw StateError('Created asset type has no editable draft.');
        }
        if (pendingFields.isNotEmpty) {
          draft = await api.saveTypeDraft(
            created.id,
            expectedRevision:
                createdEnvelope.type.draftRevision ?? draft.revision,
            name: _name.text,
            code: _code.text,
            trackingMode: _tracking,
            returnPolicy: _returnPolicy,
            acknowledgementPolicy: _acknowledgementPolicy,
            codePrefix: _prefix.text,
            fields: pendingFields,
          );
        }
        if (!mounted) return false;
        final resolvedDraft = draft;
        setState(() {
          _fields = resolvedDraft.fields;
          _revision = resolvedDraft.revision;
          _dirty = false;
        });
      } else {
        final draft = await api.saveTypeDraft(
          _typeId!,
          expectedRevision: _revision,
          name: _name.text,
          code: _code.text,
          trackingMode: _tracking,
          returnPolicy: _returnPolicy,
          acknowledgementPolicy: _acknowledgementPolicy,
          codePrefix: _prefix.text,
          fields: _orderedFields(),
        );
        if (!mounted) return false;
        setState(() {
          _fields = draft.fields;
          _revision = draft.revision;
          _dirty = false;
        });
      }
      if (mounted) AppSnack.success(context, 'Asset type draft saved.');
      return true;
    } on DioException catch (error) {
      if (!mounted) return false;
      final code = AssetApi.errorCode(error);
      setState(() => _serverFieldErrors = AssetApi.fieldErrorsFrom(error));
      AppSnack.error(
        context,
        code == 'schema_revision_conflict'
            ? 'Another editor changed this draft. Reload before saving.'
            : 'Could not save the asset type draft.',
      );
      return false;
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not save the asset type draft.');
      }
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _previewAndPublish() async {
    if (_dirty || _typeId == null) {
      final saved = await _save();
      if (!saved || !mounted) return;
    }
    setState(() => _publishing = true);
    try {
      final api = context.read<AssetApi>();
      final impact = await api.previewTypePublish(
        _typeId!,
        expectedRevision: _revision,
      );
      if (!mounted) return;
      final confirmed = await showAppFormDialog<bool>(
        context,
        child: _PublishImpactDialog(impact: impact),
      );
      if (confirmed != true || !mounted) return;
      final published = await api.publishType(
        _typeId!,
        expectedRevision: _revision,
      );
      if (!mounted) return;
      setState(() {
        _revision = published.revision;
        _publishedFieldIds = {for (final field in published.fields) field.id};
        _dirty = false;
      });
      AppSnack.success(context, 'Asset type schema published.');
      Navigator.of(context).pop(true);
    } on DioException catch (error) {
      if (!mounted) return;
      AppSnack.error(
        context,
        AssetApi.errorCode(error) == 'schema_revision_conflict'
            ? 'This draft changed after preview. Reload and review it again.'
            : 'Could not publish this schema. Review the conflicts and retry.',
      );
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not publish this schema.');
    } finally {
      if (mounted) setState(() => _publishing = false);
    }
  }

  List<AssetFieldDefinition> _orderedFields() {
    var index = 0;
    return [
      for (final scope in AssetFieldScope.values)
        for (final field in _fields.where((field) => field.scope == scope))
          field.copyWith(sortOrder: index++),
    ];
  }

  Future<void> _close() async {
    if (_closing || _saving || _publishing) return;
    _closing = true;
    try {
      if (_dirty) {
        final result = await showAppConfirm(
          context,
          title: 'Discard unsaved draft changes?',
          message: 'Changes made since the last draft save will be lost.',
          confirmLabel: 'Discard changes',
          danger: true,
          icon: Icons.warning_amber_rounded,
        );
        if (!result.confirmed || !mounted) return;
        setState(() => _dirty = false);

        // PopScope publishes its new canPop value during the next rebuild.
        // Yield one frame so a confirmed discard cannot re-enter _close with
        // the route's stale doNotPop disposition and starve Flutter Web.
        await WidgetsBinding.instance.endOfFrame;
      }
      if (mounted) Navigator.of(context).pop();
    } finally {
      _closing = false;
    }
  }

  Future<void> _editField(
    AssetFieldDefinition? field,
    AssetFieldScope scope,
  ) async {
    final sameScope = _fields.where((item) => item.scope == scope).toList();
    final position = field == null
        ? sameScope.length
        : sameScope.indexOf(field);
    final earlier = position <= 0
        ? const <AssetFieldDefinition>[]
        : sameScope.sublist(0, position);
    final updated = await showAppSideSheet<AssetFieldDefinition>(
      context,
      barrierColor: Colors.transparent,
      child: AssetFieldEditorSheet(
        initial: field,
        initialScope: scope,
        earlierFields: earlier,
        immutable: field != null && _publishedFieldIds.contains(field.id),
      ),
    );
    if (updated == null || !mounted) return;
    setState(() {
      if (field == null) {
        _fields.add(updated.copyWith(sortOrder: _fields.length));
      } else {
        final index = _fields.indexOf(field);
        _fields[index] = updated.copyWith(sortOrder: field.sortOrder);
      }
      _dirty = true;
      _serverFieldErrors.remove(updated.id);
    });
  }

  void _retireField(AssetFieldDefinition field) {
    setState(() {
      final index = _fields.indexOf(field);
      if (_publishedFieldIds.contains(field.id)) {
        _fields[index] = field.copyWith(isActive: false);
      } else {
        _fields.removeAt(index);
      }
      _dirty = true;
    });
  }

  void _reorder(AssetFieldScope scope, int oldIndex, int newIndex) {
    final scoped = _fields.where((field) => field.scope == scope).toList();
    final moved = scoped.removeAt(oldIndex);
    scoped.insert(newIndex, moved);
    setState(() {
      var local = 0;
      _fields = [
        for (final field in _fields)
          if (field.scope == scope)
            scoped[local++].copyWith(sortOrder: local - 1)
          else
            field,
      ];
      _dirty = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_dirty && !_saving && !_publishing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: AppSideSheetScaffold(
        title: widget.assetType == null ? 'Create asset type' : 'Type Builder',
        onClose: _close,
        bottomNavigationBar: _loading || _error != null
            ? null
            : Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Row(
                  children: [
                    Expanded(
                      child: AppButton(
                        label: 'Save draft',
                        icon: Icons.save_outlined,
                        variant: AppButtonVariant.secondary,
                        loading: _saving,
                        keepLabelOnMobile: true,
                        onPressed: _saving || _publishing ? null : _save,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: AppButton(
                        label: 'Preview & publish',
                        icon: Icons.publish_outlined,
                        loading: _publishing,
                        keepLabelOnMobile: true,
                        onPressed: _saving || _publishing
                            ? null
                            : _previewAndPublish,
                      ),
                    ),
                  ],
                ),
              ),
        body: _body(),
      ),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Asset type draft could not load',
          message: _error!,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.xxl + MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        FormSection(
          title: 'Basics and tracking policy',
          icon: Icons.tune_outlined,
          children: [
            AppTextField(
              controller: _name,
              label: 'Type name *',
              icon: Icons.category_outlined,
              errorText: _serverFieldErrors['name'],
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _code,
              label: 'Stable type code *',
              icon: Icons.code_rounded,
              errorText: _serverFieldErrors['code'],
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _prefix,
              label: 'Asset code prefix',
              icon: Icons.tag_outlined,
            ),
            if (_typeId == null) ...[
              const SizedBox(height: AppSpacing.md),
              AppSearchableSelect<String?>(
                value: _starterTemplate,
                label: 'Starter template',
                icon: Icons.auto_awesome_outlined,
                items: const [
                  AppSearchableItem<String?>(null, 'Start blank'),
                  AppSearchableItem<String?>('laptop', 'Laptop'),
                  AppSearchableItem<String?>('desktop', 'Desktop'),
                  AppSearchableItem<String?>('mobile', 'Mobile'),
                  AppSearchableItem<String?>('sim', 'SIM'),
                  AppSearchableItem<String?>('access_card', 'Access Card'),
                  AppSearchableItem<String?>('uniform_ppe', 'Uniform / PPE'),
                  AppSearchableItem<String?>(
                    'tools_equipment',
                    'Tools / Equipment',
                  ),
                ],
                onChanged: (value) => setState(() {
                  _starterTemplate = value;
                  _dirty = true;
                }),
                onClear: _starterTemplate == null
                    ? null
                    : () => setState(() {
                        _starterTemplate = null;
                        _dirty = true;
                      }),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            AppSearchableSelect<AssetTrackingMode>(
              value: _tracking,
              label: 'Tracking mode *',
              icon: Icons.qr_code_2_rounded,
              items: [
                for (final mode in AssetTrackingMode.values)
                  AppSearchableItem(mode, mode.label),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _tracking = value;
                  _dirty = true;
                });
              },
            ),
            const SizedBox(height: AppSpacing.md),
            AppSearchableSelect<AssetReturnPolicy>(
              value: _returnPolicy,
              label: 'Return policy *',
              icon: Icons.assignment_return_outlined,
              items: [
                for (final policy in AssetReturnPolicy.values)
                  AppSearchableItem(policy, policy.label),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _returnPolicy = value;
                  _dirty = true;
                });
              },
            ),
            const SizedBox(height: AppSpacing.md),
            AppSearchableSelect<AssetAcknowledgementPolicy>(
              value: _acknowledgementPolicy,
              label: 'Handover acknowledgement *',
              icon: Icons.fact_check_outlined,
              items: [
                for (final policy in AssetAcknowledgementPolicy.values)
                  AppSearchableItem(policy, policy.label),
              ],
              onChanged: (value) {
                if (value == null) return;
                setState(() {
                  _acknowledgementPolicy = value;
                  _dirty = true;
                });
              },
            ),
          ],
        ),
        for (final scope in AssetFieldScope.values) ...[
          const SizedBox(height: AppSpacing.md),
          _fieldSection(scope),
        ],
        const SizedBox(height: AppSpacing.md),
        FormSection(
          title: 'Live preview',
          icon: Icons.preview_outlined,
          children: [
            if (_fields.where((field) => field.isActive).isEmpty)
              const Text('Add a field to preview the runtime form.')
            else
              for (final field in _fields.where((field) => field.isActive)) ...[
                DynamicSchemaField(
                  key: ValueKey('preview:${field.id}:${field.key}'),
                  definition: field,
                  initialValue: field.validation.defaultValue,
                  enabled: false,
                  onChanged: (_) {},
                ),
                const SizedBox(height: AppSpacing.md),
              ],
          ],
        ),
      ],
    );
  }

  Widget _fieldSection(AssetFieldScope scope) {
    final scoped = _fields.where((field) => field.scope == scope).toList();
    return FormSection(
      title: scope.label,
      icon: switch (scope) {
        AssetFieldScope.assetDetails => Icons.inventory_2_outlined,
        AssetFieldScope.issue => Icons.assignment_turned_in_outlined,
        AssetFieldScope.returnInspection => Icons.fact_check_outlined,
        AssetFieldScope.incident => Icons.report_problem_outlined,
      },
      children: [
        if (scoped.isEmpty)
          Text(
            'No fields in this lifecycle scope.',
            style: TextStyle(color: context.colors.textSecondary),
          )
        else
          ReorderableListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            buildDefaultDragHandles: false,
            itemCount: scoped.length,
            onReorderItem: (oldIndex, newIndex) =>
                _reorder(scope, oldIndex, newIndex),
            itemBuilder: (context, index) => _SchemaFieldRow(
              key: ValueKey(
                'field:${scoped[index].id}:${scoped[index].key}:$index',
              ),
              field: scoped[index],
              index: index,
              error: _serverFieldErrors[scoped[index].id],
              onEdit: () => _editField(scoped[index], scope),
              onRetire: () => _retireField(scoped[index]),
            ),
          ),
        const SizedBox(height: AppSpacing.sm),
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            label: 'Add field',
            icon: Icons.add_rounded,
            variant: AppButtonVariant.secondary,
            onPressed: () => _editField(null, scope),
          ),
        ),
      ],
    );
  }
}

/// Field editor deliberately accepts only earlier fields from the same scope,
/// preventing self, circular, hidden-scope and later-field dependencies in UI.
class AssetFieldEditorSheet extends StatefulWidget {
  const AssetFieldEditorSheet({
    super.key,
    required this.initialScope,
    required this.earlierFields,
    required this.immutable,
    this.initial,
  });

  final AssetFieldDefinition? initial;
  final AssetFieldScope initialScope;
  final List<AssetFieldDefinition> earlierFields;
  final bool immutable;

  @override
  State<AssetFieldEditorSheet> createState() => _AssetFieldEditorSheetState();
}

class _AssetFieldEditorSheetState extends State<AssetFieldEditorSheet> {
  late final _label = TextEditingController(text: widget.initial?.label ?? '');
  late final _key = TextEditingController(text: widget.initial?.key ?? '');
  late final _placeholder = TextEditingController(
    text: widget.initial?.placeholder ?? '',
  );
  late final _help = TextEditingController(
    text: widget.initial?.helpText ?? '',
  );
  late final List<_AssetOptionDraft> _optionDrafts;
  int _optionRevision = 0;
  late final _min = TextEditingController(
    text: widget.initial?.validation.minValue?.toString() ?? '',
  );
  late final _max = TextEditingController(
    text: widget.initial?.validation.maxValue?.toString() ?? '',
  );
  late final _minLength = TextEditingController(
    text: widget.initial?.validation.minLength?.toString() ?? '',
  );
  late final _maxLength = TextEditingController(
    text: widget.initial?.validation.maxLength?.toString() ?? '',
  );
  late final _precision = TextEditingController(
    text: widget.initial?.validation.decimalPrecision?.toString() ?? '',
  );
  late final _minChoices = TextEditingController(
    text: widget.initial?.validation.minChoices?.toString() ?? '',
  );
  late final _maxChoices = TextEditingController(
    text: widget.initial?.validation.maxChoices?.toString() ?? '',
  );
  late final _fileTypes = TextEditingController(
    text: widget.initial?.validation.allowedFileTypes.join(', ') ?? '',
  );
  late final _fileSize = TextEditingController(
    text: widget.initial?.validation.maxFileSizeMb?.toString() ?? '',
  );
  late final _fileCount = TextEditingController(
    text: widget.initial?.validation.maxFileCount?.toString() ?? '',
  );
  late final List<_AssetConditionDraft> _conditionDrafts;
  late AssetFieldType _type = widget.initial?.type ?? AssetFieldType.shortText;
  late AssetFieldScope _scope = widget.initial?.scope ?? widget.initialScope;
  late AssetFieldVisibility _visibility =
      widget.initial?.visibility ?? AssetFieldVisibility.adminOnly;
  late bool _required = widget.initial?.validation.required ?? false;
  late bool _employeeInput = widget.initial?.employeeInput ?? false;
  late bool _showInList = widget.initial?.showInList ?? false;
  late bool _filterable = widget.initial?.filterable ?? false;
  late bool _searchable = widget.initial?.searchable ?? false;
  late bool _exportable = widget.initial?.exportable ?? true;
  late Object? _defaultValue = widget.initial?.validation.defaultValue;
  late String? _format = widget.initial?.validation.format;
  late String? _uniqueScope = widget.initial?.validation.uniqueScope == 'tenant'
      ? 'company'
      : widget.initial?.validation.uniqueScope;
  String _conditionAction = 'none';
  String _conditionMode = 'all';
  String? _error;

  @override
  void initState() {
    super.initState();
    _optionDrafts =
        [
          for (final option
              in widget.initial?.options ?? const <AssetFieldOption>[])
            _AssetOptionDraft.fromOption(option, _refreshOptionEditor),
        ]..sort((a, b) {
          if (a.retired != b.retired) return a.retired ? 1 : -1;
          return a.sortOrder.compareTo(b.sortOrder);
        });
    final raw = widget.initial?.conditionalRule?.raw;
    final show = raw?['show_when'];
    final require = raw?['require_when'] ?? raw?['required_when'];
    final group = show is Map
        ? show
        : require is Map
        ? require
        : null;
    _conditionDrafts = [];
    if (group is Map) {
      _conditionAction = show is Map && require is Map
          ? 'show_require'
          : show is Map
          ? 'show'
          : 'require';
      _conditionMode =
          (group['combinator'] ?? group['mode'])?.toString() == 'any'
          ? 'any'
          : 'all';
      final conditions =
          (group['conditions'] ??
                  group[_conditionMode == 'any' ? 'any' : 'all'])
              as List?;
      final maps = conditions?.whereType<Map>().toList() ?? const <Map>[];
      for (final condition in maps) {
        _conditionDrafts.add(_AssetConditionDraft.fromMap(condition));
      }
    }
  }

  @override
  void dispose() {
    for (final option in _optionDrafts) {
      option.dispose(_refreshOptionEditor);
    }
    for (final condition in _conditionDrafts) {
      condition.dispose();
    }
    for (final controller in [
      _label,
      _key,
      _placeholder,
      _help,
      _min,
      _max,
      _minLength,
      _maxLength,
      _precision,
      _minChoices,
      _maxChoices,
      _fileTypes,
      _fileSize,
      _fileCount,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  void _refreshOptionEditor() {
    if (mounted) {
      setState(() => _optionRevision += 1);
    }
  }

  List<_AssetOptionDraft> get _activeOptionDrafts =>
      _optionDrafts.where((option) => !option.retired).toList();

  List<String> get _optionLabels => _activeOptionDrafts
      .map((option) => option.controller.text.trim())
      .where((value) => value.isNotEmpty)
      .toList();

  List<AssetFieldOption> _editorOptions() {
    if (!_type.hasOptions) return const [];
    final next = <AssetFieldOption>[];
    var activeOrder = 0;
    for (final draft in _optionDrafts) {
      final label = draft.controller.text.trim();
      if (label.isEmpty && !draft.persisted) continue;
      if (draft.retired && !draft.persisted) continue;
      final source = draft.source;
      next.add(
        source == null
            ? AssetFieldOption(
                id: draft.id,
                label: label,
                sortOrder: activeOrder++,
              )
            : source.copyWith(
                id: draft.id,
                label: label.isEmpty ? source.label : label,
                sortOrder: draft.retired ? source.sortOrder : activeOrder++,
                isActive: !draft.retired,
                isRetired: draft.retired,
              ),
      );
    }
    return next;
  }

  void _addOption() {
    final option = _AssetOptionDraft.create(_refreshOptionEditor);
    final firstRetired = _optionDrafts.indexWhere((item) => item.retired);
    setState(() {
      if (firstRetired < 0) {
        _optionDrafts.add(option);
      } else {
        _optionDrafts.insert(firstRetired, option);
      }
      _optionRevision += 1;
    });
  }

  void _retireOption(_AssetOptionDraft option) {
    setState(() {
      _optionDrafts.remove(option);
      if (option.persisted) {
        option.retired = true;
        _optionDrafts.add(option);
      } else {
        option.dispose(_refreshOptionEditor);
      }
      _optionRevision += 1;
    });
  }

  void _restoreOption(_AssetOptionDraft option) {
    setState(() {
      _optionDrafts.remove(option);
      option.retired = false;
      final firstRetired = _optionDrafts.indexWhere((item) => item.retired);
      if (firstRetired < 0) {
        _optionDrafts.add(option);
      } else {
        _optionDrafts.insert(firstRetired, option);
      }
      _optionRevision += 1;
    });
  }

  void _moveOption(_AssetOptionDraft option, int delta) {
    final active = _activeOptionDrafts;
    final current = active.indexOf(option);
    final target = current + delta;
    if (current < 0 || target < 0 || target >= active.length) return;
    setState(() {
      final targetOption = active[target];
      final sourceIndex = _optionDrafts.indexOf(option);
      final targetIndex = _optionDrafts.indexOf(targetOption);
      _optionDrafts.removeAt(sourceIndex);
      _optionDrafts.insert(targetIndex, option);
      _optionRevision += 1;
    });
  }

  void _save() {
    final label = _label.text.trim();
    final key = _key.text.trim().isEmpty ? _slug(label) : _key.text.trim();
    if (label.isEmpty || key.isEmpty) {
      setState(() => _error = 'Field label is required.');
      return;
    }
    final optionLabels = _optionLabels;
    if (_type.hasOptions && optionLabels.length < 2) {
      setState(() => _error = 'Add at least two active options.');
      return;
    }
    if (_type.hasOptions &&
        optionLabels.map((label) => label.toLowerCase()).toSet().length !=
            optionLabels.length) {
      setState(() => _error = 'Option labels must be unique.');
      return;
    }
    final nextOptions = _editorOptions();

    Map<String, dynamic>? conditional;
    if (_conditionAction != 'none') {
      final complete = _conditionDrafts
          .where((condition) => condition.fieldId != null)
          .toList();
      if (complete.isEmpty) {
        setState(() => _error = 'Add at least one complete condition.');
        return;
      }
      for (final condition in complete) {
        if (!condition.operator.startsWith('is_') &&
            condition.value.text.trim().isEmpty) {
          setState(() => _error = 'Every condition needs a comparison value.');
          return;
        }
      }
      final group = {
        'combinator': _conditionMode,
        'conditions': [
          for (final condition in complete)
            {
              'field_id': condition.fieldId,
              'operator': condition.operator,
              if (!condition.operator.startsWith('is_'))
                'value': condition.value.text.trim(),
            },
        ],
      };
      conditional = {
        if (_conditionAction == 'show' || _conditionAction == 'show_require')
          'show_when': group,
        if (_conditionAction == 'require' || _conditionAction == 'show_require')
          'require_when': group,
      };
    }

    final validation = AssetFieldValidation(
      required: _required,
      defaultValue: _type.isFile ? null : _defaultValue,
      minValue: num.tryParse(_min.text.trim()),
      maxValue: num.tryParse(_max.text.trim()),
      decimalPrecision: int.tryParse(_precision.text.trim()),
      minLength: int.tryParse(_minLength.text.trim()),
      maxLength: int.tryParse(_maxLength.text.trim()),
      format: _format,
      uniqueScope: _uniqueScope,
      minChoices: int.tryParse(_minChoices.text.trim()),
      maxChoices: int.tryParse(_maxChoices.text.trim()),
      allowedFileTypes: _fileTypes.text
          .split(',')
          .map((value) => value.trim())
          .where((value) => value.isNotEmpty)
          .toList(),
      maxFileSizeMb: num.tryParse(_fileSize.text.trim()),
      maxFileCount: int.tryParse(_fileCount.text.trim()),
    );
    Navigator.of(context).pop(
      AssetFieldDefinition(
        id: widget.initial?.id ?? _uuidV4(),
        key: key,
        label: label,
        scope: _scope,
        type: _type,
        helpText: _help.text.trim().isEmpty ? null : _help.text.trim(),
        placeholder: _placeholder.text.trim().isEmpty
            ? null
            : _placeholder.text.trim(),
        validation: validation,
        visibility: _visibility,
        conditionalRule: conditional == null
            ? null
            : AssetConditionalRule.fromJson(conditional),
        options: nextOptions,
        sortOrder: widget.initial?.sortOrder ?? 0,
        employeeInput: _scope == AssetFieldScope.assetDetails
            ? false
            : _employeeInput,
        isActive: widget.initial?.isActive ?? true,
        showInList: _showInList,
        filterable: _filterable,
        searchable: _searchable,
        exportable: _exportable,
      ),
    );
  }

  AssetFieldDefinition? _conditionDependency(_AssetConditionDraft condition) {
    for (final field in widget.earlierFields) {
      final id = field.id.isEmpty ? field.key : field.id;
      if (id == condition.fieldId) return field;
    }
    return null;
  }

  bool get _supportsUniqueness => switch (_type) {
    AssetFieldType.shortText ||
    AssetFieldType.integer ||
    AssetFieldType.decimal ||
    AssetFieldType.currencyInr ||
    AssetFieldType.date ||
    AssetFieldType.dateTime ||
    AssetFieldType.singleSelect => true,
    _ => false,
  };

  Widget _defaultEditor() {
    if (_type == AssetFieldType.yesNo) {
      return AppSearchableSelect<String?>(
        value: _defaultValue is bool
            ? ((_defaultValue! as bool) ? 'yes' : 'no')
            : null,
        label: 'Default value',
        icon: Icons.tune_rounded,
        items: const [
          AppSearchableItem<String?>('yes', 'Yes'),
          AppSearchableItem<String?>('no', 'No'),
        ],
        onChanged: (value) => setState(() {
          _defaultValue = value == null ? null : value == 'yes';
        }),
        onClear: _defaultValue == null
            ? null
            : () => setState(() => _defaultValue = null),
      );
    }
    final definition = AssetFieldDefinition(
      id: 'default-value-editor',
      key: 'default_value',
      label: 'Default value',
      scope: _scope,
      type: _type,
      options: _editorOptions(),
      placeholder: 'Leave empty for no default',
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DynamicSchemaField(
          key: ValueKey('default:${_type.api}:$_optionRevision'),
          definition: definition,
          initialValue: _defaultValue,
          values: const <String, Object?>{},
          onChanged: (value) => setState(() => _defaultValue = value),
        ),
        if (_defaultValue != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: 'Clear default',
              icon: Icons.clear_rounded,
              variant: AppButtonVariant.tertiary,
              onPressed: () => setState(() => _defaultValue = null),
            ),
          ),
        ],
      ],
    );
  }

  List<AppSearchableItem<String>> _conditionOperatorItems(
    _AssetConditionDraft condition,
  ) {
    final type = _conditionDependency(condition)?.type;
    final items = <AppSearchableItem<String>>[
      const AppSearchableItem('equals', 'Equals'),
      const AppSearchableItem('not_equals', 'Does not equal'),
      const AppSearchableItem('is_set', 'Is set'),
    ];
    if (type == AssetFieldType.shortText ||
        type == AssetFieldType.longText ||
        type == AssetFieldType.multiSelect) {
      items.insert(2, const AppSearchableItem('contains', 'Contains'));
    }
    if (type?.isNumeric == true ||
        type == AssetFieldType.date ||
        type == AssetFieldType.dateTime) {
      items.addAll(const [
        AppSearchableItem('greater_than', 'Greater than / after'),
        AppSearchableItem('greater_than_or_equal', 'Greater than or equal'),
        AppSearchableItem('less_than', 'Less than / before'),
        AppSearchableItem('less_than_or_equal', 'Less than or equal'),
      ]);
    }
    return items;
  }

  Widget _conditionValueEditor(_AssetConditionDraft condition) {
    final dependency = _conditionDependency(condition);
    if (dependency?.type.hasOptions == true) {
      return AppSearchableSelect<String?>(
        value: condition.value.text.trim().isEmpty
            ? null
            : condition.value.text.trim(),
        label: 'Comparison value *',
        icon: Icons.data_object_rounded,
        items: [
          for (final option in dependency!.options)
            if (option.isActive && !option.isRetired)
              AppSearchableItem<String?>(option.id, option.label),
        ],
        onChanged: (value) => setState(() {
          condition.value.text = value ?? '';
        }),
      );
    }
    if (dependency?.type == AssetFieldType.yesNo) {
      return AppSearchableSelect<String?>(
        value: condition.value.text.trim().isEmpty
            ? null
            : condition.value.text.trim(),
        label: 'Comparison value *',
        icon: Icons.data_object_rounded,
        items: const [
          AppSearchableItem<String?>('true', 'Yes'),
          AppSearchableItem<String?>('false', 'No'),
        ],
        onChanged: (value) => setState(() {
          condition.value.text = value ?? '';
        }),
      );
    }
    return AppTextField(
      controller: condition.value,
      label: 'Comparison value *',
      icon: Icons.data_object_rounded,
      keyboardType: dependency?.type.isNumeric == true
          ? const TextInputType.numberWithOptions(signed: true, decimal: true)
          : TextInputType.text,
    );
  }

  void _addCondition() {
    setState(() => _conditionDrafts.add(_AssetConditionDraft.empty()));
  }

  void _removeCondition(_AssetConditionDraft condition) {
    setState(() {
      _conditionDrafts.remove(condition);
      condition.dispose();
    });
  }

  Widget _conditionEditor(_AssetConditionDraft condition, int index) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceMuted,
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: context.colors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Condition ${index + 1}',
                  style: TextStyle(
                    color: context.colors.textPrimary,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Remove condition',
                onPressed: () => _removeCondition(condition),
                icon: const Icon(
                  Icons.delete_outline_rounded,
                  size: 19,
                  color: AppColors.error,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          AppSearchableSelect<String?>(
            value: condition.fieldId,
            label: 'Earlier field *',
            icon: Icons.input_rounded,
            items: [
              for (final field in widget.earlierFields)
                AppSearchableItem<String?>(
                  field.id.isEmpty ? field.key : field.id,
                  field.label,
                ),
            ],
            onChanged: (value) => setState(() {
              condition.fieldId = value;
              final allowed = _conditionOperatorItems(
                condition,
              ).map((item) => item.value).toSet();
              if (!allowed.contains(condition.operator)) {
                condition.operator = 'equals';
              }
              condition.value.clear();
            }),
          ),
          const SizedBox(height: AppSpacing.md),
          AppSearchableSelect<String>(
            value: condition.operator,
            label: 'Operator *',
            icon: Icons.compare_arrows_rounded,
            items: _conditionOperatorItems(condition),
            onChanged: (value) {
              if (value != null) {
                setState(() {
                  condition.operator = value;
                  if (value.startsWith('is_')) condition.value.clear();
                });
              }
            },
          ),
          if (!condition.operator.startsWith('is_')) ...[
            const SizedBox(height: AppSpacing.md),
            _conditionValueEditor(condition),
          ],
        ],
      ),
    );
  }

  Widget _optionEditor() {
    final active = _activeOptionDrafts;
    final retired = _optionDrafts.where((option) => option.retired).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Options *',
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            AppButton(
              label: 'Add option',
              icon: Icons.add_rounded,
              variant: AppButtonVariant.secondary,
              onPressed: _addOption,
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'Rename without losing the stable option ID. Reorder with the arrows; retire options instead of deleting historical values.',
          style: TextStyle(color: context.colors.textSecondary, fontSize: 12),
        ),
        const SizedBox(height: AppSpacing.md),
        if (active.isEmpty)
          Container(
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: context.colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: context.colors.border),
            ),
            child: Text(
              'No active options. Add at least two.',
              style: TextStyle(color: context.colors.textSecondary),
            ),
          )
        else
          for (var index = 0; index < active.length; index++) ...[
            if (index > 0) const SizedBox(height: AppSpacing.sm),
            _optionRow(
              option: active[index],
              index: index,
              count: active.length,
            ),
          ],
        if (retired.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.lg),
          Text(
            'Retired options',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          for (var index = 0; index < retired.length; index++) ...[
            if (index > 0) const SizedBox(height: AppSpacing.sm),
            Row(
              children: [
                Expanded(
                  child: AppTextField(
                    controller: retired[index].controller,
                    label: 'Retired option',
                    icon: Icons.archive_outlined,
                    enabled: false,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                IconButton(
                  tooltip: 'Restore option',
                  onPressed: () => _restoreOption(retired[index]),
                  icon: const Icon(Icons.restore_rounded),
                ),
              ],
            ),
          ],
        ],
      ],
    );
  }

  Widget _optionRow({
    required _AssetOptionDraft option,
    required int index,
    required int count,
  }) {
    final field = AppTextField(
      controller: option.controller,
      label: 'Option ${index + 1}',
      icon: Icons.drag_indicator_rounded,
    );
    final actions = <Widget>[
      IconButton(
        tooltip: 'Move option up',
        onPressed: index == 0 ? null : () => _moveOption(option, -1),
        icon: const Icon(Icons.arrow_upward_rounded, size: 19),
      ),
      IconButton(
        tooltip: 'Move option down',
        onPressed: index == count - 1 ? null : () => _moveOption(option, 1),
        icon: const Icon(Icons.arrow_downward_rounded, size: 19),
      ),
      IconButton(
        tooltip: option.persisted ? 'Retire option' : 'Remove option',
        onPressed: () => _retireOption(option),
        icon: Icon(
          option.persisted ? Icons.archive_outlined : Icons.delete_outline,
          size: 19,
          color: AppColors.error,
        ),
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 420) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field,
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(spacing: AppSpacing.xs, children: actions),
              ),
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: field),
            const SizedBox(width: AppSpacing.sm),
            ...actions,
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: widget.initial == null ? 'Add field' : 'Edit field',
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
                label: 'Save field',
                icon: Icons.check_rounded,
                keepLabelOnMobile: true,
                onPressed: _save,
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
          if (_error != null) ...[
            Text(
              _error!,
              style: const TextStyle(
                color: AppColors.error,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          FormSection(
            title: 'Field identity',
            icon: Icons.text_fields_rounded,
            children: [
              AppTextField(
                controller: _label,
                label: 'Field label *',
                icon: Icons.label_outline_rounded,
              ),
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                controller: _key,
                label: 'Stable field key',
                icon: Icons.key_outlined,
                enabled: !widget.immutable,
              ),
              const SizedBox(height: AppSpacing.md),
              AppSearchableSelect<AssetFieldType>(
                value: _type,
                label: 'Field type *',
                icon: Icons.data_object_rounded,
                items: [
                  for (final type in AssetFieldType.values)
                    AppSearchableItem(type, type.label),
                ],
                onChanged: widget.immutable
                    ? (_) {}
                    : (value) {
                        if (value != null) {
                          setState(() {
                            _type = value;
                            _defaultValue = null;
                            if (!_supportsUniqueness) _uniqueScope = null;
                          });
                        }
                      },
              ),
              const SizedBox(height: AppSpacing.md),
              AppSearchableSelect<AssetFieldScope>(
                value: _scope,
                label: 'Lifecycle scope *',
                icon: Icons.route_outlined,
                items: [
                  for (final scope in AssetFieldScope.values)
                    AppSearchableItem(scope, scope.label),
                ],
                onChanged: widget.immutable
                    ? (_) {}
                    : (value) {
                        if (value != null) {
                          setState(() {
                            _scope = value;
                            if (value == AssetFieldScope.assetDetails) {
                              _employeeInput = false;
                            }
                          });
                        }
                      },
              ),
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                controller: _placeholder,
                label: 'Placeholder',
                icon: Icons.short_text_rounded,
              ),
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                controller: _help,
                label: 'Help text',
                icon: Icons.help_outline_rounded,
                maxLines: 3,
              ),
              if (_type.hasOptions) ...[
                const SizedBox(height: AppSpacing.md),
                _optionEditor(),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Validation',
            icon: Icons.rule_rounded,
            children: [
              _ToggleRow(
                label: 'Always required',
                value: _required,
                onChanged: (value) => setState(() => _required = value),
              ),
              if (!_type.isFile) ...[
                const SizedBox(height: AppSpacing.md),
                _defaultEditor(),
              ],
              if (_type.isNumeric) ...[
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: AppTextField(
                        controller: _min,
                        label: 'Minimum',
                        icon: Icons.keyboard_arrow_down_rounded,
                        keyboardType: const TextInputType.numberWithOptions(
                          signed: true,
                          decimal: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: AppTextField(
                        controller: _max,
                        label: 'Maximum',
                        icon: Icons.keyboard_arrow_up_rounded,
                        keyboardType: const TextInputType.numberWithOptions(
                          signed: true,
                          decimal: true,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_type != AssetFieldType.integer) ...[
                  const SizedBox(height: AppSpacing.md),
                  AppTextField(
                    controller: _precision,
                    label: 'Decimal precision',
                    icon: Icons.numbers_outlined,
                    keyboardType: TextInputType.number,
                  ),
                ],
              ],
              if (_type == AssetFieldType.shortText ||
                  _type == AssetFieldType.longText) ...[
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: AppTextField(
                        controller: _minLength,
                        label: 'Minimum length',
                        icon: Icons.compress_rounded,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: AppTextField(
                        controller: _maxLength,
                        label: 'Maximum length',
                        icon: Icons.expand_rounded,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.md),
                AppSearchableSelect<String?>(
                  value: _format,
                  label: 'Curated format',
                  icon: Icons.verified_outlined,
                  items: const [
                    AppSearchableItem<String?>(null, 'No format'),
                    AppSearchableItem<String?>('letters', 'Letters'),
                    AppSearchableItem<String?>('alphanumeric', 'Alphanumeric'),
                    AppSearchableItem<String?>('email', 'Email'),
                    AppSearchableItem<String?>('phone', 'Phone'),
                    AppSearchableItem<String?>('url', 'URL'),
                  ],
                  onChanged: (value) => setState(() => _format = value),
                  onClear: _format == null
                      ? null
                      : () => setState(() => _format = null),
                ),
              ],
              if (_type == AssetFieldType.multiSelect) ...[
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: AppTextField(
                        controller: _minChoices,
                        label: 'Minimum choices',
                        icon: Icons.checklist_rounded,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: AppTextField(
                        controller: _maxChoices,
                        label: 'Maximum choices',
                        icon: Icons.fact_check_outlined,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
              ],
              if (_type.isFile) ...[
                const SizedBox(height: AppSpacing.md),
                AppTextField(
                  controller: _fileTypes,
                  label: 'Allowed MIME types',
                  hint: 'Comma-separated MIME types',
                  icon: Icons.attach_file_rounded,
                  maxLines: 2,
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: AppTextField(
                        controller: _fileSize,
                        label: 'Max size (MB)',
                        icon: Icons.sd_storage_outlined,
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: AppTextField(
                        controller: _fileCount,
                        label: 'Max files',
                        icon: Icons.numbers_outlined,
                        keyboardType: TextInputType.number,
                      ),
                    ),
                  ],
                ),
              ],
              if (_supportsUniqueness) ...[
                const SizedBox(height: AppSpacing.md),
                AppSearchableSelect<String?>(
                  value: _uniqueScope,
                  label: 'Uniqueness',
                  icon: Icons.fingerprint_rounded,
                  items: const [
                    AppSearchableItem<String?>(null, 'Not unique'),
                    AppSearchableItem<String?>(
                      'asset_type',
                      'Within asset type',
                    ),
                    AppSearchableItem<String?>('company', 'Entire company'),
                  ],
                  onChanged: (value) => setState(() => _uniqueScope = value),
                  onClear: _uniqueScope == null
                      ? null
                      : () => setState(() => _uniqueScope = null),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Visibility and use',
            icon: Icons.visibility_outlined,
            children: [
              AppSearchableSelect<AssetFieldVisibility>(
                value: _visibility,
                label: 'Visibility *',
                icon: Icons.security_outlined,
                items: [
                  for (final visibility in AssetFieldVisibility.values)
                    AppSearchableItem(visibility, visibility.label),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _visibility = value);
                },
              ),
              if (_scope != AssetFieldScope.assetDetails) ...[
                const SizedBox(height: AppSpacing.md),
                _ToggleRow(
                  label: 'Employee can enter this field',
                  value: _employeeInput,
                  onChanged: (value) => setState(() => _employeeInput = value),
                ),
              ],
              const SizedBox(height: AppSpacing.md),
              _ToggleRow(
                label: 'Optional register column',
                value: _showInList,
                onChanged: (value) => setState(() => _showInList = value),
              ),
              _ToggleRow(
                label: 'Filterable',
                value: _filterable,
                onChanged: (value) => setState(() => _filterable = value),
              ),
              _ToggleRow(
                label: 'Searchable',
                value: _searchable,
                onChanged: (value) => setState(() => _searchable = value),
              ),
              _ToggleRow(
                label: 'Include in exports',
                value: _exportable,
                onChanged: (value) => setState(() => _exportable = value),
              ),
            ],
          ),
          if (widget.earlierFields.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            FormSection(
              title: 'Conditional rule',
              icon: Icons.account_tree_outlined,
              children: [
                AppSearchableSelect<String>(
                  value: _conditionAction,
                  label: 'Conditional action',
                  icon: Icons.alt_route_rounded,
                  items: const [
                    AppSearchableItem('none', 'No condition'),
                    AppSearchableItem('show', 'Show when matched'),
                    AppSearchableItem('require', 'Require when matched'),
                    AppSearchableItem(
                      'show_require',
                      'Show and require when matched',
                    ),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setState(() {
                        _conditionAction = value;
                        if (value != 'none' && _conditionDrafts.isEmpty) {
                          _conditionDrafts.add(_AssetConditionDraft.empty());
                        }
                      });
                    }
                  },
                ),
                if (_conditionAction != 'none') ...[
                  const SizedBox(height: AppSpacing.md),
                  AppSearchableSelect<String>(
                    value: _conditionMode,
                    label: 'Condition group',
                    icon: Icons.call_merge_rounded,
                    items: const [
                      AppSearchableItem('all', 'All conditions'),
                      AppSearchableItem('any', 'Any condition'),
                    ],
                    onChanged: (value) {
                      if (value != null) setState(() => _conditionMode = value);
                    },
                  ),
                  const SizedBox(height: AppSpacing.md),
                  for (
                    var index = 0;
                    index < _conditionDrafts.length;
                    index++
                  ) ...[
                    if (index > 0) const SizedBox(height: AppSpacing.md),
                    _conditionEditor(_conditionDrafts[index], index),
                  ],
                  const SizedBox(height: AppSpacing.md),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: AppButton(
                      label: 'Add condition',
                      icon: Icons.add_rounded,
                      variant: AppButtonVariant.secondary,
                      onPressed: _addCondition,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }
}

class _SchemaFieldRow extends StatelessWidget {
  const _SchemaFieldRow({
    super.key,
    required this.field,
    required this.index,
    required this.onEdit,
    required this.onRetire,
    this.error,
  });

  final AssetFieldDefinition field;
  final int index;
  final VoidCallback onEdit;
  final VoidCallback onRetire;
  final String? error;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.sm),
        decoration: BoxDecoration(
          color: context.isHrmsClay
              ? context.hrmsClay.recessed
              : context.colors.surfaceMuted,
          borderRadius: BorderRadius.circular(AppRadius.md),
          border: Border.all(
            color: error == null ? context.colors.border : AppColors.error,
          ),
        ),
        child: Row(
          children: [
            ReorderableDragStartListener(
              index: index,
              child: const Padding(
                padding: EdgeInsets.all(AppSpacing.xs),
                child: Icon(Icons.drag_indicator_rounded, size: 20),
              ),
            ),
            const SizedBox(width: AppSpacing.xs),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    field.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.colors.textPrimary,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    '${field.type.label} · ${field.visibility.label}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: context.colors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  if (error != null)
                    Text(
                      error!,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: AppColors.error,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Edit ${field.label}',
              onPressed: onEdit,
              icon: const Icon(Icons.edit_outlined, size: 19),
            ),
            IconButton(
              tooltip: field.id.isEmpty
                  ? 'Remove ${field.label}'
                  : 'Retire ${field.label}',
              onPressed: onRetire,
              icon: Icon(
                field.id.isEmpty
                    ? Icons.delete_outline_rounded
                    : Icons.archive_outlined,
                size: 19,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AssetConditionDraft {
  _AssetConditionDraft({
    this.fieldId,
    this.operator = 'equals',
    String value = '',
  }) : value = TextEditingController(text: value);

  factory _AssetConditionDraft.empty() => _AssetConditionDraft();

  factory _AssetConditionDraft.fromMap(Map condition) => _AssetConditionDraft(
    fieldId: condition['field_id']?.toString(),
    operator: condition['operator']?.toString() ?? 'equals',
    value: condition['value']?.toString() ?? '',
  );

  String? fieldId;
  String operator;
  final TextEditingController value;

  void dispose() => value.dispose();
}

class _AssetOptionDraft {
  _AssetOptionDraft._({
    required this.id,
    required String label,
    required this.persisted,
    required this.retired,
    required this.sortOrder,
    required this.source,
    required VoidCallback listener,
  }) : controller = TextEditingController(text: label) {
    controller.addListener(listener);
  }

  factory _AssetOptionDraft.fromOption(
    AssetFieldOption option,
    VoidCallback listener,
  ) => _AssetOptionDraft._(
    id: option.id.isEmpty ? _uuidV4() : option.id,
    label: option.label,
    persisted: option.id.isNotEmpty,
    retired: option.isRetired || !option.isActive,
    sortOrder: option.sortOrder,
    source: option,
    listener: listener,
  );

  factory _AssetOptionDraft.create(VoidCallback listener) =>
      _AssetOptionDraft._(
        id: _uuidV4(),
        label: '',
        persisted: false,
        retired: false,
        sortOrder: 0,
        source: null,
        listener: listener,
      );

  final String id;
  final bool persisted;
  final int sortOrder;
  final AssetFieldOption? source;
  final TextEditingController controller;
  bool retired;

  void dispose(VoidCallback listener) {
    controller
      ..removeListener(listener)
      ..dispose();
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.label,
    required this.value,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Text(
            label,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        Switch(value: value, onChanged: onChanged),
      ],
    );
  }
}

String _uuidV4() {
  final random = math.Random.secure();
  final bytes = List<int>.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 0x0f) | 0x40;
  bytes[8] = (bytes[8] & 0x3f) | 0x80;
  final hex = bytes
      .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
      '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
      '${hex.substring(20)}';
}

class _PublishImpactDialog extends StatelessWidget {
  const _PublishImpactDialog({required this.impact});

  final AssetPublishImpact impact;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Publish impact',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AssetLabelValue(
            label: 'Records needing review',
            value: '${impact.recordsNeedingReview}',
          ),
          const SizedBox(height: AppSpacing.sm),
          AssetLabelValue(
            label: 'Used options retiring',
            value: '${impact.usedOptionsRetiring}',
          ),
          if (impact.validationConflicts.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            for (final conflict in impact.validationConflicts)
              Padding(
                padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                child: Text(
                  '• $conflict',
                  style: const TextStyle(
                    color: AppColors.error,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
          ],
          const SizedBox(height: AppSpacing.lg),
          Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Back to draft',
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(false),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Publish',
                  icon: Icons.publish_outlined,
                  keepLabelOnMobile: true,
                  onPressed: impact.hasBlockingConflicts
                      ? null
                      : () => Navigator.of(context).pop(true),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

String _slug(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9]+'), '_')
    .replaceAll(RegExp(r'^_+|_+$'), '');
