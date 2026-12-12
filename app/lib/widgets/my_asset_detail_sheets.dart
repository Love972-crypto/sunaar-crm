import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/asset_management.dart';
import '../services/asset_api.dart';
import 'app_button.dart';
import 'app_confirm.dart';
import 'app_side_sheet.dart';
import 'asset_ui.dart';
import 'brand_loading_view.dart';
import 'dynamic_schema_value.dart';
import 'empty_state.dart';
import 'form_section.dart';

Future<bool?> showMyAssetAssignmentDetailSheet(
  BuildContext context, {
  required String assignmentId,
}) => showAppSideSheet<bool>(
  context,
  child: _MyAssignmentDetailSheet(assignmentId: assignmentId),
);

Future<bool?> showMyAssetRecoveryDetailSheet(
  BuildContext context, {
  required String recoveryId,
}) => showAppSideSheet<bool>(
  context,
  child: _MyRecoveryDetailSheet(recoveryId: recoveryId),
);

class _MyAssignmentDetailSheet extends StatefulWidget {
  const _MyAssignmentDetailSheet({required this.assignmentId});

  final String assignmentId;

  @override
  State<_MyAssignmentDetailSheet> createState() =>
      _MyAssignmentDetailSheetState();
}

class _MyAssignmentDetailSheetState extends State<_MyAssignmentDetailSheet> {
  AssetAssignment? _assignment;
  bool _loading = true;
  bool _busy = false;
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final assignment = await context.read<AssetApi>().getAssignment(
        widget.assignmentId,
      );
      if (!mounted) return;
      setState(() {
        _assignment = assignment;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'This assignment could not be loaded.';
      });
    }
  }

  Future<void> _respond(bool acknowledge) async {
    final assignment = _assignment;
    if (assignment == null) return;
    final result = await showAppConfirm(
      context,
      title: acknowledge ? 'Acknowledge handover' : 'Report handover issue',
      message: acknowledge
          ? 'Confirm that ${assignment.assetCode} was received in the recorded condition.'
          : 'Describe what is incorrect or damaged in this handover.',
      confirmLabel: acknowledge ? 'Acknowledge' : 'Submit issue',
      danger: !acknowledge,
      requireNote: !acknowledge,
      noteLabel: 'Issue details',
      noteHint: 'Describe the handover issue',
      icon: acknowledge
          ? Icons.task_alt_rounded
          : Icons.report_problem_outlined,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<AssetApi>().acknowledgeAssignment(
        assignment.id,
        expectedRevision: assignment.revision,
        response: acknowledge ? 'acknowledge' : 'dispute',
        note: result.note,
      );
      if (!mounted) return;
      _changed = true;
      AppSnack.success(
        context,
        acknowledge ? 'Handover acknowledged.' : 'Handover issue submitted.',
      );
      await _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not update this handover.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final assignment = _assignment;
    return AppSideSheetScaffold(
      title: assignment?.assetCode ?? 'Asset handover',
      onClose: () => Navigator.of(context).pop(_changed),
      bottomNavigationBar: assignment?.acknowledgementPending == true && !_busy
          ? Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                children: [
                  Expanded(
                    child: AppButton(
                      label: 'Report issue',
                      icon: Icons.report_problem_outlined,
                      variant: AppButtonVariant.secondary,
                      keepLabelOnMobile: true,
                      onPressed: () => _respond(false),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: AppButton(
                      label: 'Acknowledge',
                      icon: Icons.task_alt_rounded,
                      keepLabelOnMobile: true,
                      onPressed: () => _respond(true),
                    ),
                  ),
                ],
              ),
            )
          : null,
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null || _assignment == null) {
      return Center(
        child: EmptyState(
          embedded: true,
          icon: Icons.cloud_off_outlined,
          title: 'Assignment unavailable',
          message: _error,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    final assignment = _assignment!;
    final schema = assignment.schema;
    final assetFields = (schema?.fields ?? const <AssetFieldDefinition>[])
        .where((field) => field.scope == AssetFieldScope.assetDetails)
        .toList();
    final issueFields = (schema?.fields ?? const <AssetFieldDefinition>[])
        .where((field) => field.scope == AssetFieldScope.issue)
        .toList();
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [
        AssetAssignmentCard(assignment: assignment),
        if (assetFields.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          _values(
            title: 'Asset details',
            icon: Icons.inventory_2_outlined,
            fields: assetFields,
            values: assignment.assetFieldValues,
          ),
        ],
        if (issueFields.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          _values(
            title: 'Handover details',
            icon: Icons.fact_check_outlined,
            fields: issueFields,
            values: assignment.fieldValues,
          ),
        ],
      ],
    );
  }

  Widget _values({
    required String title,
    required IconData icon,
    required List<AssetFieldDefinition> fields,
    required Map<String, Object?> values,
  }) => FormSection(
    title: title,
    icon: icon,
    children: [
      for (var index = 0; index < fields.length; index++) ...[
        AssetLabelValue(
          label: fields[index].label,
          value: DynamicSchemaValueFormatter.display(
            fields[index],
            values[fields[index].id],
          ),
        ),
        if (index < fields.length - 1) const SizedBox(height: AppSpacing.sm),
      ],
    ],
  );
}

class _MyRecoveryDetailSheet extends StatefulWidget {
  const _MyRecoveryDetailSheet({required this.recoveryId});

  final String recoveryId;

  @override
  State<_MyRecoveryDetailSheet> createState() => _MyRecoveryDetailSheetState();
}

class _MyRecoveryDetailSheetState extends State<_MyRecoveryDetailSheet> {
  AssetRecovery? _recovery;
  bool _loading = true;
  bool _busy = false;
  bool _changed = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final recovery = await context.read<AssetApi>().getRecovery(
        widget.recoveryId,
      );
      if (!mounted) return;
      setState(() {
        _recovery = recovery;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'This recovery could not be loaded.';
      });
    }
  }

  Future<void> _respond(bool acknowledge) async {
    final recovery = _recovery;
    if (recovery == null) return;
    final result = await showAppConfirm(
      context,
      title: acknowledge ? 'Acknowledge recovery' : 'Dispute recovery',
      message: acknowledge
          ? 'Confirm that you reviewed this recovery proposal.'
          : 'Explain why the amount or incident details are incorrect.',
      confirmLabel: acknowledge ? 'Acknowledge' : 'Submit dispute',
      danger: !acknowledge,
      requireNote: !acknowledge,
      noteLabel: 'Dispute reason',
      noteHint: 'Enter your dispute reason',
      icon: acknowledge
          ? Icons.task_alt_rounded
          : Icons.report_problem_outlined,
    );
    if (!result.confirmed || !mounted) return;
    setState(() => _busy = true);
    try {
      await context.read<AssetApi>().respondToRecovery(
        recovery.id,
        expectedRevision: recovery.revision,
        acknowledge: acknowledge,
        note: result.note,
      );
      if (!mounted) return;
      _changed = true;
      AppSnack.success(
        context,
        acknowledge ? 'Recovery acknowledged.' : 'Recovery dispute submitted.',
      );
      await _load();
    } catch (_) {
      if (mounted) AppSnack.error(context, 'Could not update this recovery.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final recovery = _recovery;
    return AppSideSheetScaffold(
      title: recovery?.assetCode ?? 'Asset recovery',
      onClose: () => Navigator.of(context).pop(_changed),
      bottomNavigationBar: recovery?.status == 'proposed' && !_busy
          ? Padding(
              padding: const EdgeInsets.all(AppSpacing.md),
              child: Row(
                children: [
                  Expanded(
                    child: AppButton(
                      label: 'Dispute',
                      icon: Icons.report_problem_outlined,
                      variant: AppButtonVariant.secondary,
                      keepLabelOnMobile: true,
                      onPressed: () => _respond(false),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: AppButton(
                      label: 'Acknowledge',
                      icon: Icons.task_alt_rounded,
                      keepLabelOnMobile: true,
                      onPressed: () => _respond(true),
                    ),
                  ),
                ],
              ),
            )
          : null,
      body: _body(),
    );
  }

  Widget _body() {
    if (_loading) return const BrandLoadingView();
    if (_error != null || _recovery == null) {
      return Center(
        child: EmptyState(
          embedded: true,
          icon: Icons.cloud_off_outlined,
          title: 'Recovery unavailable',
          message: _error,
          actionLabel: 'Retry',
          onAction: _load,
        ),
      );
    }
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: [AssetRecoveryCard(recovery: _recovery!)],
    );
  }
}
