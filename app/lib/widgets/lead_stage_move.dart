import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/customer.dart';
import '../services/customer_api.dart';
import 'app_button.dart';
import 'lead_conversion_sheet.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';

/// The five lifecycle stages, in board order.
///
/// This is the ONE list. The Pipeline board columns, the Lead Inbox stage tabs, and the row-level
/// "change stage" picker all read it, so a lead reads identically wherever it appears and a new
/// stage can never be added to one surface and forgotten on another.
const List<({String key, String label})> kLeadStages = [
  (key: 'lead', label: 'Lead'),
  (key: 'opportunity', label: 'Opportunity'),
  (key: 'customer', label: 'Customer'),
  (key: 'won', label: 'Won'),
  (key: 'lost', label: 'Lost'),
];

/// Forward order for the "a step back needs a reason" rule. Mirrors `LIFECYCLE_RANK` in the
/// backend's `routes/customers.js`; 'lost' is terminal/out-of-order and handled separately.
const Map<String, int> _kLifecycleRank = {
  'lead': 0,
  'opportunity': 1,
  'customer': 2,
  'won': 3,
};

/// Human label for a stage key, safe for an unknown/legacy value.
String leadStageLabel(String key) => kLeadStages
    .firstWhere((s) => s.key == key, orElse: () => kLeadStages.first)
    .label;

/// Does this move need a written reason? Backward moves do, and so does anything into or out of
/// 'lost' — a loss, or a reopen, must be explained. Kept in step with the backend, which rejects
/// an unexplained one with `stage_change_reason_required`.
bool isBackwardLeadStageMove(String from, String to) {
  if (from == to) return false;
  if (to == 'lost' || from == 'lost') return true;
  return (_kLifecycleRank[to] ?? 0) < (_kLifecycleRank[from] ?? 0);
}

/// Ask for the mandatory reason. Returns the trimmed text, or null if the user backed out — in
/// which case the caller must abandon the move rather than send it without one.
Future<String?> promptLeadStageReason(
  BuildContext context, {
  required String from,
  required String to,
}) {
  return showAppFormDialog<String>(
    context,
    child: _StageReasonDialog(
      fromLabel: leadStageLabel(from),
      toLabel: leadStageLabel(to),
    ),
  );
}

/// Pick a new stage for one lead. Returns the chosen key, or null if dismissed.
///
/// The lead's CURRENT stage is shown as selected and is not offered again — picking the stage a
/// lead is already in is not an action, and a no-op row in a menu reads like a bug.
Future<String?> pickLeadStage(
  BuildContext context, {
  required String current,
  String? leadName,
}) {
  return showAppFormDialog<String>(
    context,
    child: _StagePickerDialog(current: current, leadName: leadName),
  );
}

/// Move one lead to [toStage], asking for a reason first when the rule requires one.
///
/// Returns the updated [Customer] on success, or null when the move was cancelled or failed — the
/// caller decides what to do with its own list. Everything the user sees (the reason prompt, the
/// success toast, the actionable failure message) happens here, so no page has to re-derive it.
Future<Customer?> moveLeadStage(
  BuildContext context, {
  required Customer lead,
  required String toStage,
}) async {
  final from = lead.lifecycleStage;
  if (from == toStage) return null;
  final api = context.read<CustomerApi>();

  // Ask BEFORE anything moves, so cancelling leaves the caller's list untouched.
  String? reason;
  if (isBackwardLeadStageMove(from, toStage)) {
    if (!context.mounted) return null;
    reason = await promptLeadStageReason(context, from: from, to: toStage);
    if (reason == null) return null;
  }

  try {
    final updated = await api.moveStage(lead.id, toStage, reason: reason);
    if (!context.mounted) return updated;
    AppSnack.success(
      context,
      '${lead.name.isEmpty ? 'Lead' : lead.name} moved to ${leadStageLabel(toStage)}.',
      title: 'Moved',
    );
    // Won → ask for the Conversion Details (the bill) now. Optional: closing it keeps the move.
    if (toStage == 'won') {
      await offerLeadConversion(
        context,
        customerId: lead.id,
        customerName: lead.name.isEmpty ? 'Lead' : lead.name,
      );
    }
    return updated;
  } catch (e) {
    if (!context.mounted) return null;
    final code = e is DioException && e.response?.data is Map
        ? (e.response!.data as Map)['error']?.toString()
        : null;
    AppSnack.error(
      context,
      code == 'stage_change_reason_required'
          ? 'A reason is required to move a lead backward or to/from Lost.'
          : 'Could not move the lead. Please try again.',
    );
    return null;
  }
}

class _StagePickerDialog extends StatelessWidget {
  const _StagePickerDialog({required this.current, this.leadName});

  final String current;
  final String? leadName;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final name = (leadName ?? '').trim();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  name.isEmpty ? 'Move lead' : 'Move $name',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: AppSpacing.lg),
                for (final stage in kLeadStages)
                  if (stage.key != current)
                    Padding(
                      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
                      child: AppButton(
                        label: stage.label,
                        variant: AppButtonVariant.secondary,
                        keepLabelOnMobile: true,
                        onPressed: () => Navigator.of(context).pop(stage.key),
                      ),
                    ),
              ],
            ),
          ),
        ),
        HrmsClayControlBar(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.sm,
            AppSpacing.xl,
            AppSpacing.xl,
          ),
          child: AppButton(
            label: 'Cancel',
            variant: AppButtonVariant.tertiary,
            keepLabelOnMobile: true,
            onPressed: () => Navigator.of(context).pop(),
          ),
        ),
      ],
    );
  }
}

class _StageReasonDialog extends StatefulWidget {
  const _StageReasonDialog({required this.fromLabel, required this.toLabel});

  final String fromLabel;
  final String toLabel;

  @override
  State<_StageReasonDialog> createState() => _StageReasonDialogState();
}

class _StageReasonDialogState extends State<_StageReasonDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final reason = _controller.text.trim();
    if (reason.isEmpty) return;
    Navigator.of(context).pop(reason);
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Flexible(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Move to ${widget.toLabel}?',
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Text(
                  'Moving ${widget.fromLabel} → ${widget.toLabel} is a step back, so a short '
                  'reason is required.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                AppTextField(
                  controller: _controller,
                  label: 'Reason *',
                  autofocus: true,
                  minLines: 1,
                  maxLines: 3,
                  hint: 'e.g. Customer asked to pause; re-qualifying',
                  inputFormatters: [LengthLimitingTextInputFormatter(500)],
                ),
              ],
            ),
          ),
        ),
        HrmsClayControlBar(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.xl,
            AppSpacing.sm,
            AppSpacing.xl,
            AppSpacing.xl,
          ),
          child: Row(
            children: [
              Expanded(
                child: AppButton(
                  label: 'Cancel',
                  variant: AppButtonVariant.tertiary,
                  keepLabelOnMobile: true,
                  onPressed: () => Navigator.of(context).pop(),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: AppButton(
                  label: 'Move',
                  keepLabelOnMobile: true,
                  onPressed: _submit,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
