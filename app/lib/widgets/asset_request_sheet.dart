import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../services/asset_api.dart';
import 'app_button.dart';
import 'asset_attachment_picker.dart';
import 'app_searchable_select.dart';
import 'app_side_sheet.dart';
import 'asset_ui.dart';
import 'brand_loading_view.dart';
import 'dynamic_schema_field.dart';
import 'empty_state.dart';
import 'form_section.dart';

Future<bool?> showEmployeeAssetRequestSheet(
  BuildContext context, {
  required AssetAssignment assignment,
  String? initialRequestType,
}) => showAppSideSheet<bool>(
  context,
  child: AssetEmployeeRequestSheet(
    assignment: assignment,
    initialRequestType: initialRequestType,
  ),
);

/// Employee request form shared by My Assets and an incorrect-handover action.
class AssetEmployeeRequestSheet extends StatefulWidget {
  const AssetEmployeeRequestSheet({
    super.key,
    required this.assignment,
    this.initialRequestType,
  });

  final AssetAssignment assignment;
  final String? initialRequestType;

  @override
  State<AssetEmployeeRequestSheet> createState() =>
      _AssetEmployeeRequestSheetState();
}

class _AssetEmployeeRequestSheetState extends State<AssetEmployeeRequestSheet> {
  AssetSchemaVersion? _schema;
  late String _requestType = widget.initialRequestType ?? 'return';
  Map<String, Object?> _values = {};
  Map<String, String> _errors = {};
  bool _loading = true;
  bool _saving = false;
  String? _error;

  AssetFieldScope get _scope =>
      _requestType == 'return' || _requestType == 'repair'
      ? AssetFieldScope.returnInspection
      : AssetFieldScope.incident;

  List<AssetFieldDefinition> get _fields => (_schema?.fields ?? const [])
      .where(
        (field) =>
            field.scope == _scope &&
            field.employeeInput &&
            field.visibility == AssetFieldVisibility.assignedEmployee,
      )
      .toList();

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
      final schema =
          widget.assignment.schema ??
          await context.read<AssetApi>().getTypeSchema(
            widget.assignment.assetTypeId,
          );
      if (!mounted) return;
      setState(() {
        _schema = schema;
        _values = DynamicSchemaRules.initialValues(
          schema.fields.where(
            (field) =>
                field.scope == _scope &&
                field.employeeInput &&
                field.visibility == AssetFieldVisibility.assignedEmployee,
          ),
        );
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load the request fields. Please retry.';
      });
    }
  }

  void _changeType(String? type) {
    if (type == null || type == _requestType) return;
    setState(() {
      _requestType = type;
      _values = DynamicSchemaRules.initialValues(
        (_schema?.fields ?? const []).where(
          (field) =>
              field.scope == _scope &&
              field.employeeInput &&
              field.visibility == AssetFieldVisibility.assignedEmployee,
        ),
      );
      _errors = {};
    });
  }

  Future<void> _submit() async {
    final schema = _schema;
    if (schema == null) return;
    final errors = DynamicSchemaRules.validateAll(
      _fields,
      _values,
      scope: _scope,
    );
    if (errors.isNotEmpty) {
      setState(() => _errors = errors);
      AppSnack.error(context, 'Check the highlighted request fields.');
      return;
    }
    setState(() => _saving = true);
    try {
      await context.read<AssetApi>().createRequest(
        assignmentId: widget.assignment.id,
        expectedAssignmentRevision: widget.assignment.revision,
        schemaVersionId: schema.id,
        requestType: _requestType,
        fieldValues: DynamicSchemaRules.submissionValues(
          _fields,
          _values,
          scope: _scope,
        ),
      );
      if (!mounted) return;
      AppSnack.success(
        context,
        '${assetRequestTypeLabel(_requestType)} request submitted.',
      );
      Navigator.of(context).pop(true);
    } on DioException catch (error) {
      if (!mounted) return;
      final fieldErrors = AssetApi.fieldErrorsFrom(error);
      if (fieldErrors.isNotEmpty) setState(() => _errors = fieldErrors);
      final code = AssetApi.errorCode(error);
      AppSnack.error(
        context,
        code == 'assignment_revision_conflict'
            ? 'This assignment changed. Close and reopen this form.'
            : code == 'open_request_exists'
            ? 'An open request already exists for this assignment.'
            : 'Could not submit the request. Please try again.',
      );
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not submit the request. Please try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Asset request',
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
                label: 'Submit request',
                icon: Icons.send_outlined,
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
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Request fields could not load',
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
          title: widget.assignment.assetCode,
          icon: Icons.inventory_2_outlined,
          children: [
            Text(
              widget.assignment.assetTypeName,
              style: TextStyle(
                color: context.colors.textPrimary,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            AppSearchableSelect<String?>(
              value: _requestType,
              label: 'Request type *',
              icon: Icons.support_agent_outlined,
              items: const [
                AppSearchableItem<String?>('return', 'Return'),
                AppSearchableItem<String?>('repair', 'Repair'),
                AppSearchableItem<String?>('replacement', 'Replacement'),
                AppSearchableItem<String?>('incident', 'Report incident'),
              ],
              onChanged: _changeType,
            ),
          ],
        ),
        if (_fields.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          FormSection(
            title: _scope.label,
            icon: _scope == AssetFieldScope.returnInspection
                ? Icons.assignment_return_outlined
                : Icons.report_problem_outlined,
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
                        assetTypeId: widget.assignment.assetTypeId,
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
