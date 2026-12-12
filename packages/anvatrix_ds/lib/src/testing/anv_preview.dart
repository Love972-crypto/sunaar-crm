import 'package:flutter/material.dart';

import '../generated/tokens.g.dart';

/// Wraps [child] in the minimum a design-system widget needs to render.
///
/// This exists so a test never hand-rolls the wrapper and quietly forgets the
/// token bundle — which would make `context.anv` throw and send the author
/// looking for a bug in their widget. It supplies a Directionality, a
/// MediaQuery and a ThemeData carrying [AnvTokens] for [brightness].
class AnvPreview extends StatelessWidget {
  const AnvPreview({
    super.key,
    required this.child,
    this.brightness = Brightness.light,
    this.size = const Size(390, 844),
  });

  final Widget child;
  final Brightness brightness;
  final Size size;

  @override
  Widget build(BuildContext context) {
    final AnvTokens tokens = AnvTokens.forBrightness(brightness);
    return MediaQuery(
      data: MediaQueryData(size: size),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: Theme(
          data: ThemeData(brightness: brightness, extensions: <ThemeExtension<dynamic>>[tokens]),
          child: ColoredBox(
            color: tokens.colors.bgCanvas,
            child: child,
          ),
        ),
      ),
    );
  }
}
