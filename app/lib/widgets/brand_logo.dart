import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../core/theme.dart';

/// The Anvatrix brand mark — the real VECTOR logo from assets/branding/app_icon.svg,
/// shown as a rounded square. Rendered from SVG (not the 1024px PNG) so it stays
/// pixel-crisp at every size and device-pixel-ratio: a 1024px raster downscaled to
/// the ~28–36px topbar/landing tile looked soft/blurry. The PNG stays the source
/// for the web favicon + Android launcher icon (raster-only contexts). Single source
/// of truth for the in-app logo tile so it can never drift back to a placeholder.
/// [size] is the side length; [radius] the corner.
class BrandLogo extends StatelessWidget {
  const BrandLogo({super.key, this.size = 32, this.radius = 9});

  final double size;
  final double radius;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: SvgPicture.asset(
        'assets/branding/app_icon.svg',
        width: size,
        height: size,
        fit: BoxFit.cover,
        // Shown only for the sub-frame parse on the very first build (and as a
        // graceful degrade) — the brand-gradient "A" tile, never a blank box or a
        // broken-image glyph. Matches the no-blank-screen standing UI rule.
        placeholderBuilder: (context) => _fallback(),
      ),
    );
  }

  Widget _fallback() => Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          gradient: const LinearGradient(
            colors: [AppColors.primary, AppColors.secondary],
          ),
          borderRadius: BorderRadius.circular(radius),
        ),
        child: Text(
          'A',
          style: TextStyle(
            color: Colors.white,
            fontWeight: FontWeight.w800,
            fontSize: size * 0.56,
          ),
        ),
      );
}
