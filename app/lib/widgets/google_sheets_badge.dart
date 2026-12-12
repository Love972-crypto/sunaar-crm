import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../core/theme.dart';

/// The Google Sheets brand glyph inside a tinted rounded badge — the ONE consistent marker for every
/// Google Sheets surface (page title, sheet cards, dialogs, the connect button). Mirrors
/// [WhatsAppBadge] but renders the Sheets SVG asset (FontAwesome has no Sheets icon). Fixed brand
/// green is intentional — a product mark, not a theme colour — and reads fine on light + dark because
/// the tinted container sits on the page surface either way.
class GoogleSheetsBadge extends StatelessWidget {
  const GoogleSheetsBadge({super.key, this.size = 34, this.iconSize});

  final double size;
  final double? iconSize;

  /// The Google Sheets brand green — the single source of truth (the Connect page borrows it).
  static const sheetsGreen = Color(0xFF188038);

  @override
  Widget build(BuildContext context) {
    final glyph = iconSize ?? size * 0.62;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: sheetsGreen.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: sheetsGreen.withValues(alpha: 0.22)),
      ),
      child: SvgPicture.asset(
        'assets/branding/google_sheets.svg',
        width: glyph,
        height: glyph,
      ),
    );
  }
}
