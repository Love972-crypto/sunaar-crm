import 'package:flutter/material.dart';

import '../core/responsive.dart';
import '../core/theme.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';
import 'app_text_field.dart';

/// The outcome of a [showAppConfirm] dialog.
///
/// [confirmed] is `true` only when the user pressed the confirm button (and, for
/// a [requireNote] dialog, supplied a valid note). Dismissing the dialog — scrim
/// tap, ESC, system back, or Cancel — yields `confirmed == false`.
///
/// [note] carries the trimmed required-note text when `requireNote` was set; it
/// is `null` for a plain (no-note) confirm. A confirmed result with `requireNote`
/// is guaranteed to have a non-empty [note] (the confirm button is disabled until
/// the note is valid), so callers can read `result.note!` after `result.confirmed`.
@immutable
class AppConfirmResult {
  const AppConfirmResult({required this.confirmed, this.note});

  final bool confirmed;
  final String? note;

  /// The result for a dismissed / cancelled dialog.
  static const AppConfirmResult cancelled = AppConfirmResult(confirmed: false);
}

/// Shared confirmation dialog for destructive / consequential actions (R12).
///
/// One theme-tokened pattern for every "are you sure" moment so the copy, the
/// danger styling, and the optional required-note slot never diverge across
/// surfaces. Hosted on [showAppFormDialog], so it inherits the centered card,
/// scrim, entrance animation, and back/ESC/scrim dismissal for free.
///
/// Use it for:
/// * **Bulk reject** — pass `requireNote: true`; the single batch note is
///   collected BEFORE the call and returned in [AppConfirmResult.note].
/// * **Permission toggles** that would block punching — put the human
///   consequence in [message] ("Ramesh will no longer be able to punch from
///   mobile") and set `danger: true`.
///
/// Resolves with an [AppConfirmResult]: `confirmed == true` only when the user
/// presses [confirmLabel] (and, when [requireNote] is set, has typed a note of
/// at least 3 characters). Any dismissal resolves `confirmed == false`. The
/// returned future never completes with `null` — callers can branch directly on
/// `result.confirmed`.
///
/// [danger] paints the confirm button + the header accent in [AppColors.error]
/// for irreversible / employee-facing actions; the default (false) keeps the
/// brand-primary look for benign confirmations.
Future<AppConfirmResult> showAppConfirm(
  BuildContext context, {
  required String title,
  required String message,
  String confirmLabel = 'Confirm',
  String cancelLabel = 'Cancel',
  bool danger = false,
  bool requireNote = false,
  String noteLabel = 'Reason',
  String? noteHint,
  IconData? icon,
}) async {
  final result = await showAppFormDialog<AppConfirmResult>(
    context,
    child: _AppConfirmDialog(
      title: title,
      message: message,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      danger: danger,
      requireNote: requireNote,
      noteLabel: noteLabel,
      noteHint: noteHint,
      icon: icon,
    ),
  );
  // A dismissal (scrim / ESC / back) pops `null` → treat as "not confirmed".
  return result ?? AppConfirmResult.cancelled;
}

class _AppConfirmDialog extends StatefulWidget {
  const _AppConfirmDialog({
    required this.title,
    required this.message,
    required this.confirmLabel,
    required this.cancelLabel,
    required this.danger,
    required this.requireNote,
    required this.noteLabel,
    required this.noteHint,
    required this.icon,
  });

  final String title;
  final String message;
  final String confirmLabel;
  final String cancelLabel;
  final bool danger;
  final bool requireNote;
  final String noteLabel;
  final String? noteHint;
  final IconData? icon;

  @override
  State<_AppConfirmDialog> createState() => _AppConfirmDialogState();
}

class _AppConfirmDialogState extends State<_AppConfirmDialog> {
  final _note = TextEditingController();

  @override
  void initState() {
    super.initState();
    if (widget.requireNote) {
      // Re-evaluate the confirm button's enabled state as the note is typed.
      _note.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    _note.dispose();
    super.dispose();
  }

  /// Confirm is gated to a real note (≥3 chars) only when one is required.
  bool get _canConfirm => !widget.requireNote || _note.text.trim().length >= 3;

  void _confirm() {
    if (!_canConfirm) return;
    Navigator.of(context).pop(
      AppConfirmResult(
        confirmed: true,
        note: widget.requireNote ? _note.text.trim() : null,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final accent = widget.danger ? AppColors.error : AppColors.primary;
    final icon =
        widget.icon ??
        (widget.danger
            ? Icons.warning_amber_rounded
            : Icons.help_outline_rounded);

    return SingleChildScrollView(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(icon, color: accent, size: 21),
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Text(
                    widget.title,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          // Consequence copy — the business outcome, not a generic warning.
          Text(
            widget.message,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 13.5,
              height: 1.4,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (widget.requireNote) ...[
            const SizedBox(height: AppSpacing.lg),
            AppTextField(
              controller: _note,
              label: widget.noteLabel,
              hint: widget.noteHint ?? 'The employee will see this…',
              icon: Icons.notes_rounded,
              maxLines: 3,
              alignLabelWithHint: true,
              autofocus: true,
              textCapitalization: TextCapitalization.sentences,
            ),
          ],
          const SizedBox(height: AppSpacing.xl),
          // Owner ask 22-Aug-2026: on a phone the confirm label must stay fully readable
          // ("Continue to Android" was cut in half at 320–390). On compact the Cancel action
          // keeps its label at its natural width and the confirm action takes the remaining
          // width (its label scales down slightly before it would ever truncate).
          Row(
            children: [
              if (context.isCompact)
                Flexible(
                  flex: 2,
                  child: AppButton(
                    label: widget.cancelLabel,
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    fitLabel: true,
                    onPressed: () =>
                        Navigator.of(context).pop(AppConfirmResult.cancelled),
                  ),
                )
              else
                Expanded(
                  child: AppButton(
                    label: widget.cancelLabel,
                    variant: AppButtonVariant.tertiary,
                    keepLabelOnMobile: true,
                    onPressed: () =>
                        Navigator.of(context).pop(AppConfirmResult.cancelled),
                  ),
                ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                flex: context.isCompact ? 3 : 1,
                child: AppButton(
                  label: widget.confirmLabel,
                  icon: widget.danger
                      ? Icons.warning_amber_rounded
                      : Icons.check_rounded,
                  variant: widget.danger
                      ? AppButtonVariant.danger
                      : AppButtonVariant.primary,
                  keepLabelOnMobile: true,
                  fitLabel: true,
                  onPressed: _canConfirm ? _confirm : null,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
