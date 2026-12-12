import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../state/loading_controller.dart';
import 'brand_loader.dart';

/// The global branded loading overlay, mounted above the whole app via
/// `MaterialApp.builder`. While a blocking action runs (see [LoadingController.run]
/// / `context.runLoading`), it fades in a LIGHT dim + a centred [BrandLoader] on a
/// soft card, and ABSORBS pointer input so the user can't double-submit. It sits
/// above every route, dialog and sheet.
class LoadingOverlay extends StatelessWidget {
  const LoadingOverlay({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        child,
        Consumer<LoadingController>(
          builder: (context, c, _) => IgnorePointer(
            ignoring: !c.visible, // pass taps through when hidden
            child: AnimatedOpacity(
              opacity: c.visible ? 1 : 0,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOut,
              child: c.visible ? const _Veil() : const SizedBox.shrink(),
            ),
          ),
        ),
      ],
    );
  }
}

class _Veil extends StatelessWidget {
  const _Veil();

  @override
  Widget build(BuildContext context) {
    return Container(
      // Light dim that also ABSORBS taps (blocks the UI behind it while busy).
      color: Colors.black.withValues(alpha: 0.10),
      alignment: Alignment.center,
      child: Container(
        padding: const EdgeInsets.all(AppSpacing.xl),
        decoration: BoxDecoration(
          color: context.colors.surface,
          borderRadius: BorderRadius.circular(AppRadius.lg),
          boxShadow: AppShadow.lg,
        ),
        child: Semantics(
          container: true,
          liveRegion: true,
          label: 'Loading',
          child: BrandLoader(size: 52),
        ),
      ),
    );
  }
}
