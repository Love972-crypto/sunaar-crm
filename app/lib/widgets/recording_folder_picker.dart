import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../services/call_log_bridge.dart';
import 'app_button.dart';
import 'app_side_sheet.dart';

/// Explains the privacy boundary before opening Android's Play-safe Storage
/// Access Framework picker. Android persists read access to only the selected
/// tree; the app never asks for broad all-files access.
Future<RecordingFolderSelection?> showRecordingFolderPicker(
  BuildContext context,
  CallLogBridge bridge, {
  String? currentLabel,
}) {
  return showAppFormDialog<RecordingFolderSelection>(
    context,
    child: _RecordingFolderDialog(bridge: bridge, currentLabel: currentLabel),
  );
}

class _RecordingFolderDialog extends StatefulWidget {
  const _RecordingFolderDialog({required this.bridge, this.currentLabel});

  final CallLogBridge bridge;

  /// The folder already in use, if any — shown at the top so a re-open reads as a
  /// deliberate "change" (you can see what you're replacing), not a blank first pick.
  final String? currentLabel;

  @override
  State<_RecordingFolderDialog> createState() => _RecordingFolderDialogState();
}

class _RecordingFolderDialogState extends State<_RecordingFolderDialog> {
  bool _busy = false;
  String? _error;

  Future<void> _choose() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final selection = await widget.bridge.chooseRecordingFolder();
      if (!mounted) return;
      Navigator.of(context).pop(selection);
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error =
            'Android could not save access to that folder. Choose the folder again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final current = (widget.currentLabel ?? '').trim();
    final hasCurrent = current.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            hasCurrent ? 'Change recording folder' : 'Choose recording folder',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          if (hasCurrent) ...[
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: colors.surfaceMuted,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: colors.softBorder),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.folder_rounded,
                    size: 18,
                    color: AppColors.primary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Current folder',
                          style: TextStyle(
                            color: colors.textTertiary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          current,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Android will open its secure folder picker. Select only the folder where your phone saves call recordings, then tap “Use this folder”. Anvatrix keeps read access to that folder so late recordings can sync after the app closes.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
          if (_error != null) ...[
            const SizedBox(height: AppSpacing.md),
            Text(
              _error!,
              style: const TextStyle(
                color: AppColors.error,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          LayoutBuilder(
            builder: (context, constraints) {
              final cancel = AppButton(
                label: 'Cancel',
                variant: AppButtonVariant.secondary,
                keepLabelOnMobile: true,
                fullWidth: true,
                onPressed: _busy ? null : () => Navigator.of(context).pop(),
              );
              final choose = AppButton(
                label: 'Open Android picker',
                icon: Icons.folder_open_rounded,
                keepLabelOnMobile: true,
                fullWidth: true,
                loading: _busy,
                onPressed: _busy ? null : _choose,
              );
              if (constraints.maxWidth < 340) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    choose,
                    const SizedBox(height: AppSpacing.sm),
                    cancel,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: cancel),
                  const SizedBox(width: AppSpacing.md),
                  Expanded(child: choose),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
