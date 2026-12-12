/// The Anvatrix design system.
///
/// Every value below is generated from `docs/programme/design-tokens.json`,
/// which is generated from `tools/foundations.mjs`, which is the code contract
/// for the approved Figma foundations in file `bIRI07j8SI8A8AOzCxHGfg`. Nothing
/// in this package is hand-authored and nothing may be seeded from the legacy
/// theme at `app/lib/core/theme.dart`.
///
/// Reach colours through the context, because only they vary by mode:
/// ```dart
/// Container(
///   padding: const EdgeInsets.all(AnvSpace.s200),
///   decoration: BoxDecoration(
///     color: context.anv.colors.bgSurface,
///     borderRadius: BorderRadius.circular(AnvRadius.r12),
///   ),
///   child: Text('Hello', style: AnvType.bodyMd.copyWith(
///     color: context.anv.colors.textPrimary,
///   )),
/// )
/// ```
library;

export 'src/anv_content_cap.dart';
export 'src/anv_context.dart';
export 'src/anv_theme.dart';
export 'src/breakpoint.dart';
export 'src/generated/breakpoints.g.dart';
export 'src/generated/chart.g.dart';
export 'src/generated/colors.g.dart';
export 'src/generated/components.g.dart';
export 'src/generated/elevation.g.dart';
export 'src/generated/motion.g.dart';
export 'src/generated/overlay.g.dart';
export 'src/generated/radius.g.dart';
export 'src/generated/space.g.dart';
export 'src/generated/tokens.g.dart';
export 'src/generated/type.g.dart';
