import 'package:flutter/material.dart';

import '../core/theme.dart';

/// One icon + hue per LLM provider, so a provider is recognisable at a glance in
/// the picker, the model list and the agent card — the same job `AppNavVisuals`
/// does for navigation.
///
/// These are deliberately NOT the vendors' logos: shipping a third-party mark we
/// have no licence for is worse than an honest, consistent glyph set.
class AiProviderVisual {
  const AiProviderVisual(this.icon, this.color, this.short);

  final IconData icon;
  final Color color;

  /// Two-letter mark used inside the round badge.
  final String short;
}

const _visuals = <String, AiProviderVisual>{
  'openai': AiProviderVisual(
    Icons.blur_circular_rounded,
    Color(0xFF0FA47F),
    'AI',
  ),
  'anthropic': AiProviderVisual(
    Icons.auto_awesome_mosaic_rounded,
    Color(0xFFD97757),
    'CL',
  ),
  'gemini': AiProviderVisual(
    Icons.auto_awesome_rounded,
    Color(0xFF4285F4),
    'GE',
  ),
  'openrouter': AiProviderVisual(
    Icons.alt_route_rounded,
    Color(0xFF6E56CF),
    'OR',
  ),
  'groq': AiProviderVisual(Icons.bolt_rounded, Color(0xFFF55036), 'GQ'),
  'xai': AiProviderVisual(Icons.close_rounded, Color(0xFF111827), 'XA'),
  'ollama': AiProviderVisual(Icons.dns_rounded, Color(0xFF0F766E), 'OL'),
  'openai_compatible': AiProviderVisual(
    Icons.lan_rounded,
    Color(0xFF4B39EF),
    'API',
  ),
};

AiProviderVisual aiProviderVisual(String? provider) =>
    _visuals[provider ?? ''] ??
    const AiProviderVisual(Icons.smart_toy_outlined, AppColors.primary, 'AI');

/// The provider glyph in a soft tinted square — used as the leading widget of the
/// provider/model selects and beside "provider · model" on the agent card.
class AiProviderBadge extends StatelessWidget {
  const AiProviderBadge({super.key, required this.provider, this.size = 26});

  final String? provider;
  final double size;

  @override
  Widget build(BuildContext context) {
    final v = aiProviderVisual(provider);
    final dark = context.colors.isDark;
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: v.color.withValues(alpha: dark ? 0.24 : 0.12),
        borderRadius: BorderRadius.circular(size * 0.32),
      ),
      child: Icon(
        v.icon,
        size: size * 0.62,
        // Pure black reads as a hole in dark mode — lift xAI's mark specifically.
        color: dark && v.color.computeLuminance() < 0.15
            ? Colors.white.withValues(alpha: 0.92)
            : v.color,
      ),
    );
  }
}
