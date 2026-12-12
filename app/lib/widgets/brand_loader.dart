import 'package:flutter/material.dart';
import 'package:flutter_animate/flutter_animate.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The branded loading mark: the Anvatrix icon shown faint/grey, with its rainbow
/// COLOUR sweeping in left→right on a loop — a "colour wipe" (Vipin's pick). Built
/// on `flutter_animate` (the bundled animation lib) driving a `ShaderMask` band.
/// Used by the global [LoadingOverlay] and anywhere an inline branded spinner fits.
class BrandLoader extends StatelessWidget {
  const BrandLoader({super.key, this.size = 48});

  final double size;

  // Luminance grey-scale matrix (Rec. 709) — desaturates the colour mark.
  static const _grayscale = <double>[
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0.2126, 0.7152, 0.0722, 0, 0, //
    0, 0, 0, 1, 0, //
  ];

  @override
  Widget build(BuildContext context) {
    Widget icon() => SvgPicture.asset(
      'assets/branding/app_icon.svg',
      width: size,
      height: size,
    );

    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Faint grey base — the icon "uncoloured".
          Opacity(
            opacity: 0.28,
            child: ColorFiltered(
              colorFilter: const ColorFilter.matrix(_grayscale),
              child: icon(),
            ),
          ),
          // Full-colour layer, revealed by a soft band that sweeps left→right and
          // loops — so the brand colours keep "wiping" across while work runs.
          icon()
              .animate(onPlay: (c) => c.repeat())
              .custom(
                duration: 1200.ms,
                curve: Curves.easeInOut,
                builder: (context, value, child) {
                  final x = value * 1.4 - 0.2; // travel just beyond both edges
                  double s(double v) => v.clamp(0.0, 1.0);
                  return ShaderMask(
                    blendMode: BlendMode.dstIn,
                    shaderCallback: (rect) => LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: const [
                        Colors.transparent,
                        Colors.white,
                        Colors.white,
                        Colors.transparent,
                      ],
                      stops: [
                        s(x - 0.35),
                        s(x - 0.12),
                        s(x + 0.12),
                        s(x + 0.35),
                      ],
                    ).createShader(rect),
                    child: child,
                  );
                },
              ),
        ],
      ),
    );
  }
}
