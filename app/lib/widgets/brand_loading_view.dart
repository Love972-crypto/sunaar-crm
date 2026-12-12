import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../pages/landing/landing_style.dart';
import 'brand_loader.dart';

/// Full-area branded loading state — a centred colour-wipe [BrandLoader] shown
/// while a PAGE / list / board loads its data. Vipin wants the branded loader (not
/// grey skeletons) when switching pages, so every page's loading branch returns
/// this. Optional [message] caption under the mark.
///
/// [dark] lightens the caption for the dark "premium glow" auth surface (signup
/// wizard); default `false` keeps the light app look everywhere else.
class BrandLoadingView extends StatelessWidget {
  const BrandLoadingView({
    super.key,
    this.message,
    this.size = 56,
    this.dark = false,
  });

  final String? message;
  final double size;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final label = message ?? 'Loading';
    return Semantics(
      container: true,
      liveRegion: true,
      label: label,
      // FittedBox(scaleDown) so the loader shrinks rather than overflowing when
      // it's handed a very short area (e.g. a tall filter header + the mobile
      // bottom nav leaving little room). No effect at normal sizes.
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              BrandLoader(size: size),
              if (message != null) ...[
                const SizedBox(height: AppSpacing.md),
                Text(
                  message!,
                  style: TextStyle(
                    color: dark
                        ? LandingStyle.textSecondary
                        : context.colors.textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
