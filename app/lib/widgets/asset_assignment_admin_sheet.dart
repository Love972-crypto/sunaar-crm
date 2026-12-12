import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/inr_format.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../models/managed_user.dart';
import '../services/asset_api.dart';
import '../services/user_api.dart';
import '../state/app_state.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_confirm.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'asset_attachment_picker.dart';
import 'asset_ui.dart';
import 'brand_date_range_picker.dart';
import 'brand_loading_view.dart';
import 'dynamic_schema_field.dart';
import 'dynamic_schema_value.dart';
import 'empty_state.dart';
import 'form_section.dart';

Future<bool?> showAssetAssignmentAdminSheet(
  BuildContext context, {
  required String assignmentId,
  bool readOnly = false,
}) => showAppSideSheet<bool>(
  context,
  child: AssetAssignmentAdminSheet(
    assignmentId: assignmentId,
    readOnly: readOnly,
  ),
);

Future<bool?> showAssetRecoveryAdminSheet(
  BuildContext context, {
  required String recoveryId,
  bool readOnly = false,
}) => showAppSideSheet<bool>(
  context,
  child: AssetRecoveryAdminSheet(recoveryId: recoveryId, readOnly: readOnly),
);

class AssetAssignmentAdminSheet extends StatefulWidget {
  const AssetAssignmentAdminSheet({
    super.key,
    required this.assignmentId,
    this.readOnly = false,
  });

  final String assignmentId;
  final bool readOnly;

  @override
  State<AssetAssignmentAdminSheet> createState() =>
      _AssetAssignmentAdminSheetState();
}

enum _AssignmentAction { directReturn, transfer, replacement, recovery }

extension on _AssignmentAction {
  String get label => switch (this) {
    _AssignmentAction.directReturn => 'Direct return',
    _AssignmentAction.transfer => 'Transfer custody',
    _AssignmentAction.replacement => 'Replace asset',
    _AssignmentAction.recovery => 'Propose recovery',
  };

  String get submitLabel => switch (this) {
    _AssignmentAction.directReturn => 'Complete return',
    _AssignmentAction.transfer => 'Transfer custody',
    _AssignmentAction.replacement => 'Replace asset',
    _AssignmentAction.recovery => 'Propose recovery',
  };

  String get successMessage => switch (this) {
    _AssignmentAction.directReturn => 'Asset return completed.',
    _AssignmentAction.transfer => 'Custody transferred.',
    _AssignmentAction.replacement => 'Asset replaced.',
    _AssignmentAction.recovery => 'Recovery proposed.',
  };

  IconData get icon => switch (this) {
    _AssignmentAction.directReturn => Icons.assignment_return_outlined,
    _AssignmentAction.transfer => Icons.swap_horiz_rounded,
    _AssignmentAction.replacement => Icons.find_replace_rounded,
    _AssignmentAction.recovery => Icons.currency_rupee_rounded,
  };
}

class _AssetAssignmentAdminSheetState extends State<AssetAssignmentAdminSheet> {
  final _note = TextEditingController();
  final _expectedReturn = TextEditingController();
  final _recoveryAmount = TextEditingController();
  final _recoveryReason = TextEditingController();

  AssetAssignment? _assignment;
  AssetSchemaVersion? _replacementSchema;
  List<ManagedUser> _employees = const [];
  List<AssetRecord> _replacementAssets = const [];
  _AssignmentAction? _action;
  String _oldItemOutcome = 'returned_to_stock';
  String? _employeeId;
  String? _replacementAssetId;
  DateTime? _expectedReturnDate;
  Map<String, Object?> _returnValues = {};
  Map<String, Object?> _incidentValues = {};
  Map<String, String> _returnErrors = {};
  Map<String, String> _incidentErrors = {};
  String? _noteError;
  String? _amountError;
  String? _reasonError;
  String? _loadError;
  String? _actionError;
  String? _conflictMessage;
  bool _includeRecovery = false;
  bool _loading = true;
  bool _actionLoading = false;
  bool _saving = false;
  bool _dirty = false;
  bool _closing = false;
  int _actionGeneration = 0;

  AssetApi get _api => context.read<AssetApi>();
  UserApi get _userApi => context.read<UserApi>();

  List<AssetFieldDefinition> get _returnFields =>
      (_assignment?.schema?.fields ?? const [])
          .where(
            (field) =>
                field.isActive &&
                field.scope == AssetFieldScope.returnInspection,
          )
          .toList();

  List<AssetFieldDefinition> get _incidentFields =>
      (_replacementSchema?.fields ?? const [])
          .where(
            (field) =>
                field.isActive && field.scope == AssetFieldScope.incident,
          )
          .toList();

  List<AssetFieldDefinition> get _issueFields =>
      (_assignment?.schema?.fields ?? const [])
          .where(
            (field) =>
                field.isActive &&
                field.scope == AssetFieldScope.issue &&
                (_assignment?.fieldValues.containsKey(field.id) ?? false),
          )
          .toList();

  AssetRecord? get _replacementAsset {
    final id = _replacementAssetId;
    if (id == null) return null;
    for (final record in _replacementAssets) {
      if (record.id == id) return record;
    }
    return null;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _note.dispose();
    _expectedReturn.dispose();
    _recoveryAmount.dispose();
    _recoveryReason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
      _conflictMessage = null;
    });
    try {
      final assignment = await _api.getAssignment(widget.assignmentId);
      if (!mounted) return;
      setState(() {
        _assignment = assignment;
        _loading = false;
        _action = null;
        _dirty = false;
        _resetDraft(assignment);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Could not load this assignment. Please retry.';
      });
    }
  }

  void _resetDraft(AssetAssignment assignment) {
    _actionGeneration += 1;
    _actionLoading = false;
    _actionError = null;
    _replacementSchema = null;
    _employees = const [];
    _replacementAssets = const [];
    _employeeId = null;
    _replacementAssetId = null;
    _oldItemOutcome = 'returned_to_stock';
    _expectedReturnDate = null;
    _expectedReturn.clear();
    _note.clear();
    _recoveryAmount.clear();
    _recoveryReason.clear();
    _includeRecovery = false;
    _returnErrors = {};
    _incidentErrors = {};
    _noteError = null;
    _amountError = null;
    _reasonError = null;
    final fields = (assignment.schema?.fields ?? const []).where(
      (field) => field.scope == AssetFieldScope.returnInspection,
    );
    _returnValues = DynamicSchemaRules.initialValues(fields);
    _incidentValues = {};
  }

  Future<void> _selectAction(_AssignmentAction? next) async {
    if (next == null || next == _action || _saving) return;
    if (_dirty && !await _confirmDiscard('Switch operational action?')) return;
    final assignment = _assignment;
    if (assignment == null || !mounted) return;
    setState(() {
      _resetDraft(assignment);
      _action = next;
      _dirty = false;
      _actionLoading =
          next == _AssignmentAction.transfer ||
          next == _AssignmentAction.replacement;
    });
    final generation = _actionGeneration;
    if (next == _AssignmentAction.transfer) {
      await _loadEmployees(generation);
    } else if (next == _AssignmentAction.replacement) {
      await _loadReplacementSetup(generation);
    }
  }

  Future<void> _loadEmployees(int generation) async {
    try {
      final rows = await _userApi.listAll(active: true);
      if (!mounted || generation != _actionGeneration) return;
      final currentEmployeeId = _assignment?.employeeId;
      setState(() {
        _employees = rows
            .where(
              (employee) =>
                  employee.id != currentEmployeeId &&
                  employee.role != 'super_admin',
            )
            .toList();
        _actionLoading = false;
      });
    } catch (_) {
      if (!mounted || generation != _actionGeneration) return;
      setState(() {
        _actionLoading = false;
        _actionError = 'Active employees could not load. Please retry.';
      });
    }
  }

  Future<void> _loadReplacementSetup(int generation) async {
    final assignment = _assignment;
    if (assignment == null) return;
    try {
      final schemaFuture = _api.getTypeSchema(assignment.assetTypeId);
      final assetsFuture = _listAllTypeAssets(assignment.assetTypeId);
      final schema = await schemaFuture;
      final records = await assetsFuture;
      if (!mounted || generation != _actionGeneration) return;
      final eligible = records
          .where(
            (record) =>
                record.id != assignment.assetId &&
                record.schemaVersionId == schema.id &&
                record.availableQuantity >= assignment.quantity &&
                record.isAvailable &&
                const {
                  'available',
                  'partially_assigned',
                }.contains(record.operationalStatus),
          )
          .toList();
      setState(() {
        _replacementSchema = schema;
        _replacementAssets = eligible;
        _incidentValues = DynamicSchemaRules.initialValues(
          schema.fields.where(
            (field) => field.scope == AssetFieldScope.incident,
          ),
        );
        _actionLoading = false;
      });
    } catch (_) {
      if (!mounted || generation != _actionGeneration) return;
      setState(() {
        _actionLoading = false;
        _actionError =
            'Replacement stock or its current schema could not load. Please retry.';
      });
    }
  }

  Future<List<AssetRecord>> _listAllTypeAssets(String assetTypeId) async {
    final records = <AssetRecord>[];
    var pageNumber = 1;
    while (true) {
      final page = await _api.listAssets(
        assetTypeId: assetTypeId,
        page: pageNumber,
        limit: 50,
      );
      records.addAll(page.data);
      if (page.data.isEmpty || records.length >= page.total) break;
      pageNumber += 1;
    }
    return records;
  }

  Future<void> _selectReplacementAsset(String? id) async {
    if (id == null) return;
    setState(() {
      _actionLoading = true;
      _actionError = null;
    });
    try {
      final latest = await _api.getAsset(id);
      final schema = _replacementSchema;
      final assignment = _assignment;
      if (schema == null ||
          assignment == null ||
          latest.assetTypeId != assignment.assetTypeId ||
          latest.schemaVersionId != schema.id ||
          latest.availableQuantity < assignment.quantity ||
          !latest.isAvailable) {
        throw StateError('replacement_unavailable');
      }
      if (!mounted) return;
      setState(() {
        _replacementAssets = [
          for (final record in _replacementAssets)
            if (record.id == latest.id) latest else record,
        ];
        _replacementAssetId = latest.id;
        _actionLoading = false;
        _dirty = true;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _replacementAssetId = null;
        _actionLoading = false;
        _actionError =
            'That replacement is no longer available. Choose another record.';
      });
    }
  }

  Future<void> _pickExpectedReturn() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final picked = await showBrandDatePicker(
      context,
      initial: _expectedReturnDate ?? today,
      firstDate: today,
      lastDate: DateTime(today.year + 20, today.month, today.day),
      title: 'Expected return date',
    );
    if (picked != null && mounted) {
      setState(() {
        _expectedReturnDate = DateUtils.dateOnly(picked);
        _expectedReturn.text = formatDate(picked);
        _dirty = true;
      });
    }
  }

  void _clearExpectedReturn() {
    setState(() {
      _expectedReturnDate = null;
      _expectedReturn.clear();
      _dirty = true;
    });
  }

  Future<void> _retryActionSetup() async {
    final action = _action;
    if (action == null) return;
    setState(() {
      _actionError = null;
      _actionLoading = true;
      _actionGeneration += 1;
    });
    final generation = _actionGeneration;
    if (action == _AssignmentAction.transfer) {
      await _loadEmployees(generation);
    } else if (action == _AssignmentAction.replacement) {
      await _loadReplacementSetup(generation);
    }
  }

  Future<bool> _confirmDiscard(String title) async {
    final result = await showAppConfirm(
      context,
      title: title,
      message: 'Entered values and uploaded evidence will not be submitted.',
      confirmLabel: 'Discard changes',
      danger: true,
      icon: Icons.warning_amber_rounded,
    );
    return result.confirmed;
  }

  Future<void> _cancelAction() async {
    if (_dirty && !await _confirmDiscard('Discard this action?')) return;
    final assignment = _assignment;
    if (assignment == null || !mounted) return;
    setState(() {
      _resetDraft(assignment);
      _action = null;
      _dirty = false;
      _conflictMessage = null;
    });
  }

  Future<void> _close() async {
    if (_closing || _saving) return;
    _closing = true;
    try {
      if (_dirty) {
        if (!await _confirmDiscard('Close without submitting?') || !mounted) {
          return;
        }
        setState(() => _dirty = false);
        await WidgetsBinding.instance.endOfFrame;
      }
      if (mounted) Navigator.of(context).pop();
    } finally {
      _closing = false;
    }
  }

  Future<void> _reloadAfterConflict() async {
    if (_dirty && !await _confirmDiscard('Reload latest assignment?')) return;
    if (!mounted) return;
    setState(() {
      _dirty = false;
      _action = null;
    });
    await _load();
  }

  bool get _canSubmit {
    final assignment = _assignment;
    final action = _action;
    if (assignment == null ||
        action == null ||
        !assignment.isOpen ||
        _saving ||
        _actionLoading ||
        _actionError != null) {
      return false;
    }
    return switch (action) {
      _AssignmentAction.directReturn =>
        (assignment.schemaVersionId ?? '').isNotEmpty &&
            assignment.schema != null,
      _AssignmentAction.transfer => _employeeId != null,
      _AssignmentAction.replacement =>
        _replacementAsset != null &&
            _replacementSchema != null &&
            assignment.schema != null &&
            (assignment.schemaVersionId ?? '').isNotEmpty,
      _AssignmentAction.recovery => true,
    };
  }

  String? _validateRecoveryAmount() {
    final text = _recoveryAmount.text.trim();
    final value = num.tryParse(text);
    if (text.isEmpty || value == null || value <= 0) {
      return 'Enter a recovery amount greater than zero.';
    }
    if (text.contains('.') && text.split('.').last.length > 2) {
      return 'Use no more than 2 decimal places.';
    }
    return null;
  }

  String _canonicalRecoveryAmount() =>
      num.parse(_recoveryAmount.text.trim()).toStringAsFixed(2);

  bool _validate() {
    final action = _action;
    if (action == null) return false;
    var valid = true;
    final returnErrors = <String, String>{};
    final incidentErrors = <String, String>{};
    String? noteError;
    String? amountError;
    String? reasonError;

    if (action == _AssignmentAction.directReturn ||
        action == _AssignmentAction.replacement) {
      returnErrors.addAll(
        DynamicSchemaRules.validateAll(
          _returnFields,
          _returnValues,
          scope: AssetFieldScope.returnInspection,
        ),
      );
      if (_oldItemOutcome == 'employee_keeps' && _note.text.trim().length < 2) {
        noteError = 'Enter the documented waiver reason.';
      }
      valid = valid && returnErrors.isEmpty && noteError == null;
    }
    if (action == _AssignmentAction.replacement) {
      incidentErrors.addAll(
        DynamicSchemaRules.validateAll(
          _incidentFields,
          _incidentValues,
          scope: AssetFieldScope.incident,
        ),
      );
      valid = valid && incidentErrors.isEmpty && _replacementAsset != null;
    }
    if (action == _AssignmentAction.recovery ||
        (action == _AssignmentAction.replacement && _includeRecovery)) {
      amountError = _validateRecoveryAmount();
      if (_recoveryReason.text.trim().length < 2) {
        reasonError = 'Enter the recovery reason.';
      }
      valid = valid && amountError == null && reasonError == null;
    }

    setState(() {
      _returnErrors = returnErrors;
      _incidentErrors = incidentErrors;
      _noteError = noteError;
      _amountError = amountError;
      _reasonError = reasonError;
    });
    return valid;
  }

  Future<void> _submit() async {
    final assignment = _assignment;
    final action = _action;
    if (assignment == null || action == null || !_validate()) {
      if (mounted) {
        AppSnack.error(context, 'Check the highlighted action fields.');
      }
      return;
    }
    setState(() {
      _saving = true;
      _conflictMessage = null;
    });
    try {
      switch (action) {
        case _AssignmentAction.directReturn:
          await _api.returnAssignment(
            assignment.id,
            expectedRevision: assignment.revision,
            expectedAssetRevision: assignment.assetRevision,
            schemaVersionId: assignment.schemaVersionId!,
            outcome: _oldItemOutcome,
            fieldValues: DynamicSchemaRules.submissionValues(
              _returnFields,
              _returnValues,
              scope: AssetFieldScope.returnInspection,
            ),
            note: _note.text,
          );
        case _AssignmentAction.transfer:
          await _api.transferAssignment(
            assignment.id,
            expectedRevision: assignment.revision,
            expectedAssetRevision: assignment.assetRevision,
            newEmployeeId: _employeeId!,
            expectedReturnDate: _expectedReturnDate == null
                ? null
                : _ymd(_expectedReturnDate!),
            note: _note.text,
          );
        case _AssignmentAction.replacement:
          final replacement = _replacementAsset!;
          await _api.replaceAssignment(
            assignment.id,
            oldAssetId: assignment.assetId,
            replacementAssetId: replacement.id,
            expectedRevision: assignment.revision,
            expectedOldAssetRevision: assignment.assetRevision,
            expectedNewAssetRevision: replacement.revision,
            returnSchemaVersionId: assignment.schemaVersionId!,
            replacementSchemaVersionId: _replacementSchema!.id,
            oldItemOutcome: _oldItemOutcome,
            returnFieldValues: DynamicSchemaRules.submissionValues(
              _returnFields,
              _returnValues,
              scope: AssetFieldScope.returnInspection,
            ),
            incidentFieldValues: DynamicSchemaRules.submissionValues(
              _incidentFields,
              _incidentValues,
              scope: AssetFieldScope.incident,
            ),
            expectedReturnDate: _expectedReturnDate == null
                ? null
                : _ymd(_expectedReturnDate!),
            note: _note.text,
            recovery: _includeRecovery
                ? {
                    'amount': _canonicalRecoveryAmount(),
                    'reason': _recoveryReason.text.trim(),
                  }
                : null,
          );
        case _AssignmentAction.recovery:
          await _api.createRecovery(
            assignmentId: assignment.id,
            expectedAssignmentRevision: assignment.revision,
            amount: _canonicalRecoveryAmount(),
            reason: _recoveryReason.text,
          );
      }
      if (!mounted) return;
      setState(() => _dirty = false);
      AppSnack.success(context, action.successMessage);
      Navigator.of(context).pop(true);
    } on DioException catch (error) {
      if (!mounted) return;
      _applyServerFieldErrors(AssetApi.fieldErrorsFrom(error));
      final code = AssetApi.errorCode(error);
      if (_isConflict(code)) {
        setState(() {
          _conflictMessage =
              'The assignment, stock, or schema changed. Your entries are preserved. Reload the latest data before retrying.';
        });
      }
      AppSnack.error(context, _messageFor(code));
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          action == _AssignmentAction.replacement
              ? 'Replacement failed. No stock or custody change was applied.'
              : 'Could not complete this action. Please retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _applyServerFieldErrors(Map<String, String> errors) {
    if (errors.isEmpty) return;
    final returnIds = _returnFields.map((field) => field.id).toSet();
    final incidentIds = _incidentFields.map((field) => field.id).toSet();
    setState(() {
      _returnErrors = {
        ..._returnErrors,
        for (final entry in errors.entries)
          if (returnIds.contains(entry.key)) entry.key: entry.value,
      };
      _incidentErrors = {
        ..._incidentErrors,
        for (final entry in errors.entries)
          if (incidentIds.contains(entry.key)) entry.key: entry.value,
      };
      _noteError = errors['note'] ?? _noteError;
      _amountError = errors['amount'] ?? _amountError;
      _reasonError = errors['reason'] ?? _reasonError;
    });
  }

  bool _isConflict(String code) => const {
    'assignment_revision_conflict',
    'asset_revision_conflict',
    'schema_version_conflict',
    'asset_schema_upgrade_required',
    'insufficient_stock',
    'serialized_asset_already_assigned',
    'replacement_asset_retired',
  }.contains(code);

  String _messageFor(String code) => switch (code) {
    'assignment_revision_conflict' ||
    'asset_revision_conflict' ||
    'schema_version_conflict' ||
    'asset_schema_upgrade_required' =>
      'The assignment or schema changed. Review the latest data and retry.',
    'insufficient_stock' || 'serialized_asset_already_assigned' =>
      'Replacement availability changed. Choose another record.',
    'employee_not_found' => 'The selected employee is no longer active.',
    'assignment_already_closed' => 'This custody assignment is already closed.',
    'employee_acknowledgement_required' =>
      'Employee acknowledgement is required before recovery approval.',
    _ =>
      _action == _AssignmentAction.replacement
          ? 'Replacement failed. No stock or custody change was applied.'
          : 'Could not complete this action. Please retry.',
  };

  @override
  Widget build(BuildContext context) {
    final assignment = _assignment;
    final hasEditor =
        assignment != null &&
        assignment.isOpen &&
        !widget.readOnly &&
        _action != null;
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: AppSideSheetScaffold(
        title: assignment?.assetCode ?? 'Assignment details',
        onClose: _close,
        bottomNavigationBar: !hasEditor
            ? null
            : Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Row(
                  children: [
                    Expanded(
                      child: AppButton(
                        label: 'Cancel action',
                        variant: AppButtonVariant.secondary,
                        keepLabelOnMobile: true,
                        onPressed: _saving ? null : _cancelAction,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: AppButton(
                        key: const Key('asset_assignment_submit'),
                        label: _action!.submitLabel,
                        icon: _action!.icon,
                        loading: _saving,
                        keepLabelOnMobile: true,
                        onPressed: _canSubmit ? _submit : null,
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
    if (_loading && _assignment == null) return const BrandLoadingView();
    if (_loadError != null && _assignment == null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Assignment details could not load',
          message: _loadError!,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    final assignment = _assignment!;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.xxl + MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        if (_loading) ...[
          const BrandLoadingView(size: 36),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_loadError != null) ...[
          EmptyState(
            embedded: true,
            icon: Icons.cloud_off_outlined,
            title: 'Latest assignment could not load',
            message: _loadError!,
            actionLabel: 'Retry',
            onAction: _load,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        _summary(assignment),
        if (_issueFields.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          _handoverDetails(assignment),
        ],
        if (assignment.isOpen && !widget.readOnly) ...[
          const SizedBox(height: AppSpacing.md),
          _actionSelector(),
          if (_conflictMessage != null) ...[
            const SizedBox(height: AppSpacing.md),
            EmptyState(
              embedded: true,
              icon: Icons.sync_problem_outlined,
              title: 'Refresh required',
              message: _conflictMessage!,
              actionLabel: 'Reload latest',
              onAction: _reloadAfterConflict,
            ),
          ],
          if (_actionLoading) ...[
            const SizedBox(height: AppSpacing.md),
            const BrandLoadingView(size: 42),
          ] else if (_actionError != null) ...[
            const SizedBox(height: AppSpacing.md),
            EmptyState(
              embedded: true,
              icon: Icons.cloud_off_outlined,
              title: 'Action setup could not load',
              message: _actionError!,
              actionLabel: 'Retry',
              onAction: _retryActionSetup,
            ),
          ] else ...[
            ..._actionSections(),
          ],
        ] else if (!assignment.isOpen) ...[
          const SizedBox(height: AppSpacing.md),
          const EmptyState(
            embedded: true,
            icon: Icons.task_alt_rounded,
            title: 'Custody closed',
            message: 'This historical assignment has no open custody action.',
          ),
        ],
      ],
    );
  }

  Widget _summary(AssetAssignment assignment) => FormSection(
    title: 'Assignment summary',
    icon: Icons.assignment_ind_outlined,
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: AppChip(
          label: assetStatusLabel(assignment.status),
          variant: assetStatusVariant(assignment.status),
          icon: assetStatusIcon(assignment.status),
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      AssetLabelValue(
        label: 'Employee code',
        value: _display(assignment.employeeCode),
      ),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(label: 'Employee', value: assignment.employeeName),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(label: 'Branch', value: _display(assignment.branchName)),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(label: 'Asset code', value: assignment.assetCode),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(label: 'Asset type', value: assignment.assetTypeName),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(
        label: 'Quantity',
        value: assetQuantity(assignment.quantity),
      ),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(label: 'Issue date', value: _date(assignment.issueDate)),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(
        label: 'Expected return',
        value: _date(assignment.expectedReturnDate),
      ),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(
        label: 'Acknowledgement',
        value: assetStatusLabel(assignment.acknowledgementState),
      ),
      if (!assignment.isOpen) ...[
        const SizedBox(height: AppSpacing.sm),
        AssetLabelValue(
          label: 'Closure reason',
          value: assetStatusLabel(assignment.closureReason ?? 'closed'),
        ),
        const SizedBox(height: AppSpacing.sm),
        AssetLabelValue(
          label: 'Closed on',
          value: _dateTime(assignment.closedAt),
        ),
      ],
    ],
  );

  Widget _handoverDetails(AssetAssignment assignment) => FormSection(
    title: 'Issue / Handover',
    icon: Icons.fact_check_outlined,
    children: [
      for (var index = 0; index < _issueFields.length; index++) ...[
        if (index > 0) const SizedBox(height: AppSpacing.sm),
        AssetLabelValue(
          label: _issueFields[index].label,
          value: DynamicSchemaValueFormatter.display(
            _issueFields[index],
            assignment.fieldValues[_issueFields[index].id],
          ),
        ),
      ],
    ],
  );

  Widget _actionSelector() => FormSection(
    title: 'Operational action',
    icon: Icons.build_circle_outlined,
    children: [
      AppSearchableSelect<_AssignmentAction?>(
        key: const Key('asset_assignment_action'),
        value: _action,
        label: 'Choose action',
        icon: _action?.icon ?? Icons.bolt_outlined,
        items: [
          for (final action in _AssignmentAction.values)
            AppSearchableItem<_AssignmentAction?>(
              action,
              action.label,
              icon: action.icon,
            ),
        ],
        onChanged: _selectAction,
      ),
    ],
  );

  List<Widget> _actionSections() => switch (_action) {
    _AssignmentAction.directReturn => [
      const SizedBox(height: AppSpacing.md),
      _returnSection(title: 'Return / Inspection'),
    ],
    _AssignmentAction.transfer => [
      const SizedBox(height: AppSpacing.md),
      _transferSection(),
    ],
    _AssignmentAction.replacement => [
      const SizedBox(height: AppSpacing.md),
      _replacementSetupSection(),
      const SizedBox(height: AppSpacing.md),
      _returnSection(title: 'Old item return / inspection'),
      const SizedBox(height: AppSpacing.md),
      _incidentSection(),
      const SizedBox(height: AppSpacing.md),
      _optionalRecoverySection(),
    ],
    _AssignmentAction.recovery => [
      const SizedBox(height: AppSpacing.md),
      _recoverySection(title: 'Recovery proposal'),
    ],
    null => const [],
  };

  Widget _returnSection({required String title}) => FormSection(
    title: title,
    icon: Icons.assignment_return_outlined,
    children: [
      AppSearchableSelect<String>(
        value: _oldItemOutcome,
        label: 'Old item outcome *',
        icon: Icons.rule_folder_outlined,
        items: const [
          AppSearchableItem('returned_to_stock', 'Returned to stock'),
          AppSearchableItem('sent_for_repair', 'Sent for repair'),
          AppSearchableItem('written_off', 'Written off'),
          AppSearchableItem('lost', 'Lost'),
          AppSearchableItem('employee_keeps', 'Employee keeps item'),
        ],
        onChanged: (value) {
          if (value == null) return;
          setState(() {
            _oldItemOutcome = value;
            _noteError = null;
            _dirty = true;
          });
        },
      ),
      const SizedBox(height: AppSpacing.md),
      AppTextField(
        controller: _note,
        label: _oldItemOutcome == 'employee_keeps'
            ? 'Documented waiver reason *'
            : 'Action note',
        hint: 'Record inspection or custody context',
        icon: Icons.notes_rounded,
        maxLines: 3,
        errorText: _noteError,
        enabled: !_saving,
        onChanged: (_) => setState(() {
          _noteError = null;
          _dirty = true;
        }),
      ),
      if (_returnFields.isEmpty) ...[
        const SizedBox(height: AppSpacing.md),
        const EmptyState(
          embedded: true,
          icon: Icons.fact_check_outlined,
          title: 'No return fields configured',
          message: 'The saved assignment schema requires no inspection fields.',
        ),
      ] else ...[
        for (var index = 0; index < _returnFields.length; index++) ...[
          const SizedBox(height: AppSpacing.md),
          _dynamicField(
            _returnFields[index],
            _returnValues,
            _returnErrors,
            incident: false,
          ),
        ],
      ],
    ],
  );

  Widget _transferSection() => FormSection(
    title: 'Transfer custody',
    icon: Icons.swap_horiz_rounded,
    children: [
      if (_employees.isEmpty)
        const EmptyState(
          embedded: true,
          icon: Icons.people_outline_rounded,
          title: 'No eligible active employees',
          message:
              'Invite or reactivate an employee before transferring custody.',
        )
      else
        AppSearchableSelect<String?>(
          key: const Key('asset_transfer_employee'),
          value: _employeeId,
          label: 'New employee *',
          icon: Icons.badge_outlined,
          items: [
            for (final employee in _employees)
              AppSearchableItem<String?>(
                employee.id,
                '${employee.empCode ?? 'No code'} - ${employee.name}',
                searchText:
                    '${employee.branchName ?? ''} ${employee.email ?? ''}',
              ),
          ],
          onChanged: (value) => setState(() {
            _employeeId = value;
            _dirty = true;
          }),
        ),
      const SizedBox(height: AppSpacing.md),
      _expectedReturnField(),
      const SizedBox(height: AppSpacing.md),
      AppTextField(
        controller: _note,
        label: 'Transfer note',
        hint: 'Record custody transfer context',
        icon: Icons.notes_rounded,
        maxLines: 3,
        enabled: !_saving,
        onChanged: (_) => setState(() => _dirty = true),
      ),
    ],
  );

  Widget _replacementSetupSection() => FormSection(
    title: 'Replacement handover',
    icon: Icons.find_replace_rounded,
    children: [
      if (_replacementAssets.isEmpty)
        const EmptyState(
          embedded: true,
          icon: Icons.inventory_2_outlined,
          title: 'No eligible replacement stock',
          message:
              'Add or upgrade available stock for this asset type before replacing custody.',
        )
      else
        AppSearchableSelect<String?>(
          key: const Key('asset_replacement_record'),
          value: _replacementAssetId,
          label: 'Replacement asset *',
          icon: Icons.inventory_2_outlined,
          items: [
            for (final record in _replacementAssets)
              AppSearchableItem<String?>(
                record.id,
                record.assetCode,
                searchText:
                    '${record.assetTypeName} ${record.branchName ?? ''} ${record.location ?? ''}',
              ),
          ],
          onChanged: _selectReplacementAsset,
        ),
      const SizedBox(height: AppSpacing.md),
      _expectedReturnField(),
    ],
  );

  Widget _incidentSection() => FormSection(
    title: 'Incident / Replacement',
    icon: Icons.report_problem_outlined,
    children: [
      if (_incidentFields.isEmpty)
        const EmptyState(
          embedded: true,
          icon: Icons.fact_check_outlined,
          title: 'No replacement fields configured',
          message: 'The current published schema requires no incident fields.',
        )
      else
        for (var index = 0; index < _incidentFields.length; index++) ...[
          if (index > 0) const SizedBox(height: AppSpacing.md),
          _dynamicField(
            _incidentFields[index],
            _incidentValues,
            _incidentErrors,
            incident: true,
          ),
        ],
    ],
  );

  Widget _optionalRecoverySection() => FormSection(
    title: 'Optional recovery',
    icon: Icons.currency_rupee_rounded,
    children: [
      CheckboxListTile(
        value: _includeRecovery,
        onChanged: _saving
            ? null
            : (value) => setState(() {
                _includeRecovery = value == true;
                _amountError = null;
                _reasonError = null;
                _dirty = true;
              }),
        controlAffinity: ListTileControlAffinity.leading,
        contentPadding: EdgeInsets.zero,
        dense: true,
        title: const Text('Include recovery in this atomic replacement'),
      ),
      if (_includeRecovery) ...[
        const SizedBox(height: AppSpacing.sm),
        _recoveryFields(),
      ],
    ],
  );

  Widget _recoverySection({required String title}) => FormSection(
    title: title,
    icon: Icons.currency_rupee_rounded,
    children: [_recoveryFields()],
  );

  Widget _recoveryFields() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      AppTextField(
        key: const Key('asset_recovery_amount'),
        controller: _recoveryAmount,
        label: 'Recovery amount (INR) *',
        hint: '0.00',
        icon: Icons.currency_rupee_rounded,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        inputFormatters: const [_MoneyInputFormatter()],
        errorText: _amountError,
        enabled: !_saving,
        onChanged: (_) => setState(() {
          _amountError = null;
          _dirty = true;
        }),
      ),
      const SizedBox(height: AppSpacing.md),
      AppTextField(
        controller: _recoveryReason,
        label: 'Recovery reason *',
        hint: 'Record the incident and recovery basis',
        icon: Icons.notes_rounded,
        maxLines: 3,
        errorText: _reasonError,
        enabled: !_saving,
        onChanged: (_) => setState(() {
          _reasonError = null;
          _dirty = true;
        }),
      ),
    ],
  );

  Widget _expectedReturnField() => AppTextField(
    controller: _expectedReturn,
    label: 'Expected return date',
    hint: 'Select a date',
    icon: Icons.event_available_outlined,
    readOnly: true,
    enabled: !_saving,
    onTap: _pickExpectedReturn,
    suffixIcon: _expectedReturnDate == null
        ? null
        : IconButton(
            tooltip: 'Clear expected return date',
            onPressed: _saving ? null : _clearExpectedReturn,
            icon: const Icon(Icons.close_rounded),
          ),
  );

  Widget _dynamicField(
    AssetFieldDefinition field,
    Map<String, Object?> values,
    Map<String, String> errors, {
    required bool incident,
  }) => DynamicSchemaField(
    key: ValueKey('${incident ? 'incident' : 'return'}:${field.id}'),
    definition: field,
    initialValue: values[field.id],
    values: values,
    errorText: errors[field.id],
    enabled: !_saving,
    onPickAttachments: (definition, current) => pickAndUploadAssetAttachments(
      context,
      api: _api,
      assetTypeId: _assignment!.assetTypeId,
      field: definition,
      current: current,
    ),
    onChanged: (value) => setState(() {
      if (value == null) {
        values.remove(field.id);
      } else {
        values[field.id] = value;
      }
      errors.remove(field.id);
      _dirty = true;
    }),
  );
}

enum _RecoveryAdminDecision { approve, approveOverride, waive }

extension on _RecoveryAdminDecision {
  String get label => switch (this) {
    _RecoveryAdminDecision.approve => 'Approve recovery',
    _RecoveryAdminDecision.approveOverride =>
      'Approve with super-admin override',
    _RecoveryAdminDecision.waive => 'Waive recovery',
  };

  String get submitLabel => switch (this) {
    _RecoveryAdminDecision.approve => 'Approve recovery',
    _RecoveryAdminDecision.approveOverride => 'Approve with override',
    _RecoveryAdminDecision.waive => 'Waive recovery',
  };

  IconData get icon => switch (this) {
    _RecoveryAdminDecision.approve => Icons.verified_outlined,
    _RecoveryAdminDecision.approveOverride =>
      Icons.admin_panel_settings_outlined,
    _RecoveryAdminDecision.waive => Icons.archive_outlined,
  };
}

class AssetRecoveryAdminSheet extends StatefulWidget {
  const AssetRecoveryAdminSheet({
    super.key,
    required this.recoveryId,
    this.readOnly = false,
  });

  final String recoveryId;
  final bool readOnly;

  @override
  State<AssetRecoveryAdminSheet> createState() =>
      _AssetRecoveryAdminSheetState();
}

class _AssetRecoveryAdminSheetState extends State<AssetRecoveryAdminSheet> {
  final _waiverReason = TextEditingController();
  final _overrideReason = TextEditingController();

  AssetRecovery? _recovery;
  _RecoveryAdminDecision? _decision;
  String? _waiverReasonError;
  String? _overrideReasonError;
  String? _loadError;
  String? _conflictMessage;
  bool _loading = true;
  bool _saving = false;
  bool _dirty = false;
  bool _closing = false;

  AssetApi get _api => context.read<AssetApi>();
  String get _role => context.read<AppState>().currentUser?.role ?? '';
  bool get _isSuperAdmin => _role == 'super_admin';
  bool get _canDecide =>
      !widget.readOnly && const {'super_admin', 'admin'}.contains(_role);

  bool _isActionable(AssetRecovery recovery) =>
      const {'proposed', 'acknowledged', 'disputed'}.contains(recovery.status);

  bool _isAcknowledged(AssetRecovery recovery) =>
      recovery.employeeResponse == 'acknowledged' ||
      recovery.status == 'acknowledged';

  List<_RecoveryAdminDecision> _decisionOptions(AssetRecovery recovery) {
    final options = <_RecoveryAdminDecision>[];
    if (_isAcknowledged(recovery)) {
      options.add(_RecoveryAdminDecision.approve);
    } else if (_isSuperAdmin) {
      options.add(_RecoveryAdminDecision.approveOverride);
    }
    options.add(_RecoveryAdminDecision.waive);
    return options;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _load();
    });
  }

  @override
  void dispose() {
    _waiverReason.dispose();
    _overrideReason.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final recovery = await _api.getRecovery(widget.recoveryId);
      if (!mounted) return;
      setState(() {
        _recovery = recovery;
        _loading = false;
        _decision = null;
        _waiverReason.clear();
        _overrideReason.clear();
        _waiverReasonError = null;
        _overrideReasonError = null;
        _conflictMessage = null;
        _dirty = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _loadError = 'Could not load this recovery. Please retry.';
      });
    }
  }

  Future<bool> _confirmDiscard(String title) async {
    final result = await showAppConfirm(
      context,
      title: title,
      message: 'The selected decision and entered reason will be discarded.',
      confirmLabel: 'Discard changes',
      danger: true,
      icon: Icons.warning_amber_rounded,
    );
    return result.confirmed;
  }

  Future<void> _close() async {
    if (_closing || _saving) return;
    _closing = true;
    try {
      if (_dirty) {
        if (!await _confirmDiscard('Close without deciding?') || !mounted) {
          return;
        }
        setState(() => _dirty = false);
        await WidgetsBinding.instance.endOfFrame;
      }
      if (mounted) Navigator.of(context).pop();
    } finally {
      _closing = false;
    }
  }

  Future<void> _reloadAfterConflict() async {
    if (_dirty && !await _confirmDiscard('Reload latest recovery?')) return;
    if (mounted) await _load();
  }

  void _selectDecision(_RecoveryAdminDecision? value) {
    if (value == null || _saving) return;
    setState(() {
      _decision = value;
      _waiverReasonError = null;
      _overrideReasonError = null;
      _dirty = true;
    });
  }

  bool _validateDecision() {
    final decision = _decision;
    String? waiverError;
    String? overrideError;
    if (decision == _RecoveryAdminDecision.waive &&
        _waiverReason.text.trim().length < 2) {
      waiverError = 'Enter the waiver reason.';
    }
    if (decision == _RecoveryAdminDecision.approveOverride &&
        _overrideReason.text.trim().length < 2) {
      overrideError = 'Enter the mandatory super-admin override reason.';
    }
    setState(() {
      _waiverReasonError = waiverError;
      _overrideReasonError = overrideError;
    });
    return decision != null && waiverError == null && overrideError == null;
  }

  Future<void> _submit() async {
    final recovery = _recovery;
    final decision = _decision;
    if (recovery == null ||
        decision == null ||
        !_canDecide ||
        !_isActionable(recovery) ||
        !_validateDecision()) {
      if (mounted) {
        AppSnack.error(context, 'Check the highlighted decision fields.');
      }
      return;
    }
    setState(() {
      _saving = true;
      _conflictMessage = null;
    });
    try {
      await _api.decideRecovery(
        recovery.id,
        expectedRevision: recovery.revision,
        decision: decision == _RecoveryAdminDecision.waive
            ? 'waive'
            : 'approve',
        reason: decision == _RecoveryAdminDecision.waive
            ? _waiverReason.text
            : null,
        overrideReason: decision == _RecoveryAdminDecision.approveOverride
            ? _overrideReason.text
            : null,
      );
      if (!mounted) return;
      setState(() => _dirty = false);
      AppSnack.success(
        context,
        decision == _RecoveryAdminDecision.waive
            ? 'Asset recovery waived.'
            : 'Asset recovery approved.',
      );
      Navigator.of(context).pop(true);
    } on DioException catch (error) {
      if (!mounted) return;
      _applyRecoveryFieldErrors(AssetApi.fieldErrorsFrom(error));
      final code = AssetApi.errorCode(error);
      if (const {
        'recovery_revision_conflict',
        'invalid_recovery_state',
        'employee_acknowledgement_required',
      }.contains(code)) {
        setState(() {
          _conflictMessage =
              'The recovery or employee response changed. Your decision and reason are preserved. Reload the latest data before retrying.';
        });
      }
      AppSnack.error(context, _recoveryErrorMessage(code));
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not save this recovery decision. Please retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _applyRecoveryFieldErrors(Map<String, String> errors) {
    if (errors.isEmpty) return;
    setState(() {
      _waiverReasonError = errors['reason'] ?? _waiverReasonError;
      _overrideReasonError = errors['override_reason'] ?? _overrideReasonError;
    });
  }

  String _recoveryErrorMessage(String code) => switch (code) {
    'recovery_revision_conflict' || 'invalid_recovery_state' =>
      'This recovery changed. Review the latest response and retry.',
    'employee_acknowledgement_required' =>
      'Employee acknowledgement is required for normal approval.',
    'override_reason_required' =>
      'Enter the mandatory super-admin override reason.',
    'reason_required' => 'Enter the waiver reason.',
    'not_found' => 'This recovery is no longer available.',
    _ => 'Could not save this recovery decision. Please retry.',
  };

  bool get _canSubmit {
    final recovery = _recovery;
    return recovery != null &&
        _canDecide &&
        _isActionable(recovery) &&
        _decision != null &&
        !_saving;
  }

  @override
  Widget build(BuildContext context) {
    final recovery = _recovery;
    final showDecisionActions =
        recovery != null && _canDecide && _isActionable(recovery);
    return PopScope(
      canPop: !_dirty && !_saving,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _close();
      },
      child: AppSideSheetScaffold(
        title: recovery?.assetCode ?? 'Asset recovery',
        onClose: _close,
        bottomNavigationBar: !showDecisionActions
            ? null
            : Padding(
                padding: const EdgeInsets.all(AppSpacing.md),
                child: Row(
                  children: [
                    Expanded(
                      child: AppButton(
                        label: 'Close',
                        variant: AppButtonVariant.secondary,
                        keepLabelOnMobile: true,
                        onPressed: _saving ? null : _close,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: AppButton(
                        key: const Key('asset_recovery_decision_submit'),
                        label: _decision?.submitLabel ?? 'Submit decision',
                        icon: _decision?.icon ?? Icons.gavel_outlined,
                        loading: _saving,
                        keepLabelOnMobile: true,
                        onPressed: _canSubmit ? _submit : null,
                      ),
                    ),
                  ],
                ),
              ),
        body: _recoveryBody(),
      ),
    );
  }

  Widget _recoveryBody() {
    if (_loading && _recovery == null) return const BrandLoadingView();
    if (_loadError != null && _recovery == null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Recovery details could not load',
          message: _loadError!,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    final recovery = _recovery!;
    return ListView(
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      padding: EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.lg,
        AppSpacing.xxl + MediaQuery.viewInsetsOf(context).bottom,
      ),
      children: [
        if (_loading) ...[
          const BrandLoadingView(size: 36),
          const SizedBox(height: AppSpacing.md),
        ],
        if (_loadError != null) ...[
          EmptyState(
            embedded: true,
            icon: Icons.cloud_off_outlined,
            title: 'Latest recovery could not load',
            message: _loadError!,
            actionLabel: 'Retry',
            onAction: _load,
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        _recoveryProposal(recovery),
        const SizedBox(height: AppSpacing.md),
        _employeeRecoveryResponse(recovery),
        if (_conflictMessage != null) ...[
          const SizedBox(height: AppSpacing.md),
          EmptyState(
            embedded: true,
            icon: Icons.sync_problem_outlined,
            title: 'Refresh required',
            message: _conflictMessage!,
            actionLabel: 'Reload latest',
            onAction: _reloadAfterConflict,
          ),
        ],
        if (_isActionable(recovery) && _canDecide) ...[
          const SizedBox(height: AppSpacing.md),
          _recoveryDecisionSection(recovery),
        ] else if (_isActionable(recovery)) ...[
          const SizedBox(height: AppSpacing.md),
          const EmptyState(
            embedded: true,
            icon: Icons.visibility_outlined,
            title: 'Read-only recovery',
            message: 'Only an admin can approve or waive this recovery.',
          ),
        ] else ...[
          const SizedBox(height: AppSpacing.md),
          EmptyState(
            embedded: true,
            icon: Icons.task_alt_rounded,
            title: 'Decision recorded',
            message:
                'This recovery is ${assetStatusLabel(recovery.status).toLowerCase()} and cannot be decided again.',
          ),
        ],
      ],
    );
  }

  Widget _recoveryProposal(AssetRecovery recovery) => FormSection(
    title: 'Recovery proposal',
    icon: Icons.currency_rupee_rounded,
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: AppChip(
          label: assetStatusLabel(recovery.status),
          variant: assetStatusVariant(recovery.status),
          icon: assetStatusIcon(recovery.status),
        ),
      ),
      const SizedBox(height: AppSpacing.md),
      AssetLabelValue(label: 'Asset code', value: _display(recovery.assetCode)),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(
        label: 'Proposed amount',
        value: _recoveryMoney(recovery.proposedAmount),
      ),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(
        label: 'Outstanding amount',
        value: _recoveryMoney(recovery.outstandingAmount),
      ),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(
        label: 'Proposal reason',
        value: _display(recovery.reasonCategory),
      ),
      const SizedBox(height: AppSpacing.sm),
      AssetLabelValue(
        label: 'Proposed on',
        value: _dateTime(recovery.proposedAt),
      ),
      if (recovery.decidedAt != null) ...[
        const SizedBox(height: AppSpacing.sm),
        AssetLabelValue(
          label: 'Decided on',
          value: _dateTime(recovery.decidedAt),
        ),
      ],
    ],
  );

  Widget _employeeRecoveryResponse(AssetRecovery recovery) {
    final response = recovery.employeeResponse?.trim();
    final effectiveResponse = response == null || response.isEmpty
        ? (const {'acknowledged', 'disputed'}.contains(recovery.status)
              ? recovery.status
              : null)
        : response;
    return FormSection(
      title: 'Employee response',
      icon: Icons.person_search_outlined,
      children: [
        AssetLabelValue(
          label: 'Response',
          value: effectiveResponse == null
              ? 'No response yet'
              : assetStatusLabel(effectiveResponse),
        ),
        const SizedBox(height: AppSpacing.sm),
        AssetLabelValue(
          label: 'Approval gate',
          value: _isAcknowledged(recovery)
              ? 'Employee acknowledgement received'
              : 'Employee acknowledgement pending',
        ),
      ],
    );
  }

  Widget _recoveryDecisionSection(AssetRecovery recovery) {
    final acknowledged = _isAcknowledged(recovery);
    return FormSection(
      title: 'Admin decision',
      icon: Icons.gavel_outlined,
      children: [
        if (!acknowledged) ...[
          EmptyState(
            embedded: true,
            icon: recovery.employeeResponse == 'disputed'
                ? Icons.report_problem_outlined
                : Icons.hourglass_top_rounded,
            title: recovery.employeeResponse == 'disputed'
                ? 'Employee disputed this recovery'
                : 'Employee acknowledgement pending',
            message: _isSuperAdmin
                ? 'Normal approval is locked. A super-admin may use the explicit override path with a mandatory reason, or waive the recovery.'
                : 'Approval stays locked until acknowledgement. You may waive the recovery with a reason.',
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        AppSearchableSelect<_RecoveryAdminDecision?>(
          key: const Key('asset_recovery_admin_decision'),
          value: _decision,
          label: 'Decision *',
          icon: _decision?.icon ?? Icons.rule_folder_outlined,
          items: [
            for (final option in _decisionOptions(recovery))
              AppSearchableItem<_RecoveryAdminDecision?>(
                option,
                option.label,
                icon: option.icon,
              ),
          ],
          onChanged: _selectDecision,
        ),
        if (_decision == _RecoveryAdminDecision.waive) ...[
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const Key('asset_recovery_waiver_reason'),
            controller: _waiverReason,
            label: 'Waiver reason *',
            hint: 'Document why the recovery is being waived',
            icon: Icons.notes_rounded,
            maxLines: 4,
            inputFormatters: [LengthLimitingTextInputFormatter(1000)],
            errorText: _waiverReasonError,
            enabled: !_saving,
            onChanged: (_) => setState(() {
              _waiverReasonError = null;
              _dirty = true;
            }),
          ),
        ],
        if (_decision == _RecoveryAdminDecision.approveOverride) ...[
          const SizedBox(height: AppSpacing.md),
          AppTextField(
            key: const Key('asset_recovery_override_reason'),
            controller: _overrideReason,
            label: 'Super-admin override reason *',
            hint: 'Document why approval cannot wait for acknowledgement',
            icon: Icons.admin_panel_settings_outlined,
            maxLines: 4,
            inputFormatters: [LengthLimitingTextInputFormatter(1000)],
            errorText: _overrideReasonError,
            enabled: !_saving,
            onChanged: (_) => setState(() {
              _overrideReasonError = null;
              _dirty = true;
            }),
          ),
        ],
      ],
    );
  }
}

class _MoneyInputFormatter extends TextInputFormatter {
  const _MoneyInputFormatter();

  static final RegExp _pattern = RegExp(r'^\d{0,12}(?:\.\d{0,2})?$');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) => _pattern.hasMatch(newValue.text) ? newValue : oldValue;
}

String _ymd(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';

String _display(String? value) {
  final text = value?.trim() ?? '';
  return text.isEmpty ? '-' : text;
}

String _date(DateTime? value) {
  final text = formatDate(value);
  return text.isEmpty ? '-' : text;
}

String _dateTime(DateTime? value) {
  final text = formatDateTime(value);
  return text.isEmpty ? '-' : text;
}

String _recoveryMoney(String? value) {
  final amount = num.tryParse(value ?? '');
  return amount == null ? 'Restricted' : 'INR ${inr(amount)}';
}
