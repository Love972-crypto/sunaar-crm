import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';

/// Central copy action for copyable values that need a labelled branded
/// confirmation but use a caller-owned button (for example a compact card CTA).
Future<void> copyAppValue(
  BuildContext context, {
  required String label,
  required String value,
  String? copiedMessage,
}) async {
  await Clipboard.setData(ClipboardData(text: value));
  if (context.mounted) {
    AppSnack.success(
      context,
      copiedMessage ?? '$label copied.',
      title: 'Copied',
    );
  }
}

/// A read-only "value you copy" row — label above, monospace value + a copy
/// icon-button on one line (component-first: the SP-URL /
/// webhook-URL / embed-token "copy this" pattern lives HERE, never hand-rolled
/// in page files).
///
/// The value never wraps (ellipsis) and the copy affordance is a fixed ~34px
/// icon button with a tooltip (§2.1 icon-only toolbar sizing). Copying fires
/// the branded [AppSnack] confirmation with the field's label.
class AppCopyField extends StatelessWidget {
  const AppCopyField({
    super.key,
    required this.label,
    required this.value,
    this.dense = false,
    this.copiedMessage,
  });

  /// Short field name — shown above the value and echoed in the copied toast.
  final String label;

  /// The copyable value (URL / id / token). Rendered monospace, single line.
  final String value;

  /// Compact vertical padding for tight stacks (e.g. 3+ fields in one card).
  final bool dense;

  /// Optional override for the copied toast body (e.g. to add a security
  /// caveat like "keep it private"). Defaults to `'<label> copied.'`.
  final String? copiedMessage;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    // On a Clay raised card the muted-surface well is near-invisible in dark
    // mode (and reads raised in light); the recessed clay tokens are the
    // designed "inset" pairing on those surfaces.
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    return Padding(
      padding: EdgeInsets.only(bottom: dense ? AppSpacing.xs : AppSpacing.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: 2),
          Container(
            decoration: BoxDecoration(
              color: clayEnabled ? clay.recessed : colors.surfaceMuted,
              borderRadius: BorderRadius.circular(AppRadius.sm),
              border: Border.all(
                color: clayEnabled ? clay.border : colors.softBorder,
              ),
            ),
            padding: const EdgeInsets.only(left: AppSpacing.md),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 12.5,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
                AppCopyIconButton(
                  label: label,
                  value: value,
                  copiedMessage: copiedMessage,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Shared icon-only copy affordance for dense rows and table cells where the
/// surrounding column/header already owns the field label.
class AppCopyIconButton extends StatelessWidget {
  const AppCopyIconButton({
    super.key,
    required this.label,
    required this.value,
    this.copiedMessage,
  });

  final String label;
  final String value;
  final String? copiedMessage;

  @override
  Widget build(BuildContext context) {
    return IconButton(
      onPressed: () => copyAppValue(
        context,
        label: label,
        value: value,
        copiedMessage: copiedMessage,
      ),
      icon: Icon(
        Icons.copy_rounded,
        size: 16,
        color: context.colors.fieldIconIdle,
      ),
      tooltip: 'Copy $label',
      visualDensity: VisualDensity.compact,
    );
  }
}
