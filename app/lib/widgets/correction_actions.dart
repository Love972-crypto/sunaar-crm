import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../core/theme.dart';
import '../models/correction.dart';
import '../services/attendance_api.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';

/// The SHARED Approve/Reject affordance for a correction — used by BOTH the queue page and
/// the deep-link detail page so the decide logic (tier routing, required-note reject, 409
/// silent-recover, busy-gating) never diverges across surfaces. Renders nothing for a
/// terminal row; an "awaiting company" note for a manager on a tier-2 row; the
/// buttons when the viewer can actually act. Calls [onChanged] after any successful decision.
class CorrectionActions extends StatefulWidget {
  const CorrectionActions({
    super.key,
    required this.correction,
    required this.isAdmin,
    required this.onChanged,
  });

  final Correction correction;
  final bool isAdmin; // super_admin / admin → may act at the company tier
  final VoidCallback onChanged;

  @override
  State<CorrectionActions> createState() => _CorrectionActionsState();
}

class _CorrectionActionsState extends State<CorrectionActions> {
  bool _busy = false;

  bool get _actionable {
    final c = widget.correction;
    return c.isPending || (c.isBranchApproved && widget.isAdmin);
  }

  Future<void> _decide({required bool approve, String? note}) async {
    if (_busy) return;
    setState(() => _busy = true);
    final c = widget.correction;
    final api = context.read<AttendanceApi>();
    final companyTier =
        c.isBranchApproved; // pending → branch tier; branch_approved → company
    try {
      final status = companyTier
          ? await api.companyDecision(c.id, approve: approve, note: note)
          : await api.branchDecision(c.id, approve: approve, note: note);
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.success(
        context,
        status == 'applied'
            ? 'Correction applied — the punch was fixed.'
            : (approve ? 'Approved.' : 'Rejected.'),
        title: 'Done',
      );
      widget.onChanged();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (e.response?.statusCode == 409 && code == 'invalid_state') {
        AppSnack.info(context, 'This request was already decided. Refreshing.');
        widget.onChanged();
      } else if (e.response?.statusCode == 403) {
        AppSnack.error(context, 'This correction is for another branch.');
      } else {
        AppSnack.error(
          context,
          'Could not save the decision. Please try again.',
        );
      }
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      AppSnack.error(context, 'Could not save the decision. Please try again.');
    }
  }

  Future<void> _reject() async {
    final note = await showAppFormDialog<String>(
      context,
      child: CorrectionRejectDialog(date: widget.correction.attendanceDate),
    );
    if (note != null && note.trim().isNotEmpty) {
      await _decide(approve: false, note: note.trim());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_busy) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.sm),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.4),
          ),
        ),
      );
    }
    if (!_actionable) {
      // A manager looking at a tier-2 row → read-only note (they can't act).
      if (widget.correction.isBranchApproved && !widget.isAdmin) {
        return Text(
          'Approved by branch — awaiting a company admin.',
          style: TextStyle(
            color: context.colors.textSecondary,
            fontSize: 12,
            fontStyle: FontStyle.italic,
          ),
        );
      }
      return const SizedBox.shrink(); // terminal → nothing to do
    }
    return Row(
      children: [
        Expanded(
          child: AppButton(
            label: 'Reject',
            icon: Icons.close_rounded,
            variant: AppButtonVariant.danger,
            keepLabelOnMobile: true,
            onPressed: _reject,
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: AppButton(
            // 'Apply' at the company tier (it applies the fix); 'Approve' at the branch tier.
            label: widget.correction.isBranchApproved ? 'Apply' : 'Approve',
            icon: Icons.check_rounded,
            keepLabelOnMobile: true,
            onPressed: () => _decide(approve: true),
          ),
        ),
      ],
    );
  }
}

/// Compact dialog that collects the REQUIRED rejection note (the employee sees it). Pops the
/// trimmed note on confirm, or `null` on cancel. Confirm is disabled until ≥3 chars.
class CorrectionRejectDialog extends StatefulWidget {
  const CorrectionRejectDialog({super.key, required this.date});

  final String date;

  @override
  State<CorrectionRejectDialog> createState() => _CorrectionRejectDialogState();
}

class _CorrectionRejectDialogState extends State<CorrectionRejectDialog> {
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    _note.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  bool get _valid => _note.text.trim().length >= 3;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Reject correction',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            widget.date,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
          AppTextField(
            controller: _note,
            label: 'Reason',
            hint: 'The employee will see this…',
            icon: Icons.notes_rounded,
            maxLines: 3,
            autofocus: true,
            textCapitalization: TextCapitalization.sentences,
          ),
          const SizedBox(height: AppSpacing.lg),
          Row(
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
                  label: 'Reject',
                  icon: Icons.close_rounded,
                  variant: AppButtonVariant.danger,
                  keepLabelOnMobile: true,
                  onPressed: _valid
                      ? () => Navigator.of(context).pop(_note.text.trim())
                      : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
