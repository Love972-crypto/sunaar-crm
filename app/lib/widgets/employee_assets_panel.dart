import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/asset_diagnostics.dart';
import '../core/auto_refresh.dart';
import '../core/date_format.dart';
import '../core/responsive.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../models/managed_user.dart';
import '../services/asset_api.dart';
import '../services/user_api.dart';
import 'app_button.dart';
import 'app_paged_picker.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';
import 'asset_attachment_picker.dart';
import 'asset_assignment_admin_sheet.dart';
import 'asset_ui.dart';
import 'brand_date_range_picker.dart';
import 'dynamic_schema_field.dart';
import 'empty_state.dart';
import 'form_section.dart';
import 'paged_list_view.dart';

/// Opens the public, keyboard-safe batch handover surface. A successful issue
/// resolves `true`; dismiss/cancel resolves null. Employee creation is never
/// part of this transaction, so an issue failure cannot roll back onboarding.
Future<bool?> showBatchAssetIssueSheet(
  BuildContext context, {
  required String employeeId,
  required String employeeName,
}) => showAppSideSheet<bool>(
  context,
  child: BatchAssetIssueSheet(
    employeeId: employeeId,
    employeeName: employeeName,
  ),
);

/// Admin Register/Assignments launcher: choose an active employee, then open
/// the same prefilled atomic batch handover used after invite success.
Future<bool?> showAssetIssueLauncher(BuildContext context) async {
  final employee = await showAppPagedPicker<ManagedUser>(
    context,
    title: 'Choose employee',
    searchLabel: 'Search employees',
    searchHint: 'Search Emp code, name, email or mobile',
    fetch: (search, page, limit, cancelToken) async {
      final result = await context.read<UserApi>().list(
        search: search,
        active: true,
        excludeOwner: true,
        page: page,
        limit: limit,
        cancelToken: cancelToken,
      );
      return PagedResult(result.items, result.total);
    },
    itemKey: (employee) => employee.id,
    titleFor: (employee) =>
        '${employee.empCode ?? 'No code'} · ${employee.name}',
    subtitleFor: (employee) {
      final branch = employee.branchName?.trim();
      return branch == null || branch.isEmpty ? 'Branch not assigned' : branch;
    },
    emptyTitle: 'No active employees',
    emptyMessage: 'Invite or reactivate an employee before issuing assets.',
    leadingIcon: Icons.badge_outlined,
    onError: (error, stackTrace, elapsed) => reportAssetFailure(
      'asset_issue.employee_picker',
      error,
      stackTrace,
      elapsed: elapsed,
    ),
    debugId: 'asset-employee-picker',
  );
  if (employee == null || !context.mounted) return null;
  return showBatchAssetIssueSheet(
    context,
    employeeId: employee.id,
    employeeName: employee.name,
  );
}

/// Public integration point for post-invite `Assign assets` and Employee 360.
class BatchAssetIssueSheet extends StatefulWidget {
  const BatchAssetIssueSheet({
    super.key,
    required this.employeeId,
    required this.employeeName,
  });

  final String employeeId;
  final String employeeName;

  @override
  State<BatchAssetIssueSheet> createState() => _BatchAssetIssueSheetState();
}

class _BatchAssetIssueSheetState extends State<BatchAssetIssueSheet> {
  final List<_IssueLineDraft> _lines = [];
  final _issueDateText = TextEditingController();
  final _expectedReturnText = TextEditingController();
  bool _loadingAssetSchema = false;
  bool _saving = false;
  DateTime _issueDate = DateTime.now();
  DateTime? _expectedReturnDate;

  @override
  void initState() {
    super.initState();
    _syncDateText();
  }

  @override
  void dispose() {
    for (final line in _lines) {
      line.dispose();
    }
    _issueDateText.dispose();
    _expectedReturnText.dispose();
    super.dispose();
  }

  Future<void> _pickAsset() async {
    final asset = await showAppPagedPicker<AssetRecord>(
      context,
      title: 'Add available asset',
      searchLabel: 'Search available assets',
      searchHint: 'Search asset code, type, branch or serial number',
      fetch: (search, page, limit, cancelToken) async {
        final result = await context.read<AssetApi>().listAssets(
          search: search,
          availableOnly: true,
          page: page,
          limit: limit,
          cancelToken: cancelToken,
        );
        return PagedResult(result.data, result.total);
      },
      itemKey: (asset) => asset.id,
      titleFor: (asset) => asset.assetCode,
      subtitleFor: (asset) {
        final branch = asset.branchName?.trim();
        final parts = <String>[
          asset.assetTypeName,
          if (branch != null && branch.isNotEmpty) branch,
          '${assetQuantity(asset.availableQuantity)} available',
        ];
        return parts.join(' · ');
      },
      isEnabled: (asset) => !_lines.any((line) => line.asset.id == asset.id),
      disabledHint: 'Already added to this handover',
      emptyTitle: 'No available assets',
      emptyMessage:
          'No asset with available stock is visible in your current scope.',
      noResultsTitle: 'No matching available assets',
      noResultsMessage:
          'Try another asset code, type, branch or serial number.',
      leadingIcon: Icons.inventory_2_outlined,
      onError: (error, stackTrace, elapsed) => reportAssetFailure(
        'asset_issue.available_asset_picker',
        error,
        stackTrace,
        elapsed: elapsed,
      ),
      debugId: 'available-asset-picker',
    );
    if (asset != null && mounted) await _addLine(asset);
  }

  Future<void> _addLine(AssetRecord asset) async {
    if (_lines.any((line) => line.asset.id == asset.id)) return;
    setState(() => _loadingAssetSchema = true);
    final stopwatch = Stopwatch()..start();
    try {
      final schema = await context.read<AssetApi>().getTypeSchema(
        asset.assetTypeId,
      );
      if (!mounted) return;
      final fields = schema.fields
          .where((field) => field.scope == AssetFieldScope.issue)
          .toList();
      setState(() {
        _lines.add(
          _IssueLineDraft(
            asset: asset,
            schema: schema,
            values: DynamicSchemaRules.initialValues(fields),
          ),
        );
        _loadingAssetSchema = false;
      });
    } catch (error, stackTrace) {
      reportAssetFailure(
        'asset_issue.load_schema',
        error,
        stackTrace,
        elapsed: stopwatch.elapsed,
      );
      if (!mounted) return;
      setState(() => _loadingAssetSchema = false);
      AppSnack.error(
        context,
        'Could not load ${asset.assetTypeName} handover fields.',
      );
    } finally {
      stopwatch.stop();
    }
  }

  Future<void> _pickIssueDate() async {
    final picked = await showBrandDatePicker(
      context,
      initial: _issueDate,
      firstDate: DateTime.now().subtract(const Duration(days: 365)),
      lastDate: DateTime.now().add(const Duration(days: 30)),
      title: 'Issue date',
    );
    if (picked != null && mounted) {
      setState(() {
        _issueDate = picked;
        _syncDateText();
      });
    }
  }

  Future<void> _pickExpectedReturn() async {
    final picked = await showBrandDatePicker(
      context,
      initial: _expectedReturnDate ?? _issueDate,
      firstDate: _issueDate,
      lastDate: DateTime(_issueDate.year + 20),
      title: 'Expected return date',
    );
    if (picked != null && mounted) {
      setState(() {
        _expectedReturnDate = picked;
        _syncDateText();
      });
    }
  }

  void _syncDateText() {
    _issueDateText.text = formatDate(_issueDate);
    _expectedReturnText.text = formatDate(_expectedReturnDate);
  }

  Future<void> _submit() async {
    if (_lines.isEmpty) {
      AppSnack.warning(context, 'Add at least one asset line.');
      return;
    }
    var invalid = false;
    setState(() {
      for (final line in _lines) {
        final fields = line.schema.fields.where(
          (field) => field.scope == AssetFieldScope.issue,
        );
        line.errors = DynamicSchemaRules.validateAll(
          fields,
          line.values,
          scope: AssetFieldScope.issue,
        );
        final quantity = num.tryParse(line.quantity.text);
        if (quantity == null || quantity < 1) {
          line.quantityError = 'Enter a quantity of 1 or more.';
        } else if (quantity > line.asset.availableQuantity) {
          line.quantityError =
              'Only ${line.asset.availableQuantity} available.';
        } else if (line.asset.isSerialized && quantity != 1) {
          line.quantityError = 'Serialized assets must have quantity 1.';
        } else if (line.quantity.text.contains('.') &&
            line.quantity.text.split('.').last.length > 3) {
          line.quantityError = 'Use no more than 3 decimal places.';
        } else {
          line.quantityError = null;
        }
        invalid =
            invalid || line.errors.isNotEmpty || line.quantityError != null;
      }
    });
    if (invalid) {
      AppSnack.error(context, 'Check the highlighted handover fields.');
      return;
    }

    setState(() => _saving = true);
    final stopwatch = Stopwatch()..start();
    try {
      await context.read<AssetApi>().batchIssue(
        employeeId: widget.employeeId,
        issueDate: _ymd(_issueDate),
        expectedReturnDate: _expectedReturnDate == null
            ? null
            : _ymd(_expectedReturnDate!),
        lines: [
          for (final line in _lines)
            {
              'asset_record_id': line.asset.id,
              'expected_revision': line.asset.revision,
              'schema_version_id': line.schema.id,
              'quantity': num.parse(line.quantity.text),
              'field_values': DynamicSchemaRules.submissionValues(
                line.schema.fields,
                line.values,
                scope: AssetFieldScope.issue,
              ),
            },
        ],
      );
      if (!mounted) return;
      AppSnack.success(context, 'Assets issued to ${widget.employeeName}.');
      Navigator.of(context).pop(true);
    } on DioException catch (error, stackTrace) {
      reportAssetFailure(
        'asset_issue.batch_submit',
        error,
        stackTrace,
        elapsed: stopwatch.elapsed,
      );
      if (!mounted) return;
      final fieldErrors = AssetApi.fieldErrorsFrom(error);
      if (fieldErrors.isNotEmpty) {
        setState(() {
          for (final line in _lines) {
            line.errors = {
              ...line.errors,
              for (final entry in fieldErrors.entries)
                if (entry.key.startsWith('${line.asset.id}.'))
                  entry.key.substring(line.asset.id.length + 1): entry.value,
            };
          }
        });
      }
      final code = AssetApi.errorCode(error);
      AppSnack.error(
        context,
        code == 'insufficient_stock'
            ? 'Available stock changed. Review the quantities and try again.'
            : code == 'schema_version_conflict'
            ? 'The asset fields changed. Reopen this handover to continue.'
            : 'Could not issue assets. No asset line was changed.',
      );
    } catch (error, stackTrace) {
      reportAssetFailure(
        'asset_issue.batch_submit',
        error,
        stackTrace,
        elapsed: stopwatch.elapsed,
      );
      if (mounted) {
        AppSnack.error(
          context,
          'Could not issue assets. No asset line was changed.',
        );
      }
    } finally {
      stopwatch.stop();
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppSideSheetScaffold(
      title: 'Assign assets',
      onClose: () => Navigator.of(context).maybePop(),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: context.screenWidth <= 359
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppButton(
                    label: 'Cancel',
                    variant: AppButtonVariant.secondary,
                    fullWidth: true,
                    keepLabelOnMobile: true,
                    onPressed: _saving
                        ? null
                        : () => Navigator.of(context).maybePop(),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  AppButton(
                    label: 'Issue assets',
                    icon: Icons.assignment_turned_in_outlined,
                    loading: _saving,
                    fullWidth: true,
                    keepLabelOnMobile: true,
                    onPressed: _saving || _loadingAssetSchema ? null : _submit,
                  ),
                ],
              )
            : Row(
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
                      label: 'Issue assets',
                      icon: Icons.assignment_turned_in_outlined,
                      loading: _saving,
                      keepLabelOnMobile: true,
                      onPressed: _saving || _loadingAssetSchema
                          ? null
                          : _submit,
                    ),
                  ),
                ],
              ),
      ),
      body: _body(),
    );
  }

  Widget _body() {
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
          title: widget.employeeName,
          icon: Icons.badge_outlined,
          children: [
            AppButton(
              label: 'Add available asset',
              icon: Icons.add_circle_outline_rounded,
              variant: AppButtonVariant.secondary,
              fullWidth: true,
              keepLabelOnMobile: true,
              loading: _loadingAssetSchema,
              onPressed: _saving || _loadingAssetSchema ? null : _pickAsset,
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _issueDateText,
              label: 'Issue date *',
              icon: Icons.event_outlined,
              readOnly: true,
              onTap: _pickIssueDate,
            ),
            const SizedBox(height: AppSpacing.md),
            AppTextField(
              controller: _expectedReturnText,
              label: 'Expected return date',
              icon: Icons.event_available_outlined,
              readOnly: true,
              suffixIcon: _expectedReturnDate == null
                  ? null
                  : IconButton(
                      tooltip: 'Clear expected return date',
                      icon: const Icon(Icons.close_rounded, size: 18),
                      onPressed: () => setState(() {
                        _expectedReturnDate = null;
                        _syncDateText();
                      }),
                    ),
              onTap: _pickExpectedReturn,
            ),
          ],
        ),
        if (_lines.isEmpty) ...[
          const SizedBox(height: AppSpacing.xl),
          const EmptyState(
            embedded: true,
            icon: Icons.inventory_2_outlined,
            title: 'No asset lines added',
            message: 'Choose an available asset to build this handover.',
          ),
        ] else
          for (var index = 0; index < _lines.length; index++) ...[
            const SizedBox(height: AppSpacing.md),
            _issueLine(index, _lines[index]),
          ],
      ],
    );
  }

  Widget _issueLine(int index, _IssueLineDraft line) {
    final fields = line.schema.fields
        .where((field) => field.scope == AssetFieldScope.issue)
        .toList();
    return FormSection(
      title: '${index + 1}. ${line.asset.assetCode}',
      icon: Icons.inventory_2_outlined,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                '${line.asset.assetTypeName} · ${assetQuantity(line.asset.availableQuantity)} available',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: context.colors.textSecondary),
              ),
            ),
            IconButton(
              tooltip: 'Remove ${line.asset.assetCode}',
              onPressed: _saving
                  ? null
                  : () => setState(() {
                      final removed = _lines.removeAt(index);
                      removed.dispose();
                    }),
              icon: const Icon(Icons.delete_outline_rounded),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        AppTextField(
          controller: line.quantity,
          label: 'Quantity *',
          icon: Icons.numbers_outlined,
          enabled: !line.asset.isSerialized,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          errorText: line.quantityError,
        ),
        for (final field in fields) ...[
          const SizedBox(height: AppSpacing.md),
          DynamicSchemaField(
            key: ValueKey('${line.asset.id}:${field.id}'),
            definition: field,
            initialValue: line.values[field.id],
            values: line.values,
            errorText: line.errors[field.id],
            enabled: !_saving,
            onPickAttachments: (field, current) =>
                pickAndUploadAssetAttachments(
                  context,
                  api: context.read<AssetApi>(),
                  assetTypeId: line.asset.assetTypeId,
                  field: field,
                  current: current,
                ),
            onChanged: (value) => setState(() {
              if (value == null) {
                line.values.remove(field.id);
              } else {
                line.values[field.id] = value;
              }
              line.errors.remove(field.id);
            }),
          ),
        ],
      ],
    );
  }
}

class _IssueLineDraft {
  _IssueLineDraft({
    required this.asset,
    required this.schema,
    required this.values,
  }) : quantity = TextEditingController(text: '1');

  final AssetRecord asset;
  final AssetSchemaVersion schema;
  final Map<String, Object?> values;
  final TextEditingController quantity;
  Map<String, String> errors = {};
  String? quantityError;

  void dispose() => quantity.dispose();
}

/// Reusable Employee 360 Assets tab. It owns no route or app shell and can be
/// inserted directly into the existing full-route `TabBarView`.
class EmployeeAssetsPanel extends StatefulWidget {
  const EmployeeAssetsPanel({
    super.key,
    required this.employeeId,
    this.employeeName,
    this.readOnly = false,
    this.embedded = true,
  });

  final String employeeId;
  final String? employeeName;
  final bool readOnly;
  final bool embedded;

  @override
  State<EmployeeAssetsPanel> createState() => _EmployeeAssetsPanelState();
}

enum _EmployeeAssetView { assignments, recoveries }

class _EmployeeAssetsPanelState extends State<EmployeeAssetsPanel>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _assignmentsController = PagedListController();
  final _recoveriesController = PagedListController();
  _EmployeeAssetView _view = _EmployeeAssetView.assignments;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      startAutoRefresh();
    });
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _assignmentsController.dispose();
    _recoveriesController.dispose();
    super.dispose();
  }

  @override
  String? get realtimeResource => 'assets';

  @override
  Future<void> onAutoRefresh() async {
    if (_view == _EmployeeAssetView.assignments) {
      _assignmentsController.refreshSilently();
    } else {
      _recoveriesController.refreshSilently();
    }
  }

  Future<PagedResult<AssetAssignment>> _fetchAssignments(
    int page,
    int limit,
  ) async {
    final stopwatch = Stopwatch()..start();
    try {
      final result = await context.read<AssetApi>().listAssignments(
        employeeId: widget.employeeId,
        page: page,
        limit: limit,
      );
      return PagedResult(result.data, result.total);
    } catch (error, stackTrace) {
      reportAssetFailure(
        'employee_assets.assignments',
        error,
        stackTrace,
        elapsed: stopwatch.elapsed,
      );
      rethrow;
    } finally {
      stopwatch.stop();
    }
  }

  Future<PagedResult<AssetRecovery>> _fetchRecoveries(
    int page,
    int limit,
  ) async {
    final stopwatch = Stopwatch()..start();
    try {
      final result = await context.read<AssetApi>().listRecoveries(
        employeeId: widget.employeeId,
        page: page,
        limit: limit,
      );
      return PagedResult(result.data, result.total);
    } catch (error, stackTrace) {
      reportAssetFailure(
        'employee_assets.recoveries',
        error,
        stackTrace,
        elapsed: stopwatch.elapsed,
      );
      rethrow;
    } finally {
      stopwatch.stop();
    }
  }

  Future<void> _issue() async {
    final changed = await showBatchAssetIssueSheet(
      context,
      employeeId: widget.employeeId,
      employeeName: widget.employeeName ?? 'employee',
    );
    if (changed == true && mounted) {
      _assignmentsController.refresh();
      _recoveriesController.refreshSilently();
    }
  }

  Future<void> _openAssignment(String id) async {
    final changed = await showAssetAssignmentAdminSheet(
      context,
      assignmentId: id,
      readOnly: widget.readOnly,
    );
    if (changed == true && mounted) _assignmentsController.refresh();
  }

  Future<void> _openRecovery(String id) async {
    final changed = await showAssetRecoveryAdminSheet(
      context,
      recoveryId: id,
      readOnly: widget.readOnly,
    );
    if (changed == true && mounted) _recoveriesController.refresh();
  }

  Widget _header() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(
                'Asset custody',
                style: TextStyle(
                  color: context.colors.textPrimary,
                  fontSize: context.sectionTitleSize,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            if (!widget.readOnly)
              AppButton(
                label: 'Assign assets',
                icon: Icons.add_rounded,
                forceIconOnly: context.isCompact,
                onPressed: _issue,
              ),
          ],
        ),
        const SizedBox(height: AppSpacing.md),
        AssetSectionSwitcher<_EmployeeAssetView>(
          value: _view,
          options: const [
            AssetSectionOption(
              value: _EmployeeAssetView.assignments,
              label: 'Assignments',
              icon: Icons.inventory_2_outlined,
            ),
            AssetSectionOption(
              value: _EmployeeAssetView.recoveries,
              label: 'Recoveries',
              icon: Icons.assignment_return_outlined,
            ),
          ],
          onChanged: (value) => setState(() => _view = value),
        ),
      ],
    );
  }

  EdgeInsets get _padding => EdgeInsets.all(
    widget.embedded
        ? (context.isCompact ? AppSpacing.lg : AppSpacing.xl)
        : AppSpacing.lg,
  );

  @override
  Widget build(BuildContext context) {
    if (_view == _EmployeeAssetView.assignments) {
      return PagedListView<AssetAssignment>(
        key: const ValueKey('employee-asset-assignments'),
        controller: _assignmentsController,
        refreshKey: widget.employeeId,
        pageSize: 50,
        padding: _padding,
        header: _header(),
        preserveHeaderInInitialStates: true,
        itemKey: (assignment) => assignment.id,
        fetch: _fetchAssignments,
        itemBuilder: (context, assignment, index) => AssetAssignmentCard(
          assignment: assignment,
          onOpen: () => _openAssignment(assignment.id),
        ),
        emptyBuilder: (_) => const EmptyState(
          embedded: true,
          title: 'No asset custody',
          message: 'No active or historical assignment is recorded.',
        ),
        errorBuilder: (context, error, retry) => EmptyState(
          embedded: true,
          icon: Icons.cloud_off_outlined,
          title: 'Assignments could not load',
          message: 'Check your connection and retry this section.',
          actionLabel: 'Retry',
          onAction: retry,
        ),
      );
    }
    return PagedListView<AssetRecovery>(
      key: const ValueKey('employee-asset-recoveries'),
      controller: _recoveriesController,
      refreshKey: widget.employeeId,
      pageSize: 50,
      padding: _padding,
      header: _header(),
      preserveHeaderInInitialStates: true,
      itemKey: (recovery) => recovery.id,
      fetch: _fetchRecoveries,
      itemBuilder: (context, recovery, index) => AssetRecoveryCard(
        recovery: recovery,
        onOpen: () => _openRecovery(recovery.id),
      ),
      emptyBuilder: (_) => const EmptyState(
        embedded: true,
        title: 'No asset recoveries',
        message: 'No recovery or return activity is recorded.',
      ),
      errorBuilder: (context, error, retry) => EmptyState(
        embedded: true,
        icon: Icons.cloud_off_outlined,
        title: 'Recoveries could not load',
        message: 'Check your connection and retry this section.',
        actionLabel: 'Retry',
        onAction: retry,
      ),
    );
  }
}

String _ymd(DateTime value) =>
    '${value.year.toString().padLeft(4, '0')}-'
    '${value.month.toString().padLeft(2, '0')}-'
    '${value.day.toString().padLeft(2, '0')}';
