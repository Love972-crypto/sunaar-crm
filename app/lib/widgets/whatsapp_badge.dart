import 'package:flutter/material.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../core/theme.dart';

/// The WhatsApp brand glyph inside a tinted rounded badge — the ONE consistent, professional
/// WhatsApp channel marker for page titles + headers. Matches the settings/card-header badge so
/// every WhatsApp surface reads as one system (no bare, inconsistent glyphs). [Day 77 polish]
class WhatsAppBadge extends StatelessWidget {
  const WhatsAppBadge({super.key, this.size = 34, this.iconSize});

  final double size;
  final double? iconSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: AppColors.whatsapp.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.whatsapp.withValues(alpha: 0.22)),
      ),
      child: FaIcon(
        FontAwesomeIcons.whatsapp,
        color: AppColors.whatsapp,
        size: iconSize ?? size * 0.5,
      ),
    );
  }
}
