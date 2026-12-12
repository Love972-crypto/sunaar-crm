import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// G6 seam test (D-011).
///
/// The design system is attached to the app in exactly one place: the
/// `extensions:` list in `_buildTheme`. These tests prove that seam holds, and
/// — just as importantly — that attaching it changed nothing else. If someone
/// removes the registration, the first test here fails rather than a screen
/// silently falling back to legacy colours months later.
void main() {
  group('AnvTokens is registered on every theme the app builds', () {
    test('light', () {
      final ThemeData t = buildLightTheme();
      final AnvTokens? tokens = t.extension<AnvTokens>();
      expect(
        tokens,
        isNotNull,
        reason: 'buildLightTheme must carry the token bundle',
      );
      expect(tokens!.brightness, Brightness.light);
      expect(
        tokens.colors.bgCanvas.toARGB32(),
        AnvColors.light.bgCanvas.toARGB32(),
      );
    });

    test('dark', () {
      final ThemeData t = buildDarkTheme();
      final AnvTokens? tokens = t.extension<AnvTokens>();
      expect(
        tokens,
        isNotNull,
        reason: 'buildDarkTheme must carry the token bundle',
      );
      expect(tokens!.brightness, Brightness.dark);
      expect(
        tokens.colors.bgCanvas.toARGB32(),
        AnvColors.dark.bgCanvas.toARGB32(),
      );
    });

    test('the back-compat alias too, since 125 test files call it', () {
      expect(buildAppTheme().extension<AnvTokens>(), isNotNull);
    });
  });

  group('the seam does not leak in either direction', () {
    test('a tenant brand colour does not reach the token bundle', () {
      const Color tenant = Color(0xFFAA00AA);
      final ThemeData t = buildLightTheme(brandPrimary: tenant);

      // The white-label channel must still work...
      expect(t.extension<AppBrand>()!.primary.toARGB32(), tenant.toARGB32());
      // ...and must NOT rewrite the design contract. The tokens are the design
      // system; brandPrimary is a per-tenant override of the legacy palette.
      final AnvTokens tokens = t.extension<AnvTokens>()!;
      expect(
        tokens.colors.actionPrimaryBg.toARGB32(),
        AnvColors.light.actionPrimaryBg.toARGB32(),
      );
      expect(
        tokens.colors.actionPrimaryBg.toARGB32(),
        isNot(tenant.toARGB32()),
      );
    });

    test('the legacy palette is untouched by the registration', () {
      final ThemeData light = buildLightTheme();
      final ThemeData dark = buildDarkTheme();
      // These are what every existing screen actually paints with. If adding a
      // ThemeExtension had disturbed them, this is where it would show.
      expect(light.extension<AppPalette>(), isNotNull);
      expect(dark.extension<AppPalette>(), isNotNull);
      expect(light.brightness, Brightness.light);
      expect(dark.brightness, Brightness.dark);
      expect(
        light.textTheme.bodyMedium?.color,
        light.extension<AppPalette>()!.textPrimary,
      );
    });
  });

  group('the bundle behaves as a ThemeExtension', () {
    test('lerp tweens colours rather than snapping at the midpoint', () {
      final AnvTokens a = AnvTokens.light;
      final AnvTokens b = AnvTokens.dark;
      final AnvTokens mid = a.lerp(b, 0.5);
      expect(
        mid.colors.bgCanvas.toARGB32(),
        isNot(a.colors.bgCanvas.toARGB32()),
      );
      expect(
        mid.colors.bgCanvas.toARGB32(),
        isNot(b.colors.bgCanvas.toARGB32()),
      );
    });

    testWidgets('context.anv resolves inside a real MaterialApp', (
      WidgetTester tester,
    ) async {
      late AnvTokens seen;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Builder(
            builder: (BuildContext context) {
              seen = context.anv;
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      expect(seen.brightness, Brightness.light);
    });

    testWidgets('and inside a dialog, which sits in a separate route', (
      WidgetTester tester,
    ) async {
      late AnvTokens seen;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildLightTheme(),
          home: Builder(
            builder: (BuildContext outer) {
              return TextButton(
                onPressed: () => showDialog<void>(
                  context: outer,
                  builder: (BuildContext inner) {
                    seen = inner.anv;
                    return const SizedBox.shrink();
                  },
                ),
                child: const Text('open'),
              );
            },
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      expect(seen.brightness, Brightness.light);
    });
  });
}
