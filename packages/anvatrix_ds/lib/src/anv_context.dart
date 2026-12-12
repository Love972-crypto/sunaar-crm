// Theme and ThemeData live in material, not widgets. The package depends on
// material for exactly this lookup and for nothing else.
import 'package:flutter/material.dart';

import 'generated/tokens.g.dart';

/// The one way a widget reaches the design system.
///
/// ```dart
/// Container(color: context.anv.colors.bgSurface)
/// ```
///
/// This resolves through [Theme], so it is correct inside routes, dialogs and
/// root overlays alike, and it tweens with the theme cross-fade rather than
/// snapping at the halfway point.
extension AnvContext on BuildContext {
  /// The active token bundle.
  ///
  /// Throws if no [AnvTokens] is registered on the ambient theme. That is
  /// deliberate and it throws in release too: the bundle is attached to every
  /// ThemeData the app builds, so the only way to reach an unregistered context
  /// is a test that pumped a bare theme. A silent fallback here would hand back
  /// light-mode colours in a dark app — exactly the class of defect this
  /// package exists to remove.
  AnvTokens get anv {
    final AnvTokens? tokens = Theme.of(this).extension<AnvTokens>();
    if (tokens == null) {
      throw FlutterError.fromParts(<DiagnosticsNode>[
        ErrorSummary('No AnvTokens found on the ambient theme.'),
        ErrorDescription(
          'context.anv was called from a subtree whose ThemeData carries no '
          'AnvTokens extension.',
        ),
        ErrorHint(
          'In the application this is attached in buildLightTheme() and '
          'buildDarkTheme(). In a test, pump your widget inside AnvPreview '
          "from 'package:anvatrix_ds/testing.dart', or add "
          'AnvTokens.forBrightness(brightness) to the theme extensions.',
        ),
      ]);
    }
    return tokens;
  }
}
