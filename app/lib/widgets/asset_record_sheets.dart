import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/responsive.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../models/branch.dart';
import '../services/asset_api.dart';
import '../services/branch_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_confirm.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'asset_attachment_picker.dart';
import 'asset_ui.dart';
import 'brand_loading_view.dart';
import 'dynamic_schema_field.dart';
import 'dynamic_schema_value.dart';
import 'empty_state.dart';
import 'form_section.dart';

Future<bool?> showAssetCreateSheet(BuildContext context) =>
    showAppSideSheet<bool>(context, child: const AssetCreateSheet());

class AssetCreateSheet extends StatefulWidget {
  const AssetCreateSheet({super.key});

  @override
  State<AssetCreateSheet> createState() => _AssetCreateSheetState();
}

class _AssetCreateSheetState extends State<AssetCreateSheet> {
  final _assetCode = TextEditingController();
  final _location = TextEditingController();
  final _quantity = TextEditingController(text: '1');
  List<AssetType> _types = const [];
  List<Branch> _branches = const [];
  AssetType? _type;
  AssetSchemaVersion? _schema;
  String? _branchId;
  Map<String, Object?> _values = {};
  Map<String, String> _errors = {};
  bool _loading = true;
  bool _saving = false;
  String? _error;
  String? _quantityError;

  List<AssetFieldDefinition> get _fields => (_schema?.fields ?? const [])
      .where(
        (field) =>
            field.scope == AssetFieldScope.assetDetails && field.isActive,
      )
      .toList();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _assetCode.dispose();
    _location.dispose();
    _quantity.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final results = await Future.wait([
        context.read<AssetApi>().listTypes(active: true, page: 1, limit: 200),
        context.read<BranchApi>().list(active: true, page: 1, limit: 200),
      ]);
      if (!mounted) return;
      setState(() {
        _types = (results[0] as AssetPage<AssetType>).data
            .where((type) => type.currentPublishedVersionId != null)
            .toList();
        _branches = (results[1] as BranchPage).items;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load asset setup data. Please retry.';
      });
    }
  }

  Future<void> _selectType(String? id) async {
    if (id == null) return;
    final type = _types.firstWhere((item) => item.id == id);
    setState(() {
      _type = type;
      _schema = null;
      _values = {};
      _errors = {};
      _loading = true;
      _quantity.text = type.trackingMode == AssetTrackingMode.serialized
          ? '1'
          : _quantity.text;
    });
    try {
      final schema = await context.read<AssetApi>().getTypeSchema(type.id);
      if (!mounted) return;
      setState(() {
        _schema = schema;
        _values = DynamicSchemaRules.initialValues(
          schema.fields.where(
            (field) => field.scope == AssetFieldScope.assetDetails,
          ),
        );
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this type’s published fields.';
      });
    }
  }

  Future<void> _submit() async {
    final type = _type;
    final schema = _schema;
    final quantity = int.tryParse(_quantity.text.trim());
    final errors = DynamicSchemaRules.validateAll(
      _fields,
      _values,
      scope: AssetFieldScope.assetDetails,
    );
    setState(() {
      _errors = errors;
      _quantityError =
          type == null || type.trackingMode == AssetTrackingMode.serialized
          ? null
          : quantity == null || quantity < 0
          ? 'Enter a valid opening quantity.'
          : null;
    });
    if (type == null || schema == null || _branchId == null) {
      AppSnack.error(context, 'Asset type and branch are required.');
      return;
    }
    if (errors.isNotEmpty || _quantityError != null) {
      AppSnack.error(context, 'Check the highlighted asset fields.');
      return;
    }
    setState(() => _saving = true);
    try {
      final submittedValues = DynamicSchemaRules.submissionValues(
        _fields,
        _values,
        scope: AssetFieldScope.assetDetails,
      );
      await context.read<AssetApi>().createAsset(
        assetTypeId: type.id,
        schemaVersionId: schema.id,
        branchId: _branchId!,
        assetCode: _assetCode.text,
        location: _location.text,
        openingQuantity: type.trackingMode == AssetTrackingMode.quantity
            ? quantity
            : 1,
        fieldValues: submittedValues,
      );
      if (!mounted) return;
      AppSnack.success(context, 'Asset added to the register.');
      Navigator.of(context).pop(true);
    } on DioException catch (error) {
      if (!mounted) return;
      final fields = AssetApi.fieldErrorsFrom(error);
      if (fields.isNotEmpty) setState(() => _errors = fields);
      final code = AssetApi.errorCode(error);
      AppSnack.error(
        context,
        code == 'schema_version_conflict'
            ? 'The asset type changed. Close and reopen this form.'
            : code == 'asset_code_exists'
            ? 'This asset code is already in use.'
            : 'Could not add the asset. Please try again.',
      );
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not add the asset.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Add asset',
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
                onPressed: _saving
                    ? null
                    : () => Navigator.of(context).maybePop(),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                label: 'Add asset',
                icon: Icons.add_rounded,
                loading: _saving,
                keepLabelOnMobile: true,
                onPressed: _saving || _loading ? null : _submit,
              ),
            ),
          ],
        ),
      ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading && _types.isEmpty) return const BrandLoadingView();
    if (_error != null && _types.isEmpty) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Asset setup could not load',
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
          title: 'Register details',
          icon: Icons.inventory_2_outlined,
          children: [
            AppSearchableSelect<String?>(
              value: _type?.id,
              label: 'Asset type *',
              icon: Icons.category_outlined,
              items: [
                for (final type in _types)
                  AppSearchableItem<String?>(
                    type.id,
                    type.name,
                    searchText: type.code,
                  ),
              ],
              onChanged: _selectType,
            ),
            const SizedBox(height: AppSpacing.md),
            AppSearchableSelect<String?>(
              value: _branchId,
              label: 'Branch *',
              icon: Icons.apartment_outlined,
              items: [
                for (final branch in _branches)
                  AppSearchableItem<String?>(
                    branch.id,
                    branch.name,
                    searchText: branch.code,
                  ),
              ],
              onChanged: (value) => setState(() => _branchId = value),
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _assetCode,
              label: 'Asset code',
              hint: 'Leave blank to generate from the type prefix',
              icon: Icons.qr_code_2_rounded,
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _location,
              label: 'Location',
              icon: Icons.location_on_outlined,
            ),
            if (_type?.trackingMode == AssetTrackingMode.quantity) ...[
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                controller: _quantity,
                label: 'Opening quantity *',
                icon: Icons.numbers_outlined,
                keyboardType: TextInputType.number,
                errorText: _quantityError,
              ),
            ],
          ],
        ),
        if (_loading) ...[
          const SizedBox(height: AppSpacing.md),
          const BrandLoadingView(size: 42),
        ] else if (_fields.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Asset Details',
            icon: Icons.fact_check_outlined,
            children: [
              for (var index = 0; index < _fields.length; index++) ...[
                if (index > 0) const SizedBox(height: AppSpacing.md),
                DynamicSchemaField(
                  key: ValueKey(_fields[index].id),
                  definition: _fields[index],
                  initialValue: _values[_fields[index].id],
                  values: _values,
                  errorText: _errors[_fields[index].id],
                  enabled: !_saving,
                  onPickAttachments: (field, current) =>
                      pickAndUploadAssetAttachments(
                        context,
                        api: context.read<AssetApi>(),
                        assetTypeId: _type!.id,
                        field: field,
                        current: current,
                      ),
                  onChanged: (value) => setState(() {
                    if (value == null) {
                      _values.remove(_fields[index].id);
                    } else {
                      _values[_fields[index].id] = value;
                    }
                    _errors.remove(_fields[index].id);
                  }),
                ),
              ],
            ],
          ),
        ],
      ],
    );
  }
}

Future<bool?> showAssetDetailSheet(
  BuildContext context, {
  required String assetId,
  required bool readOnly,
}) => showAppSideSheet<bool>(
  context,
  child: AssetDetailSheet(assetId: assetId, readOnly: readOnly),
);

class AssetDetailSheet extends StatefulWidget {
  const AssetDetailSheet({
    super.key,
    required this.assetId,
    this.readOnly = false,
  });

  final String assetId;
  final bool readOnly;

  @override
  State<AssetDetailSheet> createState() => _AssetDetailSheetState();
}

class _AssetDetailSheetState extends State<AssetDetailSheet> {
  AssetRecord? _asset;
  AssetSchemaVersion? _schema;
  AssetSchemaVersion? _publishedSchema;
  List<AssetTimelineEvent> _timeline = const [];
  final Set<String> _repairingAssignments = <String>{};
  bool _loading = true;
  String? _error;
  bool _changed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<AssetApi>();
      final asset = await api.getAsset(widget.assetId);
      final results = await Future.wait([
        if (asset.schema != null)
          Future<AssetSchemaVersion>.value(asset.schema!)
        else
          api.getTypeSchema(asset.assetTypeId),
        api.getTypeSchema(asset.assetTypeId),
        api.assetTimeline(asset.id),
      ]);
      if (!mounted) return;
      setState(() {
        _asset = asset;
        _schema = results[0] as AssetSchemaVersion;
        _publishedSchema = results[1] as AssetSchemaVersion;
        _timeline = results[2] as List<AssetTimelineEvent>;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this asset. Please retry.';
      });
    }
  }

  bool get _requiresSchemaUpgrade {
    final asset = _asset;
    final published = _publishedSchema;
    return asset != null &&
        published != null &&
        asset.schemaVersionId != published.id;
  }

  Future<void> _edit() async {
    final asset = _asset;
    final frozenSchema = _schema;
    final publishedSchema = _publishedSchema;
    if (asset == null || frozenSchema == null || publishedSchema == null) {
      return;
    }
    final changed = await showAppSideSheet<bool>(
      context,
      dismissible: false,
      barrierColor: Colors.transparent,
      child: AssetEditSheet(
        asset: asset,
        frozenSchema: frozenSchema,
        publishedSchema: publishedSchema,
      ),
    );
    if (changed != true || !mounted) return;
    setState(() => _changed = true);
    await _load();
  }

  Future<void> _adjustStock() async {
    final asset = _asset;
    if (asset == null) return;
    final result = await showAppFormDialog<_StockAdjustment>(
      context,
      child: _StockAdjustmentDialog(asset: asset),
    );
    if (result == null || !mounted) return;
    try {
      await context.read<AssetApi>().adjustStock(
        asset.id,
        expectedRevision: asset.revision,
        quantityDelta: result.delta,
        movementType: result.movementType,
        reason: result.reason,
      );
      if (!mounted) return;
      setState(() => _changed = true);
      AppSnack.success(context, 'Stock adjusted.');
      await _load();
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not adjust stock. Review availability.');
      }
    }
  }

  Future<void> _completeRepair(AssetTimelineEvent event) async {
    final asset = _asset;
    final assignmentId = event.assignmentId;
    if (asset == null || assignmentId == null || assignmentId.isEmpty) return;
    final result = await showAppConfirm(
      context,
      title: 'Complete repair',
      message:
          'Confirm that this repaired item is reusable. Its exact returned quantity will be restored to available stock.',
      confirmLabel: 'Restore to stock',
      requireNote: true,
      noteLabel: 'Repair completion note',
      noteHint: 'For example: repaired and quality checked',
      icon: Icons.build_circle_outlined,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _repairingAssignments.add(assignmentId));
    try {
      await context.read<AssetApi>().completeRepair(
        asset.id,
        assignmentId: assignmentId,
        expectedRevision: asset.revision,
        reason: result.note!,
      );
      if (!mounted) return;
      setState(() => _changed = true);
      AppSnack.success(context, 'Repair completed and stock restored.');
      await _load();
    } on DioException catch (error) {
      if (!mounted) return;
      final code = error.response?.data is Map
          ? (error.response?.data as Map)['error']?.toString()
          : null;
      AppSnack.error(
        context,
        code == 'asset_revision_conflict' || code == 'repair_already_completed'
            ? 'This repair changed elsewhere. Asset details were refreshed.'
            : 'Could not complete this repair. Review its current state.',
      );
      await _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not complete this repair.');
    } finally {
      if (mounted) {
        setState(() => _repairingAssignments.remove(assignmentId));
      }
    }
  }

  Future<void> _retire() async {
    final asset = _asset;
    if (asset == null) return;
    final result = await showAppConfirm(
      context,
      title: 'Retire asset',
      message:
          'Retiring ${asset.assetCode} removes it from available stock. Open custody must be resolved first.',
      confirmLabel: 'Retire asset',
      danger: true,
      requireNote: true,
      noteLabel: 'Retirement reason',
      noteHint: 'Enter the reason category',
      icon: Icons.archive_outlined,
    );
    if (!result.confirmed || !mounted) return;
    try {
      await context.read<AssetApi>().retireAsset(
        asset.id,
        expectedRevision: asset.revision,
        reasonCategory: 'retired',
        reason: result.note!,
      );
      if (!mounted) return;
      setState(() => _changed = true);
      AppSnack.success(context, 'Asset retired.');
      await _load();
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not retire this asset. Resolve open custody first.',
        );
      }
    }
  }

  void _close() => Navigator.of(context).pop(_changed);

  @override
  Widget build(BuildContext context) {
    final asset = _asset;
    return AppSideSheetScaffold(
      title: asset?.assetCode ?? 'Asset details',
      onClose: _close,
      actions: asset == null || widget.readOnly
          ? null
          : [
              AppButton(
                key: const ValueKey('asset-detail-edit'),
                label: _requiresSchemaUpgrade
                    ? 'Upgrade and edit'
                    : 'Edit asset',
                icon: _requiresSchemaUpgrade
                    ? Icons.upgrade_rounded
                    : Icons.edit_outlined,
                variant: AppButtonVariant.secondary,
                forceIconOnly: true,
                onPressed:
                    _publishedSchema == null ||
                        asset.operationalStatus == 'retired'
                    ? null
                    : _edit,
              ),
              AppButton(
                label: 'Adjust stock',
                icon: Icons.tune_rounded,
                variant: AppButtonVariant.secondary,
                forceIconOnly: true,
                onPressed: _adjustStock,
              ),
              AppButton(
                label: 'Retire',
                icon: Icons.archive_outlined,
                variant: AppButtonVariant.danger,
                forceIconOnly: true,
                onPressed: _retire,
              ),
            ],
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading && _asset == null) return const BrandLoadingView();
    if (_error != null && _asset == null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Asset details could not load',
          message: _error!,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    final asset = _asset!;
    final fields = (_schema?.fields ?? const [])
        .where((field) => field.scope == AssetFieldScope.assetDetails)
        .toList();
    final completedRepairAssignments = _timeline
        .where((event) => event.eventType == 'asset.repair_completed')
        .map((event) => event.assignmentId)
        .whereType<String>()
        .toSet();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(AppSpacing.lg),
        children: [
          FormSection(
            title: 'Register details',
            icon: Icons.inventory_2_outlined,
            children: [
              AssetLabelValue(label: 'Asset code', value: asset.assetCode),
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(label: 'Asset type', value: asset.assetTypeName),
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(label: 'Branch', value: asset.branchName ?? '—'),
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(
                label: 'Tracking mode',
                value: asset.trackingMode.label,
              ),
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(
                label: 'On-hand',
                value: assetQuantity(asset.onHandQuantity),
              ),
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(
                label: 'Assigned quantity',
                value: assetQuantity(asset.assignedQuantity),
              ),
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(
                label: 'Available',
                value: assetQuantity(asset.availableQuantity),
              ),
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(
                label: 'Status',
                value: assetStatusLabel(asset.operationalStatus),
              ),
            ],
          ),
          if (fields.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            FormSection(
              title: 'Asset Details',
              icon: Icons.fact_check_outlined,
              children: [
                for (var index = 0; index < fields.length; index++) ...[
                  if (index > 0) const SizedBox(height: AppSpacing.sm),
                  AssetLabelValue(
                    label: fields[index].label,
                    value: DynamicSchemaValueFormatter.display(
                      fields[index],
                      asset.fieldValues[fields[index].id],
                    ),
                  ),
                ],
              ],
            ),
          ],
          const SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Custody timeline',
            icon: Icons.timeline_rounded,
            children: [
              if (_timeline.isEmpty)
                Text(
                  'No custody events recorded.',
                  style: TextStyle(color: context.colors.textSecondary),
                )
              else
                for (var index = 0; index < _timeline.length; index++) ...[
                  _TimelineRow(
                    event: _timeline[index],
                    repairLoading:
                        _timeline[index].assignmentId != null &&
                        _repairingAssignments.contains(
                          _timeline[index].assignmentId,
                        ),
                    onCompleteRepair:
                        !widget.readOnly &&
                            asset.operationalStatus == 'in_repair' &&
                            _timeline[index].reasonCategory ==
                                'sent_for_repair' &&
                            _timeline[index].assignmentId != null &&
                            !completedRepairAssignments.contains(
                              _timeline[index].assignmentId,
                            )
                        ? () => _completeRepair(_timeline[index])
                        : null,
                  ),
                  if (index < _timeline.length - 1)
                    const SizedBox(height: AppSpacing.md),
                ],
            ],
          ),
        ],
      ),
    );
  }
}

/// Admin-only editor hosted from [AssetDetailSheet]. The form always renders
/// the current published Asset Details schema, while the detail sheet remains
/// free to display the record's frozen historical schema.
class AssetEditSheet extends StatefulWidget {
  const AssetEditSheet({
    super.key,
    required this.asset,
    required this.frozenSchema,
    required this.publishedSchema,
  });

  final AssetRecord asset;
  final AssetSchemaVersion frozenSchema;
  final AssetSchemaVersion publishedSchema;

  @override
  State<AssetEditSheet> createState() => _AssetEditSheetState();
}

class _AssetEditSheetState extends State<AssetEditSheet> {
  static const List<String> _editableStatuses = [
    'available',
    'in_repair',
    'lost',
    'written_off',
  ];

  final _location = TextEditingController();
  List<Branch> _branches = const [];
  late AssetSchemaVersion _currentSchema;
  late String? _assetSchemaVersionId;
  late int _expectedRevision;
  late String _sourceOperationalStatus;
  String? _branchId;
  late String _operationalStatus;
  Map<String, Object?> _values = {};
  Map<String, String> _fieldErrors = {};
  final Set<String> _touchedFieldIds = {};
  bool _branchTouched = false;
  bool _locationTouched = false;
  bool _statusTouched = false;
  bool _dirty = false;
  bool _loadingBranches = true;
  bool _saving = false;
  bool _refreshing = false;
  String? _loadError;
  String? _branchError;
  String? _locationError;
  String? _statusError;
  String? _conflictMessage;
  String? _submitError;

  List<AssetFieldDefinition> get _fields => _currentSchema.fields
      .where(
        (field) =>
            field.scope == AssetFieldScope.assetDetails && field.isActive,
      )
      .toList(growable: false);

  bool get _requiresUpgrade => _assetSchemaVersionId != _currentSchema.id;
  bool get _isRetired => _sourceOperationalStatus == 'retired';
  bool get _busy => _saving || _refreshing;

  List<String> get _statusOptions {
    final values = <String>{..._editableStatuses};
    if (!_editableStatuses.contains(_sourceOperationalStatus)) {
      values.add(_sourceOperationalStatus);
    }
    return values.toList(growable: false);
  }

  @override
  void initState() {
    super.initState();
    final asset = widget.asset;
    _currentSchema = widget.publishedSchema;
    _assetSchemaVersionId = asset.schemaVersionId;
    _expectedRevision = asset.revision;
    _branchId = asset.branchId;
    _sourceOperationalStatus = asset.operationalStatus;
    _operationalStatus = asset.operationalStatus;
    _location.text = asset.location ?? '';
    _values = _valuesForSchema(_currentSchema, source: asset.fieldValues);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _loadBranches();
    });
  }

  @override
  void dispose() {
    _location.dispose();
    super.dispose();
  }

  Map<String, Object?> _valuesForSchema(
    AssetSchemaVersion schema, {
    required Map<String, Object?> source,
    Map<String, Object?> preserved = const {},
  }) {
    final activeFields = schema.fields.where(
      (field) => field.scope == AssetFieldScope.assetDetails && field.isActive,
    );
    final existing = <String, Object?>{};
    for (final field in activeFields) {
      if (preserved.containsKey(field.id)) {
        existing[field.id] = preserved[field.id];
      } else if (source.containsKey(field.id) && source[field.id] != null) {
        existing[field.id] = source[field.id];
      }
    }
    return DynamicSchemaRules.initialValues(activeFields, existing: existing);
  }

  Future<void> _loadBranches() async {
    setState(() {
      _loadingBranches = true;
      _loadError = null;
    });
    try {
      final branches = [
        ...await context.read<BranchApi>().listAll(active: true),
      ];
      _ensureCurrentBranch(branches, widget.asset);
      if (!mounted) return;
      setState(() {
        _branches = branches;
        _loadingBranches = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loadingBranches = false;
        _loadError = 'Could not load branches. Please retry.';
      });
    }
  }

  void _ensureCurrentBranch(List<Branch> branches, AssetRecord asset) {
    final id = asset.branchId;
    if (id == null || branches.any((branch) => branch.id == id)) return;
    branches.add(
      Branch(
        id: id,
        name: '${asset.branchName ?? 'Current branch'} (inactive)',
        isActive: false,
      ),
    );
  }

  Future<void> _requestClose() async {
    if (_busy) return;
    if (!_dirty) {
      Navigator.of(context).pop(false);
      return;
    }
    final result = await showAppConfirm(
      context,
      title: 'Discard asset changes?',
      message:
          'Your branch, location, status and Asset Details changes will be lost.',
      confirmLabel: 'Discard changes',
      danger: true,
      icon: Icons.close_rounded,
    );
    if (result.confirmed && mounted) Navigator.of(context).pop(false);
  }

  Map<String, Object?> _submissionValues() {
    final activeIds = _fields.map((field) => field.id).toSet();
    final currentOnly = <String, Object?>{
      for (final entry in _values.entries)
        if (activeIds.contains(entry.key)) entry.key: entry.value,
    };
    return DynamicSchemaRules.submissionValues(
      _fields,
      currentOnly,
      scope: AssetFieldScope.assetDetails,
    );
  }

  Future<void> _submit() async {
    if (_busy || _isRetired) return;
    final fieldErrors = DynamicSchemaRules.validateAll(
      _fields,
      _values,
      scope: AssetFieldScope.assetDetails,
    );
    final branchError = _branchId == null ? 'Select a branch.' : null;
    setState(() {
      _fieldErrors = fieldErrors;
      _branchError = branchError;
      _locationError = null;
      _statusError = null;
      _submitError = null;
    });
    if (branchError != null || fieldErrors.isNotEmpty) {
      AppSnack.error(context, 'Check the highlighted asset fields.');
      return;
    }

    setState(() => _saving = true);
    try {
      await context.read<AssetApi>().updateAsset(
        widget.asset.id,
        expectedRevision: _expectedRevision,
        schemaVersionId: _currentSchema.id,
        branchId: _branchId,
        location: _location.text,
        operationalStatus:
            _operationalStatus != _sourceOperationalStatus &&
                _editableStatuses.contains(_operationalStatus)
            ? _operationalStatus
            : null,
        fieldValues: _submissionValues(),
      );
      if (!mounted) return;
      setState(() => _dirty = false);
      AppSnack.success(
        context,
        _requiresUpgrade
            ? 'Asset details upgraded to the latest schema.'
            : 'Asset details updated.',
      );
      Navigator.of(context).pop(true);
    } on DioException catch (error) {
      if (!mounted) return;
      final serverErrors = AssetApi.fieldErrorsFrom(error);
      _applyServerFieldErrors(serverErrors);
      final code = AssetApi.errorCode(error);
      final conflict =
          error.response?.statusCode == 409 ||
          const {
            'asset_revision_conflict',
            'schema_version_conflict',
          }.contains(code);
      setState(() {
        if (conflict) {
          _conflictMessage = _conflictText(code);
        } else {
          _submitError = _saveErrorText(code);
        }
      });
      AppSnack.error(
        context,
        conflict
            ? 'The asset changed. Your entries are preserved.'
            : _saveErrorText(code),
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitError = 'Could not save the asset. Please retry.';
      });
      AppSnack.error(context, 'Could not save the asset. Please retry.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _applyServerFieldErrors(Map<String, String> errors) {
    if (errors.isEmpty) return;
    final fieldIds = _fields.map((field) => field.id).toSet();
    setState(() {
      _fieldErrors = {
        ..._fieldErrors,
        for (final entry in errors.entries)
          if (fieldIds.contains(entry.key)) entry.key: entry.value,
      };
      _branchError = errors['branch_id'] ?? _branchError;
      _locationError = errors['location'] ?? _locationError;
      _statusError =
          errors['operational_status'] ?? errors['status'] ?? _statusError;
    });
  }

  Future<void> _refreshAfterConflict() async {
    if (_busy) return;
    setState(() {
      _refreshing = true;
      _submitError = null;
    });
    try {
      final api = context.read<AssetApi>();
      final results = await Future.wait([
        api.getAsset(widget.asset.id),
        api.getTypeSchema(widget.asset.assetTypeId),
      ]);
      final latest = results[0] as AssetRecord;
      final schema = results[1] as AssetSchemaVersion;
      final nextIds = schema.fields
          .where(
            (field) =>
                field.scope == AssetFieldScope.assetDetails && field.isActive,
          )
          .map((field) => field.id)
          .toSet();
      _touchedFieldIds.retainWhere(nextIds.contains);
      final preserved = <String, Object?>{
        for (final id in _touchedFieldIds)
          if (_values.containsKey(id)) id: _values[id],
      };
      final nextValues = _valuesForSchema(
        schema,
        source: latest.fieldValues,
        preserved: preserved,
      );
      final branches = [..._branches];
      _ensureCurrentBranch(branches, latest);
      if (!mounted) return;
      setState(() {
        _currentSchema = schema;
        _assetSchemaVersionId = latest.schemaVersionId;
        _expectedRevision = latest.revision;
        _sourceOperationalStatus = latest.operationalStatus;
        if (!_branchTouched) _branchId = latest.branchId;
        if (!_locationTouched) _location.text = latest.location ?? '';
        if (!_statusTouched) _operationalStatus = latest.operationalStatus;
        _branches = branches;
        _values = nextValues;
        _fieldErrors = {};
        _branchError = null;
        _locationError = null;
        _statusError = null;
        _conflictMessage = null;
        _submitError = latest.operationalStatus == 'retired'
            ? 'This asset is retired and can no longer be edited.'
            : null;
        _dirty =
            _branchTouched ||
            _locationTouched ||
            _statusTouched ||
            _touchedFieldIds.isNotEmpty;
      });
      AppSnack.info(
        context,
        'Latest revision loaded. Values entered in active fields were preserved.',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _submitError =
            'Could not load the latest asset revision. Your entries remain in this form.';
      });
    } finally {
      if (mounted) setState(() => _refreshing = false);
    }
  }

  String _conflictText(String code) => switch (code) {
    'schema_version_conflict' =>
      'The published Asset Details schema changed while this form was open. Your entries are preserved; load the latest revision and review the active fields.',
    'asset_retired' =>
      'This asset was retired while the form was open. Your entries are preserved for review.',
    _ =>
      'This asset was changed by another action. Your entries are preserved; load the latest revision before saving again.',
  };

  String _saveErrorText(String code) => switch (code) {
    'asset_retired' => 'A retired asset cannot be edited.',
    'lifecycle_status_is_system_managed' =>
      'This status is controlled by stock and custody actions.',
    'branch_not_found' => 'The selected branch is no longer available.',
    'asset_details_required_for_schema_upgrade' =>
      'Review the current Asset Details fields before upgrading.',
    _ => 'Could not save the asset. Check the fields and retry.',
  };

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: _requiresUpgrade ? 'Upgrade asset details' : 'Edit asset',
      onClose: _requestClose,
      body: Column(
        children: [
          if (_busy)
            const LinearProgressIndicator(
              minHeight: 3,
              semanticsLabel: 'Asset update in progress',
            ),
          Expanded(child: _body()),
        ],
      ),
      bottomNavigationBar: _footer(),
    );
  }

  Widget _body() {
    if (_loadingBranches) {
      return const BrandLoadingView(message: 'Loading asset fields…');
    }
    if (_loadError != null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Asset editor could not load',
          message: _loadError!,
          actionLabel: 'Retry',
          onAction: _loadBranches,
        ),
      );
    }
    return ListView(
      key: const ValueKey('asset-edit-form'),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        if (_requiresUpgrade) ...[
          FormSection(
            title: 'Schema upgrade required',
            icon: Icons.upgrade_rounded,
            children: [
              Align(
                alignment: Alignment.centerLeft,
                child: AppChip(
                  label:
                      'Revision ${widget.frozenSchema.revision} → ${_currentSchema.revision}',
                  variant: AppChipVariant.warning,
                  icon: Icons.schema_outlined,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              Text(
                'Saving will validate this asset against the latest published Asset Details fields. Historical values remain available in the custody record.',
                style: TextStyle(
                  color: context.colors.textSecondary,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_conflictMessage != null) ...[
          FormSection(
            title: 'Latest revision required',
            icon: Icons.sync_problem_rounded,
            children: [
              Text(
                _conflictMessage!,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: AppSpacing.md),
              AppButton(
                key: const ValueKey('asset-edit-refresh-conflict'),
                label: 'Load latest revision',
                icon: Icons.refresh_rounded,
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                loading: _refreshing,
                onPressed: _busy ? null : _refreshAfterConflict,
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_submitError != null) ...[
          FormSection(
            title: 'Changes were not saved',
            icon: Icons.error_outline_rounded,
            children: [
              Text(
                _submitError!,
                style: TextStyle(
                  color: context.colors.textSecondary,
                  height: 1.4,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        FormSection(
          title: 'Register details',
          icon: Icons.inventory_2_outlined,
          children: [
            AssetLabelValue(label: 'Asset code', value: widget.asset.assetCode),
            const SizedBox(height: AppSpacing.md),
            AppSearchableSelect<String?>(
              value: _branchId,
              label: 'Branch *',
              icon: Icons.apartment_outlined,
              items: [
                for (final branch in _branches)
                  AppSearchableItem<String?>(
                    branch.id,
                    branch.name,
                    searchText: branch.code,
                  ),
              ],
              onChanged: _busy
                  ? (_) {}
                  : (value) => setState(() {
                      _branchId = value;
                      _branchTouched = true;
                      _dirty = true;
                      _branchError = null;
                      _conflictMessage = null;
                    }),
            ),
            if (_branchError != null)
              _AssetEditFieldError(message: _branchError!),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _location,
              label: 'Location',
              icon: Icons.location_on_outlined,
              enabled: !_busy,
              errorText: _locationError,
              onChanged: (_) => setState(() {
                _locationTouched = true;
                _dirty = true;
                _locationError = null;
                _conflictMessage = null;
              }),
            ),
            const SizedBox(height: AppSpacing.md),
            AppSearchableSelect<String>(
              value: _operationalStatus,
              label: 'Operational status *',
              icon: Icons.rule_folder_outlined,
              items: [
                for (final status in _statusOptions)
                  AppSearchableItem<String>(
                    status,
                    _editableStatuses.contains(status)
                        ? assetStatusLabel(status)
                        : '${assetStatusLabel(status)} (system managed)',
                  ),
              ],
              onChanged: _busy
                  ? (_) {}
                  : (value) {
                      if (value == null) return;
                      setState(() {
                        _operationalStatus = value;
                        _statusTouched = true;
                        _dirty = true;
                        _statusError = null;
                        _conflictMessage = null;
                      });
                    },
            ),
            if (_statusError != null)
              _AssetEditFieldError(message: _statusError!),
          ],
        ),
        if (_fields.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Asset Details',
            icon: Icons.fact_check_outlined,
            children: [
              for (var index = 0; index < _fields.length; index++) ...[
                if (index > 0) const SizedBox(height: AppSpacing.md),
                DynamicSchemaField(
                  key: ValueKey('asset-edit-field-${_fields[index].id}'),
                  definition: _fields[index],
                  initialValue: _values[_fields[index].id],
                  values: _values,
                  errorText: _fieldErrors[_fields[index].id],
                  enabled: !_busy,
                  onPickAttachments: (field, current) =>
                      pickAndUploadAssetAttachments(
                        context,
                        api: context.read<AssetApi>(),
                        assetTypeId: widget.asset.assetTypeId,
                        field: field,
                        current: current,
                      ),
                  onChanged: (value) => setState(() {
                    if (value == null) {
                      _values.remove(_fields[index].id);
                    } else {
                      _values[_fields[index].id] = value;
                    }
                    _touchedFieldIds.add(_fields[index].id);
                    _fieldErrors.remove(_fields[index].id);
                    _conflictMessage = null;
                    _dirty = true;
                  }),
                ),
              ],
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.xxl),
      ],
    );
  }

  Widget _footer() {
    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: context.colors.surface,
          border: Border(top: BorderSide(color: context.colors.border)),
        ),
        padding: const EdgeInsets.fromLTRB(
          AppSpacing.lg,
          AppSpacing.md,
          AppSpacing.lg,
          AppSpacing.lg,
        ),
        child: Row(
          children: [
            Expanded(
              child: AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.secondary,
                fullWidth: true,
                keepLabelOnMobile: true,
                onPressed: _busy ? null : _requestClose,
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: AppButton(
                key: const ValueKey('asset-edit-submit'),
                label: _requiresUpgrade ? 'Upgrade asset' : 'Save changes',
                icon: _requiresUpgrade
                    ? Icons.upgrade_rounded
                    : Icons.save_outlined,
                fullWidth: true,
                keepLabelOnMobile: true,
                loading: _saving,
                onPressed: _busy || _isRetired || (!_dirty && !_requiresUpgrade)
                    ? null
                    : _submit,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _AssetEditFieldError extends StatelessWidget {
  const _AssetEditFieldError({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Padding(
        padding: const EdgeInsets.only(top: AppSpacing.xs),
        child: Text(
          message,
          style: const TextStyle(
            color: AppColors.error,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _TimelineRow extends StatelessWidget {
  const _TimelineRow({
    required this.event,
    this.onCompleteRepair,
    this.repairLoading = false,
  });

  final AssetTimelineEvent event;
  final VoidCallback? onCompleteRepair;
  final bool repairLoading;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          Icons.radio_button_checked_rounded,
          size: 16,
          color: context.colors.textSecondary,
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                assetEventLabel(event.eventType),
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                [
                  if ((event.actorName ?? '').isNotEmpty) event.actorName!,
                  if (event.occurredAt != null)
                    formatDateTime(event.occurredAt),
                ].join(' · '),
                style: TextStyle(
                  color: context.colors.textSecondary,
                  fontSize: 12,
                ),
              ),
              if (onCompleteRepair != null) ...[
                const SizedBox(height: AppSpacing.sm),
                AppButton(
                  label: 'Complete repair',
                  icon: Icons.build_circle_outlined,
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  loading: repairLoading,
                  onPressed: repairLoading ? null : onCompleteRepair,
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _StockAdjustment {
  const _StockAdjustment({
    required this.delta,
    required this.movementType,
    required this.reason,
  });

  final num delta;
  final String movementType;
  final String reason;
}

class _StockAdjustmentDialog extends StatefulWidget {
  const _StockAdjustmentDialog({required this.asset});

  final AssetRecord asset;

  @override
  State<_StockAdjustmentDialog> createState() => _StockAdjustmentDialogState();
}

class _StockAdjustmentDialogState extends State<_StockAdjustmentDialog> {
  final _quantity = TextEditingController();
  final _note = TextEditingController();
  String _reason = 'stock_count';
  String? _error;

  @override
  void dispose() {
    _quantity.dispose();
    _note.dispose();
    super.dispose();
  }

  void _submit() {
    final value = num.tryParse(_quantity.text.trim());
    if (value == null || value == 0) {
      setState(() => _error = 'Enter a positive or negative quantity change.');
      return;
    }
    final decimals = _quantity.text.trim().contains('.')
        ? _quantity.text.trim().split('.').last.length
        : 0;
    if (decimals > 3) {
      setState(() => _error = 'Use no more than 3 decimal places.');
      return;
    }
    if (widget.asset.isSerialized && value != value.round()) {
      setState(() => _error = 'Serialized assets use whole units only.');
      return;
    }
    if (_reason == 'found' && value < 0) {
      setState(() => _error = 'Found stock must increase the balance.');
      return;
    }
    if ((_reason == 'damaged' || _reason == 'write_off') && value > 0) {
      setState(() => _error = 'Write-off stock must reduce the balance.');
      return;
    }
    final movementType = switch (_reason) {
      'found' => 'stock_in',
      'damaged' || 'write_off' => 'write_off',
      _ => 'adjustment',
    };
    final reasonLabel = switch (_reason) {
      'found' => 'Found stock',
      'damaged' => 'Damaged stock',
      'write_off' => 'Write-off',
      _ => 'Stock count correction',
    };
    Navigator.of(context).pop(
      _StockAdjustment(
        delta: value,
        movementType: movementType,
        reason: _note.text.trim().isEmpty
            ? reasonLabel
            : '$reasonLabel: ${_note.text.trim()}',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Adjust ${widget.asset.assetCode} stock',
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: context.sectionTitleSize,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _quantity,
            label: 'Quantity change *',
            hint: 'Use a negative number to reduce stock',
            icon: Icons.numbers_outlined,
            keyboardType: const TextInputType.numberWithOptions(
              signed: true,
              decimal: true,
            ),
            errorText: _error,
          ),
          const SizedBox(height: AppSpacing.md),
          AppSearchableSelect<String>(
            value: _reason,
            label: 'Reason *',
            icon: Icons.rule_folder_outlined,
            items: const [
              AppSearchableItem('stock_count', 'Stock count correction'),
              AppSearchableItem('found', 'Found stock'),
              AppSearchableItem('damaged', 'Damaged stock'),
              AppSearchableItem('write_off', 'Write-off'),
            ],
            onChanged: (value) {
              if (value != null) setState(() => _reason = value);
            },
          ),
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            controller: _note,
            label: 'Note',
            icon: Icons.notes_rounded,
            maxLines: 3,
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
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
                  label: 'Apply adjustment',
                  icon: Icons.check_rounded,
                  keepLabelOnMobile: true,
                  onPressed: _submit,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
