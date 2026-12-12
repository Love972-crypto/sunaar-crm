import 'package:flutter/material.dart';

import 'anv_context.dart';
import 'generated/components.g.dart';

/// Applies the design system's component sub-themes to one subtree.
///
/// The application's root `ThemeData` bakes the **legacy** scale into its
/// Material sub-themes, and the two disagree on every dimension — button height
/// 40 vs 48, radius 8 vs 12, label 14/Medium vs 15/w600. So a `FilledButton`
/// dropped into a screen picks up whichever theme is ambient, with no import
/// and no symbol for any scanner to catch.
///
/// Swapping those sub-themes globally would restyle all 313 legacy screens in
/// one move. This wraps **one** subtree instead, so adoption is per screen and
/// reversible by deleting one widget:
///
/// ```dart
/// AnvTheme(child: MyAdoptedScreen())
/// ```
///
/// Inside it, plain Material widgets paint with contract geometry, and
/// `context.anv` keeps working because the token bundle is carried through.
///
/// It also restores the contract's type scale — see [applyContractTextScale].
class AnvTheme extends StatelessWidget {
  const AnvTheme({
    super.key,
    required this.child,
    this.applyContractTextScale = true,
  });

  final Widget child;

  /// Whether this subtree paints the contract's type sizes literally.
  ///
  /// The host application multiplies every text size by
  /// `(width / 400).clamp(0.88, 1.0)` — see the builder in `app/lib/main.dart`.
  /// A contract 14px therefore paints at 13.65px on the 390px reference width
  /// the mobile frames are drawn at, and 12.6px on a 360px device. A scale that
  /// is byte-verified against Figma and then silently multiplied is not
  /// Figma-faithful, which is what `Q-013` was raised about.
  ///
  /// Removing the nudge globally would be a visible regression on ~300 screens
  /// that no frame approves, so it stays for them. Here it is dropped, and the
  /// **user's own** text-scale preference is taken straight from the platform
  /// instead — the accessibility setting is honoured in full, only the
  /// width-based nudge is discarded.
  ///
  /// Set false to opt one subtree back into the ambient scaler.
  final bool applyContractTextScale;

  @override
  Widget build(BuildContext context) {
    // Reading through context.anv rather than a mode literal means a screen
    // nested under a dark theme gets dark components without asking.
    final ThemeData base = Theme.of(context);
    final Widget themed = Theme(
      data: AnvComponentThemes.apply(base, context.anv.colors),
      child: child,
    );
    if (!applyContractTextScale) return themed;

    // Depend on the inherited MediaQuery so this rebuilds when anything above
    // changes, but take the scale from the view, which carries the platform
    // setting before any application override.
    final MediaQueryData ambient = MediaQuery.of(context);
    final TextScaler user = MediaQueryData.fromView(View.of(context)).textScaler;
    return MediaQuery(data: ambient.copyWith(textScaler: user), child: themed);
  }
}
