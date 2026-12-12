import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../pages/landing/landing_style.dart';

/// The standard label shown ABOVE an input (used by [AppTextField] and
/// [AppSearchableSelect]) so the label never floats onto — and notches — the field's
/// border. A trailing `*` renders as a red required marker.
///
/// [dark] flips the colours for the dark "premium glow" auth surface (signup
/// wizard); default `false` keeps the light app look everywhere else.
class FieldLabel extends StatelessWidget {
  const FieldLabel(this.label, {super.key, this.dark = false});

  final String label;
  final bool dark;

  @override
  Widget build(BuildContext context) {
    final trimmed = label.trimRight();
    final required = trimmed.endsWith('*');
    final base = required
        ? trimmed.substring(0, trimmed.length - 1).trimRight()
        : trimmed;
    return Padding(
      padding: const EdgeInsets.only(left: 2, bottom: 6),
      child: Text.rich(
        TextSpan(
          text: base,
          style: TextStyle(
            color: dark
                ? LandingStyle.textSecondary
                : context.colors.textSecondary,
            fontSize: 13,
            fontWeight: FontWeight.w700,
            letterSpacing: 0.1,
          ),
          children: required
              ? [
                  TextSpan(
                    text: ' *',
                    style: TextStyle(
                      color: dark ? LandingStyle.dangerText : AppColors.error,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                ]
              : null,
        ),
      ),
    );
  }
}
