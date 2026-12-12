import 'package:flutter/material.dart';

import '../core/responsive.dart';
import 'app_button.dart';

class AppDownloadButton extends StatelessWidget {
  const AppDownloadButton({
    super.key,
    required this.onPressed,
    this.label = 'Download',
    this.loading = false,
    this.fullWidth = false,
    this.forceIconOnly,
  });

  final VoidCallback? onPressed;
  final String label;
  final bool loading;
  final bool fullWidth;
  final bool? forceIconOnly;

  @override
  Widget build(BuildContext context) {
    return AppButton(
      label: label,
      icon: Icons.download_rounded,
      variant: AppButtonVariant.secondary,
      loading: loading,
      fullWidth: fullWidth,
      forceIconOnly: forceIconOnly ?? context.isCompact,
      onPressed: onPressed,
    );
  }
}
