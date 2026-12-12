import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_ds/testing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Reads the contract this package is generated from, so the assertions below
/// compare Dart against the SOURCE rather than against a second hand-typed copy
/// of the same numbers. Every count is derived; there is no literal like
/// `expect(colors.length, 45)` that could be bumped to make a red test green.
Map<String, dynamic> _contract() {
  final File f = File('../../docs/programme/design-tokens.json');
  // A plain throw, not expect(): this runs while main() builds the group tree,
  // which is outside any test, and expect() throws OutsideTestException there.
  if (!f.existsSync()) {
    throw StateError(
      'design-tokens.json not found at ${f.absolute.path}. '
      'Run these tests from packages/anvatrix_ds.',
    );
  }
  return json.decode(f.readAsStringSync()) as Map<String, dynamic>;
}

int _argb(String hex) => int.parse('FF${hex.replaceAll('#', '')}', radix: 16);

/// `bg/surface-raised` -> the getter name the generator emits.
String _camel(String name) {
  final List<String> parts = name.split(RegExp(r'[/\-_.]+')).where((String p) => p.isNotEmpty).toList();
  final String head = parts.first;
  final String tail = parts.skip(1).map((String p) => p[0].toUpperCase() + p.substring(1)).join();
  return head[0].toLowerCase() + head.substring(1) + tail;
}

/// The generated class has no index, so reflection is out; this maps a token
/// name onto its getter explicitly. A token added to the contract without a
/// matching entry here fails the coverage assertion below, which is the point.
Color? _colorByName(AnvColors c, String token) {
  final Map<String, Color> byName = <String, Color>{
    'bg/canvas': c.bgCanvas, 'bg/surface': c.bgSurface, 'bg/surface-raised': c.bgSurfaceRaised,
    'bg/sunken': c.bgSunken, 'bg/inverse': c.bgInverse, 'bg/brand': c.bgBrand,
    'bg/hover': c.bgHover, 'bg/selected': c.bgSelected, 'bg/disabled': c.bgDisabled,
    'text/brand': c.textBrand,
    'text/primary': c.textPrimary, 'text/secondary': c.textSecondary, 'text/tertiary': c.textTertiary,
    'text/disabled': c.textDisabled, 'text/inverse': c.textInverse, 'text/link': c.textLink,
    'text/on-accent': c.textOnAccent,
    'border/subtle': c.borderSubtle, 'border/default': c.borderDefault, 'border/control': c.borderControl,
    'border/strong': c.borderStrong, 'border/focus': c.borderFocus, 'border/focus-offset': c.borderFocusOffset,
    'action/primary/bg': c.actionPrimaryBg, 'action/primary/bg-hover': c.actionPrimaryBgHover,
    'action/primary/fg': c.actionPrimaryFg, 'action/secondary/bg': c.actionSecondaryBg,
    'action/secondary/fg': c.actionSecondaryFg, 'action/danger/bg': c.actionDangerBg,
    // bg-hover is mapped for BOTH filled variants. It was mapped for primary
    // and not for danger, so this assertion has been reporting one homeless
    // contract token since action/danger/bg-hover was added — a red test, not a
    // hidden one, but red for a reason that is in the map rather than the code:
    // AnvColors.actionDangerBgHover exists and is generated correctly.
    'action/danger/bg-hover': c.actionDangerBgHover,
    'action/danger/fg': c.actionDangerFg,
    'action/success/bg': c.actionSuccessBg, 'action/success/fg': c.actionSuccessFg,
    // The control BOUNDARY. A filled button's FILL cannot satisfy SC 1.4.11 on
    // a dark raised surface (2.37:1); the border can, and does (5.49:1).
    'action/primary/border': c.actionPrimaryBorder,
    'action/danger/border': c.actionDangerBorder,
    'action/success/border': c.actionSuccessBorder,
    'status/success/bg': c.statusSuccessBg, 'status/success/fg': c.statusSuccessFg,
    'status/success/border': c.statusSuccessBorder,
    'status/warning/bg': c.statusWarningBg, 'status/warning/fg': c.statusWarningFg,
    'status/warning/border': c.statusWarningBorder,
    'status/danger/bg': c.statusDangerBg, 'status/danger/fg': c.statusDangerFg,
    'status/danger/border': c.statusDangerBorder,
    'status/info/bg': c.statusInfoBg, 'status/info/fg': c.statusInfoFg,
    'status/info/border': c.statusInfoBorder,
    'nav/rest-fg': c.navRestFg, 'nav/active-fg': c.navActiveFg, 'nav/active-bg': c.navActiveBg,
    'nav/zone-fg': c.navZoneFg,
  };
  return byName[token];
}

void main() {
  final Map<String, dynamic> contract = _contract();

  group('semantic colours', () {
    final Map<String, dynamic> semantic = contract['semantic'] as Map<String, dynamic>;

    test('every contract token has a getter, in both modes, with the contract value', () {
      final List<String> missing = <String>[];
      for (final MapEntry<String, dynamic> e in semantic.entries) {
        final Map<String, dynamic> value = (e.value as Map<String, dynamic>)[r'$value'] as Map<String, dynamic>;
        final Color? light = _colorByName(AnvColors.light, e.key);
        final Color? dark = _colorByName(AnvColors.dark, e.key);
        if (light == null || dark == null) {
          missing.add(e.key);
          continue;
        }
        expect(light.toARGB32(), _argb(value['light'] as String),
            reason: '${e.key} light should be ${value['light']}');
        expect(dark.toARGB32(), _argb(value['dark'] as String),
            reason: '${e.key} dark should be ${value['dark']}');
      }
      expect(missing, isEmpty,
          reason: 'these contract tokens have no getter in AnvColors — regenerate, '
              'then add them to _colorByName: $missing');
    });

    test('the identifier mapping the generator uses is reproducible', () {
      for (final String token in semantic.keys) {
        expect(_camel(token), matches(RegExp(r'^[a-z][A-Za-z0-9]*$')),
            reason: '$token must map to a Dart identifier');
      }
    });

    test('a mode-invariant token is identical across modes; a flipping one is not', () {
      expect(AnvColors.light.bgBrand.toARGB32(), AnvColors.dark.bgBrand.toARGB32(),
          reason: 'bg/brand is the same hue in both modes by contract');
      expect(AnvColors.light.bgCanvas.toARGB32(), isNot(AnvColors.dark.bgCanvas.toARGB32()),
          reason: 'bg/canvas must differ, or dark mode is not dark');
    });

    test('lerp is a real tween, not a switch', () {
      final AnvColors mid = AnvColors.lerp(AnvColors.light, AnvColors.dark, 0.5);
      expect(mid.bgCanvas.toARGB32(), isNot(AnvColors.light.bgCanvas.toARGB32()));
      expect(mid.bgCanvas.toARGB32(), isNot(AnvColors.dark.bgCanvas.toARGB32()));
    });
  });

  group('type', () {
    final Map<String, dynamic> type = contract['type'] as Map<String, dynamic>;
    final List<TextStyle> styles = <TextStyle>[
      AnvType.displayLg, AnvType.displayMd, AnvType.headingLg, AnvType.headingMd,
      AnvType.headingSm, AnvType.bodyLg, AnvType.bodyMd, AnvType.bodySm,
      AnvType.labelMd, AnvType.labelSm, AnvType.caption, AnvType.monoMd,
    ];

    test('one style per contract entry', () {
      expect(styles.length, type.length);
    });

    test('no style inherits, and every one carries a colour', () {
      for (final TextStyle s in styles) {
        expect(s.inherit, isFalse,
            reason: 'an inheriting style merges the legacy DefaultTextStyle into a '
                'token the contract fully specifies');
        expect(s.color, isNotNull,
            reason: 'inherit:false with a null colour paints black, which is '
                'silently wrong in dark mode');
      }
    });

    test('each style binds the family its contract entry asks for', () {
      // Not one family for all of them: `mono/md` carries `mono: true` and the
      // design file's `family/mono` is Roboto Mono, not Inter. This test failed
      // when foundations.mjs was corrected to match the export, which is what a
      // contract test is for.
      final String ui = contract['font']['ui'][r'$value'] as String;
      final String mono = contract['font']['mono'][r'$value'] as String;
      for (final MapEntry<String, dynamic> e in type.entries) {
        final Map<String, dynamic> v = (e.value as Map<String, dynamic>)[r'$value'] as Map<String, dynamic>;
        final bool isMono = v['mono'] == true;
        final TextStyle s = styles[type.keys.toList().indexOf(e.key)];
        expect(s.fontFamily, isMono ? mono : ui, reason: '${e.key} font family');
      }
      expect(AnvType.monoMd.fontFamily, mono);
      expect(AnvType.bodyMd.fontFamily, ui);
      expect(mono, isNot(ui), reason: 'if these coincide, mono/md names no distinction');
    });

    test('height is emitted as the line/size ratio, not a hand-computed decimal', () {
      final Map<String, dynamic> bodyMd = (type['body/md'] as Map<String, dynamic>)[r'$value'] as Map<String, dynamic>;
      final num size = bodyMd['size'] as num;
      final num line = bodyMd['line'] as num;
      expect(AnvType.bodyMd.fontSize, size.toDouble());
      expect(AnvType.bodyMd.height, line / size);
    });
  });

  group('scale', () {
    test('spacing matches the contract step for step', () {
      final Map<String, dynamic> space = contract['space'] as Map<String, dynamic>;
      final Map<String, double> emitted = <String, double>{
        '0': AnvSpace.s0, '25': AnvSpace.s25, '50': AnvSpace.s50, '75': AnvSpace.s75,
        '100': AnvSpace.s100, '150': AnvSpace.s150, '200': AnvSpace.s200, '250': AnvSpace.s250,
        '300': AnvSpace.s300, '400': AnvSpace.s400, '500': AnvSpace.s500, '600': AnvSpace.s600,
        '800': AnvSpace.s800, '1000': AnvSpace.s1000, '1200': AnvSpace.s1200,
      };
      expect(emitted.length, space.length);
      for (final MapEntry<String, double> e in emitted.entries) {
        expect(e.value, (space[e.key][r'$value'] as num).toDouble(), reason: 'space.${e.key}');
      }
    });

    test('radius is named by value, so a legacy rename cannot survive', () {
      // AppRadius.sm is 8 and the contract's sm is 6. If this package used
      // t-shirt names, a find-and-replace migration would compile and silently
      // change every corner. There is deliberately no AnvRadius.sm to rename to.
      expect(AnvRadius.r6, 6.0);
      expect(AnvRadius.r8, 8.0);
      expect(AnvRadius.r12, 12.0);
      expect(AnvRadius.r16, 16.0);
      expect(AnvRadius.pill, 999.0);
    });
  });

  group('motion', () {
    test('durations match the contract', () {
      final Map<String, dynamic> m = contract['motion'] as Map<String, dynamic>;
      expect(AnvDuration.instant.inMilliseconds, m['duration/instant']);
      expect(AnvDuration.fast.inMilliseconds, m['duration/fast']);
      expect(AnvDuration.base.inMilliseconds, m['duration/base']);
      expect(AnvDuration.slow.inMilliseconds, m['duration/slow']);
      expect(AnvDuration.deliberate.inMilliseconds, m['duration/deliberate']);
    });

    test('easings are the contract control points, not a Material lookalike', () {
      expect(AnvEasing.standard, const Cubic(0.2, 0, 0, 1));
      expect(AnvEasing.decelerate, const Cubic(0, 0, 0, 1));
      expect(AnvEasing.accelerate, const Cubic(0.3, 0, 1, 1));
      expect(AnvEasing.standard, isNot(Curves.fastOutSlowIn));
    });
  });

  group('breakpoints', () {
    test('there are three bands, not four', () {
      // A fourth `wide` band was specified at 1440+ and drawn at zero frames.
      // It was removed 28-Aug-2026 (Q-009, D-016) rather than left as a band
      // the design file did not cover. Guard the count so it cannot creep back
      // in without someone reading this comment.
      expect(AnvBreakpoints.all.map((AnvBand b) => b.name),
          <String>['mobile', 'tablet', 'desktop']);
    });

    test('the widest band has no upper edge', () {
      expect(AnvBreakpoints.desktop.max, isNull);
    });

    test('desktop caps its CONTENT at 1440 without ending the band there', () {
      // This is the distinction the fourth band got wrong. 1440 is where the
      // content stops growing, not where a new set of designs begins — so it
      // is a property of the desktop band, and a 2560px window is still
      // desktop.
      expect(AnvBreakpoints.desktop.contentMax, 1440.0);
      expect(AnvBreakpoints.desktop.contains(2560), isTrue);
      expect(AnvBreakpoints.mobile.contentMax, isNull);
      expect(AnvBreakpoints.tablet.contentMax, isNull);
    });

    test('bandFor is correct on both sides of every boundary', () {
      expect(anvBandFor(319).name, 'mobile');
      expect(anvBandFor(320).name, 'mobile');
      expect(anvBandFor(599).name, 'mobile');
      expect(anvBandFor(600).name, 'tablet');
      expect(anvBandFor(1023).name, 'tablet');
      expect(anvBandFor(1024).name, 'desktop');
      expect(anvBandFor(1439).name, 'desktop');
      expect(anvBandFor(1440).name, 'desktop');
      expect(anvBandFor(2560).name, 'desktop');
    });
  });

  group('elevation', () {
    test('the ink is the contract ink, and dark has none', () {
      // Not a style choice: black at the strongest alpha over the dark surface
      // measures 1.047:1, fainter than the weakest light shadow at 1.140:1.
      // Dark raises the surface instead (Q-012, D-021).
      expect(AnvElevation.lightInk, const Color(0xFF000000));
      expect(AnvElevation.darkInk, isNull);
      expect(AnvElevation.level4.shadowsIn(Brightness.dark), isEmpty,
          reason: 'the strongest level still casts nothing in dark');
      expect(AnvElevation.level4.shadowsIn(Brightness.light), hasLength(1));
      expect(AnvElevation.level0.shadowsIn(Brightness.light), isEmpty,
          reason: 'level 0 is not raised in either mode');
    });

    test('level 0 casts nothing', () {
      expect(AnvElevation.level0.shadows(const Color(0xFF000000)), isEmpty);
    });

    test('blur is converted from the CSS radius, not copied', () {
      // contract blur 2 -> sigma 1 -> Flutter blurRadius (1 - 0.5) / 0.57735
      const double expected = (2 / 2 - 0.5) / 0.57735;
      expect(AnvElevation.level1.blurRadius, closeTo(expected, 0.002));
      expect(AnvElevation.level1.blurRadius, isNot(2.0),
          reason: 'copying the CSS radius straight into blurRadius would over-blur');
    });

    test('the ink is required, so nothing is invented', () {
      final List<BoxShadow> s = AnvElevation.level2.shadows(const Color(0xFF123456));
      expect(s, hasLength(1));
      expect(s.first.color.a, closeTo(0.08, 0.005));
    });
  });

  group('chart', () {
    test('the categorical palette has the contract length in both modes', () {
      final int n = (contract['chart']['categorical'] as Map<String, dynamic>).length;
      expect(AnvChart.light.categorical, hasLength(n));
      expect(AnvChart.dark.categorical, hasLength(n));
    });

    test('no categorical hue repeats — a repeat would merge two series', () {
      final Set<int> seen = AnvChart.light.categorical.map((Color c) => c.toARGB32()).toSet();
      expect(seen, hasLength(AnvChart.light.categorical.length));
    });
  });

  group('the scope', () {
    testWidgets('context.anv resolves in both brightnesses', (WidgetTester tester) async {
      for (final Brightness b in Brightness.values) {
        late AnvTokens seen;
        await tester.pumpWidget(AnvPreview(
          brightness: b,
          child: Builder(builder: (BuildContext context) {
            seen = context.anv;
            return const SizedBox.shrink();
          }),
        ));
        expect(seen.brightness, b);
        expect(seen.colors.bgCanvas.toARGB32(),
            AnvTokens.forBrightness(b).colors.bgCanvas.toARGB32());
      }
    });

    testWidgets('an unscoped context throws rather than guessing light', (WidgetTester tester) async {
      await tester.pumpWidget(MaterialApp(
        theme: ThemeData(extensions: const <ThemeExtension<dynamic>>[]),
        home: Builder(builder: (BuildContext context) {
          expect(() => context.anv, throwsA(isA<FlutterError>()));
          return const SizedBox.shrink();
        }),
      ));
    });

    testWidgets('AnvPreview actually renders its child', (WidgetTester tester) async {
      await tester.pumpWidget(const AnvPreview(child: Text('hello')));
      expect(find.text('hello'), findsOneWidget);
    });
  });

  group('the overlay scrim', () {
    // Why this token exists at all: a scrim bound to bg/inverse flipped with the
    // mode and laid a near-white sheet over a dark-mode drawer, hiding the page
    // it was meant to dim (D-042). bg/inverse had already done this once, to the
    // sign-in brand panel. The ink must be mode-stable; only the alpha may move.
    test('is the SAME ink in both modes', () {
      final Color light = AnvOverlay.scrimIn(Brightness.light);
      final Color dark = AnvOverlay.scrimIn(Brightness.dark);
      expect(light.toARGB32() & 0x00FFFFFF, dark.toARGB32() & 0x00FFFFFF);
      expect(light.toARGB32() & 0x00FFFFFF,
          AnvOverlay.scrimInk.toARGB32() & 0x00FFFFFF);
    });

    test('is heavier in dark, because a dark canvas has less to veil', () {
      expect(AnvOverlay.scrimIn(Brightness.dark).a,
          greaterThan(AnvOverlay.scrimIn(Brightness.light).a));
    });

    test('is translucent in both modes - an opaque scrim is not a scrim', () {
      for (final Brightness b in Brightness.values) {
        final double a = AnvOverlay.scrimIn(b).a;
        expect(a, greaterThan(0.0), reason: 'scrim is invisible in ${b.name}');
        expect(a, lessThan(1.0),
            reason: 'an opaque scrim in ${b.name} hides the layer behind it');
      }
    });

    test('darkens whichever canvas it is laid over', () {
      final double ink = AnvOverlay.scrimInk.computeLuminance();
      expect(ink, lessThan(AnvColors.light.bgCanvas.computeLuminance()));
      expect(ink, lessThanOrEqualTo(AnvColors.dark.bgCanvas.computeLuminance()));
    });
  });

  group('the affirmative filled control', () {
    // Why this token exists: action/danger/* existed and action/success/* did not,
    // so the only success colour in the system was status/success/* -- a CHIP, a
    // tinted ground carrying dark-green text. Nothing could fill a control that
    // prints white, and every green control in the design file was therefore drawn
    // in the primary blue (D-048). The forcing case is the punch circle, whose
    // accent is success for PUNCH IN and error for PUNCH OUT.
    double ratio(Color fg, Color bg) {
      final double a = fg.computeLuminance(), b = bg.computeLuminance();
      return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
    }

    test('prints white legibly, in both modes', () {
      for (final AnvColors c in <AnvColors>[AnvColors.light, AnvColors.dark]) {
        expect(ratio(c.actionSuccessFg, c.actionSuccessBg), greaterThanOrEqualTo(4.5),
            reason: 'white on the success fill must clear body contrast');
      }
    });

    test('is a distinct control colour, not the primary one', () {
      expect(AnvColors.light.actionSuccessBg.toARGB32(),
          isNot(AnvColors.light.actionPrimaryBg.toARGB32()));
      expect(AnvColors.light.actionSuccessBg.toARGB32(),
          isNot(AnvColors.light.actionDangerBg.toARGB32()));
    });

    test('holds one value across modes, so an affirmative action never changes hue', () {
      expect(AnvColors.light.actionSuccessBg.toARGB32(),
          AnvColors.dark.actionSuccessBg.toARGB32());
    });

    test('is a fill, not the chip ink -- the two must not be confused', () {
      expect(AnvColors.light.actionSuccessBg.toARGB32(),
          isNot(AnvColors.light.statusSuccessBg.toARGB32()),
          reason: 'status/success/bg is a tint; filling a button with it loses white text');
    });

    test('the border carries the boundary in dark, as it does for danger', () {
      expect(AnvColors.dark.actionSuccessBorder.toARGB32(),
          AnvColors.dark.actionDangerBorder.toARGB32(),
          reason: 'both filled controls lean on the same neutral boundary in dark');
    });
  });
}
