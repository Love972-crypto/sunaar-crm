import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/date_format.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../services/asset_api.dart';
import 'app_button.dart';
import 'app_chip.dart';
import 'app_confirm.dart';
import 'app_side_sheet.dart';
import 'asset_assignment_admin_sheet.dart';
import 'asset_ui.dart';
import 'brand_loading_view.dart';
import 'dynamic_schema_value.dart';
import 'empty_state.dart';
import 'form_section.dart';

Future<bool?> showAssetRequestDetailSheet(
  BuildContext context, {
  required String requestId,
  required bool readOnly,
}) => showAppSideSheet<bool>(
  context,
  child: AssetRequestAdminSheet(requestId: requestId, readOnly: readOnly),
);

class AssetRequestAdminSheet extends StatefulWidget {
  const AssetRequestAdminSheet({
    super.key,
    required this.requestId,
    this.readOnly = false,
  });

  final String requestId;
  final bool readOnly;

  @override
  State<AssetRequestAdminSheet> createState() => _AssetRequestAdminSheetState();
}

class _AssetRequestAdminSheetState extends State<AssetRequestAdminSheet> {
  AssetRequest? _request;
  AssetSchemaVersion? _schema;
  bool _loading = true;
  bool _busy = false;
  bool _changed = false;
  String? _error;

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
      final request = await api.getRequest(widget.requestId);
      AssetSchemaVersion? schema;
      if (request.schema != null) {
        schema = request.schema;
      } else if ((request.assetTypeId ?? '').isNotEmpty) {
        try {
          schema = await api.getTypeSchema(request.assetTypeId!);
        } catch (_) {
          schema = null;
        }
      }
      if (!mounted) return;
      setState(() {
        _request = request;
        _schema = schema;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load this request. Please retry.';
      });
    }
  }

  Future<void> _decide(bool approve) async {
    final request = _request;
    if (request == null) return;
    final result = await showAppConfirm(
      context,
      title: approve ? 'Approve request' : 'Reject request',
      message: approve
          ? 'Approve this ${assetRequestTypeLabel(request.requestType)} request? Fulfilment remains a separate action.'
          : 'Provide the reason this request cannot be approved.',
      confirmLabel: approve ? 'Approve' : 'Reject',
      danger: !approve,
      requireNote: !approve,
      noteLabel: 'Decision reason',
      noteHint: 'Enter the rejection reason',
      icon: approve ? Icons.check_circle_outline : Icons.cancel_outlined,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<AssetApi>().decideRequest(
        request.id,
        expectedRevision: request.revision,
        approve: approve,
        reason: result.note,
      );
      if (!mounted) return;
      setState(() => _changed = true);
      AppSnack.success(
        context,
        approve ? 'Request approved.' : 'Request rejected.',
      );
      await _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not record this decision.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fulfil() async {
    final request = _request;
    if (request == null) return;
    final result = await showAppConfirm(
      context,
      title: 'Fulfil request',
      message:
          'Mark this ${assetRequestTypeLabel(request.requestType)} request as fulfilled? Complete any stock or custody action first.',
      confirmLabel: 'Fulfil',
      icon: Icons.task_alt_rounded,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<AssetApi>().fulfilRequest(
        request.id,
        expectedRevision: request.revision,
      );
      if (!mounted) return;
      setState(() => _changed = true);
      AppSnack.success(context, 'Request fulfilled.');
      await _load();
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Could not fulfil this request. Review stock and retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _completeCustodyAction() async {
    final assignmentId = _request?.assignmentId;
    if (assignmentId == null || assignmentId.isEmpty) return;
    final changed = await showAssetAssignmentAdminSheet(
      context,
      assignmentId: assignmentId,
    );
    if (changed == true && mounted) {
      setState(() => _changed = true);
      await _load();
    }
  }

  void _close() => Navigator.of(context).pop(_changed);

  @override
  Widget build(BuildContext context) {
    final request = _request;
    return AppSideSheetScaffold(
      title: request == null
          ? 'Request details'
          : assetRequestTypeLabel(request.requestType),
      onClose: _close,
      bottomNavigationBar:
          request == null ||
              widget.readOnly ||
              _busy ||
              request.status == 'rejected' ||
              request.status == 'fulfilled' ||
              request.status == 'cancelled'
          ? null
          : Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: request.status == 'pending'
                  ? Row(
                      children: [
                        Expanded(
                          child: AppButton(
                            label: 'Reject',
                            icon: Icons.close_rounded,
                            variant: AppButtonVariant.danger,
                            keepLabelOnMobile: true,
                            onPressed: () => _decide(false),
                          ),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        Expanded(
                          child: AppButton(
                            label: 'Approve',
                            icon: Icons.check_rounded,
                            keepLabelOnMobile: true,
                            onPressed: () => _decide(true),
                          ),
                        ),
                      ],
                    )
                  : _approvedActions(request),
            ),
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading && _request == null) return const BrandLoadingView();
    if (_error != null && _request == null) {
      return Center(
        child: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: 'Request details could not load',
          message: _error!,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    final request = _request!;
    final fields = (_schema?.fields ?? const []).where(
      (field) => request.fieldValues.containsKey(field.id),
    );
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        FormSection(
          title: 'Request summary',
          icon: Icons.support_agent_outlined,
          children: [
            Align(
              alignment: Alignment.centerLeft,
              child: AppChip(
                label: assetStatusLabel(request.status),
                variant: assetStatusVariant(request.status),
                icon: assetStatusIcon(request.status),
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            AssetLabelValue(
              label: 'Employee code',
              value: request.employeeCode ?? '—',
            ),
            const SizedBox(height: AppSpacing.sm),
            AssetLabelValue(label: 'Employee', value: request.employeeName),
            const SizedBox(height: AppSpacing.sm),
            AssetLabelValue(label: 'Branch', value: request.branchName ?? '—'),
            const SizedBox(height: AppSpacing.sm),
            AssetLabelValue(
              label: 'Asset code',
              value: request.assetCode ?? '—',
            ),
            const SizedBox(height: AppSpacing.sm),
            AssetLabelValue(
              label: 'Asset type',
              value: request.assetTypeName ?? '—',
            ),
            const SizedBox(height: AppSpacing.sm),
            AssetLabelValue(
              label: 'Requested on',
              value: formatDateTime(request.createdAt),
            ),
            if ((request.decisionReason ?? '').isNotEmpty) ...[
              const SizedBox(height: AppSpacing.sm),
              AssetLabelValue(
                label: 'Decision reason',
                value: request.decisionReason!,
              ),
            ],
          ],
        ),
        if (fields.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          FormSection(
            title: 'Submitted details',
            icon: Icons.fact_check_outlined,
            children: [
              for (final field in fields) ...[
                AssetLabelValue(
                  label: field.label,
                  value: DynamicSchemaValueFormatter.display(
                    field,
                    request.fieldValues[field.id],
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
              ],
            ],
          ),
        ],
      ],
    );
  }

  Widget _approvedActions(AssetRequest request) {
    final needsCustodyAction =
        (request.assignmentId ?? '').isNotEmpty &&
        const {'return', 'repair', 'replacement'}.contains(request.requestType);
    if (!needsCustodyAction) {
      return AppButton(
        label: 'Fulfil request',
        icon: Icons.task_alt_rounded,
        fullWidth: true,
        keepLabelOnMobile: true,
        onPressed: _fulfil,
      );
    }
    return Row(
      children: [
        Expanded(
          child: AppButton(
            label: 'Custody action',
            icon: Icons.swap_horiz_rounded,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: _completeCustodyAction,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: AppButton(
            label: 'Fulfil',
            icon: Icons.task_alt_rounded,
            keepLabelOnMobile: true,
            onPressed: _fulfil,
          ),
        ),
      ],
    );
  }
}
