import 'dart:convert';
import 'dart:io';

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _contract() {
  final File f = File('../../docs/programme/design-tokens.json');
  if (!f.existsSync()) {
    throw StateError('design-tokens.json not found at ${f.absolute.path}.');
  }
  return json.decode(f.readAsStringSync()) as Map<String, dynamic>;
}

void main() {
  final Map<String, dynamic> component = _contract()['component'] as Map<String, dynamic>;

  group('geometry comes from the frames, not from Dart', () {
    test('every emitted number matches the measured contract', () {
      final Map<String, dynamic> b = component['button'] as Map<String, dynamic>;
      final Map<String, dynamic> f = component['field'] as Map<String, dynamic>;
      expect(AnvComponentGeometry.buttonHeight, (b['height'] as num).toDouble());
      expect(AnvComponentGeometry.buttonRadius, (b['radius'] as num).toDouble());
      expect(AnvComponentGeometry.fieldHeight, (f['height'] as num).toDouble());
      expect(AnvComponentGeometry.fieldRadius, (f['radius'] as num).toDouble());
      expect(AnvComponentGeometry.cardRadius,
          ((component['card'] as Map<String, dynamic>)['radius'] as num).toDouble());
      expect(AnvComponentGeometry.dialogRadius,
          ((component['dialog'] as Map<String, dynamic>)['radius'] as num).toDouble());
    });

    test('the contract disagrees with the legacy scale, which is the whole point', () {
      // Legacy: button height 48, AppRadius.md 12. If these ever coincide, the
      // ambient-inheritance risk this package guards against has gone away and
      // this test should be deleted deliberately, not silently.
      expect(AnvComponentGeometry.buttonHeight, isNot(48.0));
      expect(AnvComponentGeometry.buttonRadius, isNot(12.0));
    });
  });

  group('AnvTheme applies to a subtree and only to that subtree', () {
    testWidgets('a button inside it takes contract geometry', (WidgetTester tester) async {
      late ThemeData inside;
      await tester.pumpWidget(AnvPreview(
        child: AnvTheme(
          child: Builder(builder: (BuildContext c) {
            inside = Theme.of(c);
            return const SizedBox.shrink();
          }),
        ),
      ));
      final ButtonStyle? style = inside.filledButtonTheme.style;
      expect(style, isNotNull);
      final Size? min = style!.minimumSize?.resolve(<WidgetState>{});
      expect(min?.height, AnvComponentGeometry.buttonHeight);
      expect(
        style.backgroundColor?.resolve(<WidgetState>{})?.toARGB32(),
        AnvColors.light.actionPrimaryBg.toARGB32(),
      );
    });

    testWidgets('the theme outside it is untouched', (WidgetTester tester) async {
      late ThemeData outside;
      late ThemeData inside;
      await tester.pumpWidget(AnvPreview(
        child: Builder(builder: (BuildContext o) {
          outside = Theme.of(o);
          return AnvTheme(
            child: Builder(builder: (BuildContext i) {
              inside = Theme.of(i);
              return const SizedBox.shrink();
            }),
          );
        }),
      ));
      // The scoped theme differs...
      expect(inside.filledButtonTheme.style, isNotNull);
      // ...and the ambient one is whatever it was, unchanged by the wrap.
      expect(outside.filledButtonTheme.style?.minimumSize, isNull);
    });

    testWidgets('it follows the ambient brightness rather than naming a mode',
        (WidgetTester tester) async {
      late ThemeData dark;
      await tester.pumpWidget(AnvPreview(
        brightness: Brightness.dark,
        child: AnvTheme(
          child: Builder(builder: (BuildContext c) {
            dark = Theme.of(c);
            return const SizedBox.shrink();
          }),
        ),
      ));
      expect(
        dark.filledButtonTheme.style?.backgroundColor?.resolve(<WidgetState>{})?.toARGB32(),
        AnvColors.dark.actionPrimaryBg.toARGB32(),
      );
    });

    testWidgets('a real FilledButton keeps the 48dp tap target around the 40px box',
        (WidgetTester tester) async {
      await tester.pumpWidget(AnvPreview(
        child: AnvTheme(
          child: Center(
            child: FilledButton(onPressed: () {}, child: const Text('Approve')),
          ),
        ),
      ));

      // The contract's 40 is the VISUAL height — it is what the Figma frame
      // measures and what the fill paints. Flutter then expands the hit area to
      // Material's 48dp minimum via `materialTapTargetSize: padded`, which is
      // the default and satisfies SC 2.5.8. The two numbers are both correct and
      // they are not the same number.
      //
      // Anyone "fixing" the 8px gap by setting MaterialTapTargetSize.shrinkWrap
      // would be shrinking the touch target below the accessibility minimum to
      // make a design measurement match. This test exists to make that trade
      // visible rather than to be silenced.
      final Size hitArea = tester.getSize(find.byType(FilledButton));
      expect(hitArea.height, 48.0, reason: 'Material pads the tap target to 48dp');

      final Size painted = tester.getSize(find.descendant(
        of: find.byType(FilledButton),
        matching: find.byType(Material).last,
      ));
      expect(painted.height, AnvComponentGeometry.buttonHeight,
          reason: 'the painted box is the contract height');
    });

    testWidgets('disabled resolves to the contract disabled tokens', (WidgetTester tester) async {
      late ThemeData t;
      await tester.pumpWidget(AnvPreview(
        child: AnvTheme(
          child: Builder(builder: (BuildContext c) {
            t = Theme.of(c);
            return const SizedBox.shrink();
          }),
        ),
      ));
      final ButtonStyle s = t.filledButtonTheme.style!;
      expect(
        s.backgroundColor?.resolve(<WidgetState>{WidgetState.disabled})?.toARGB32(),
        AnvColors.light.bgDisabled.toARGB32(),
      );
      expect(
        s.foregroundColor?.resolve(<WidgetState>{WidgetState.disabled})?.toARGB32(),
        AnvColors.light.textDisabled.toARGB32(),
      );
    });
  });

  group('no component theme paints a baked light colour in dark mode', () {
    // Every AnvType style is `inherit: false` with a BAKED light text colour, so
    // any component theme that forwards one without an explicit override paints
    // near-black on a dark surface. That is exactly what dialogTheme did:
    // #1C232D on #2E3643 is 1.30:1, against a 4.5:1 requirement. It shipped
    // because no test read dialogTheme and check-contrast only walks semantic
    // token PAIRS, never composed component styles — so nothing looked.
    //
    // This asserts the property rather than the instance: in a dark subtree,
    // every text style the applied theme exposes must carry a colour that is
    // legible on that component's own surface.
    double luminance(Color c) {
      double ch(double v) =>
          v <= 0.03928 ? v / 12.92 : math.pow((v + 0.055) / 1.055, 2.4).toDouble();
      return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
    }
    double ratio(Color a, Color b) {
      final double x = luminance(a), y = luminance(b);
      return (math.max(x, y) + 0.05) / (math.min(x, y) + 0.05);
    }

    testWidgets('dark component text clears 4.5:1 on its own surface',
        (WidgetTester tester) async {
      late ThemeData t;
      await tester.pumpWidget(AnvPreview(
        brightness: Brightness.dark,
        child: AnvTheme(
          child: Builder(builder: (BuildContext c) {
            t = Theme.of(c);
            return const SizedBox.shrink();
          }),
        ),
      ));
      const AnvColors c = AnvColors.dark;

      final List<(String, TextStyle?, Color)> cases = <(String, TextStyle?, Color)>[
        ('dialogTheme.titleTextStyle', t.dialogTheme.titleTextStyle, c.bgSurfaceRaised),
        ('popupMenuTheme.textStyle', t.popupMenuTheme.textStyle, c.bgSurfaceRaised),
        ('tooltipTheme.textStyle', t.tooltipTheme.textStyle, c.bgInverse),
      ];
      for (final (String name, TextStyle? style, Color bg) in cases) {
        expect(style, isNotNull, reason: '$name is missing');
        expect(style!.color, isNotNull, reason: '$name has no colour');
        expect(ratio(style.color!, bg), greaterThanOrEqualTo(4.5),
            reason: '$name paints ${style.color} on $bg — unreadable in dark mode');
      }
    });
  });

  group('the contract type scale survives the host application (Q-013)', () {
    // The host multiplies every text size by (width / 400).clamp(0.88, 1.0).
    // These assert that the multiplication stops at the AnvTheme boundary and
    // that the user's own accessibility setting does not.
    Future<double> scalerInside(WidgetTester tester,
        {required double ambient, bool apply = true}) async {
      late TextScaler seen;
      await tester.pumpWidget(AnvPreview(
        child: Builder(builder: (BuildContext outer) {
          return MediaQuery(
            data: MediaQuery.of(outer)
                .copyWith(textScaler: TextScaler.linear(ambient)),
            child: AnvTheme(
              applyContractTextScale: apply,
              child: Builder(builder: (BuildContext c) {
                seen = MediaQuery.textScalerOf(c);
                return const SizedBox.shrink();
              }),
            ),
          );
        }),
      ));
      return seen.scale(14) / 14;
    }

    testWidgets('a host width nudge does not reach an adopted screen',
        (WidgetTester tester) async {
      // 0.88 is what the host applies at 352px and below.
      expect(await scalerInside(tester, ambient: 0.88), 1.0,
          reason: 'a contract 14px paints at 14px, not 12.32px');
    });

    testWidgets('opting out restores the ambient scaler',
        (WidgetTester tester) async {
      expect(await scalerInside(tester, ambient: 0.88, apply: false), 0.88);
    });

    testWidgets("the user's own text-scale preference is still honoured",
        (WidgetTester tester) async {
      tester.platformDispatcher.textScaleFactorTestValue = 1.3;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      // The host would have painted 0.88 * 1.3; only the 0.88 is dropped.
      expect(await scalerInside(tester, ambient: 0.88 * 1.3), closeTo(1.3, 1e-9));
    });
  });
}
