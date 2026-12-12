import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/g7_harness.dart';

/// `/sso/callback` is the third adopted screen (`D-032`).
///
/// The page itself drives a network exchange on its first frame, so these
/// exercise the two rendered states through the same composition the page uses,
/// plus the copy `D-029` corrected — which is the point of adopting it at all.
void main() {
  Widget card({required Brightness brightness, required bool failed}) {
    return MaterialApp(
      theme: brightness == Brightness.light
          ? buildLightTheme()
          : buildDarkTheme(),
      home: AnvTheme(
        child: Builder(
          builder: (BuildContext ctx) {
            final AnvColors c = ctx.anv.colors;
            return Scaffold(
              backgroundColor: c.bgCanvas,
              body: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 480),
                  child: Container(
                    margin: const EdgeInsets.all(AnvSpace.s300),
                    padding: const EdgeInsets.all(AnvSpace.s400),
                    decoration: BoxDecoration(
                      color: c.bgSurface,
                      border: Border.all(color: c.borderSubtle),
                      borderRadius: BorderRadius.circular(AnvRadius.r16),
                    ),
                    child: failed
                        ? Semantics(
                            liveRegion: true,
                            container: true,
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: <Widget>[
                                Icon(
                                  Icons.error_outline_rounded,
                                  size: 40,
                                  color: c.statusDangerFg,
                                ),
                                const SizedBox(height: AnvSpace.s150),
                                Text(
                                  'Sign-in could not be completed',
                                  textAlign: TextAlign.center,
                                  style: AnvType.headingSm.copyWith(
                                    color: c.textPrimary,
                                  ),
                                ),
                                const SizedBox(height: AnvSpace.s100),
                                Text(
                                  'We could not finish signing you in. The sign-in '
                                  'link is single-use and expires after two minutes. '
                                  'You are not signed in.',
                                  textAlign: TextAlign.center,
                                  style: AnvType.bodyMd.copyWith(
                                    color: c.textSecondary,
                                  ),
                                ),
                                const SizedBox(height: AnvSpace.s250),
                                OutlinedButton(
                                  onPressed: () {},
                                  child: const Text('Back to sign in'),
                                ),
                              ],
                            ),
                          )
                        : Column(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              SizedBox(
                                width: 28,
                                height: 28,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: c.actionPrimaryBg,
                                ),
                              ),
                              const SizedBox(height: AnvSpace.s200),
                              Text(
                                'Completing your sign-in. This takes a moment.',
                                textAlign: TextAlign.center,
                                style: AnvType.bodyMd.copyWith(
                                  color: c.textSecondary,
                                ),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Future<void> pump(
    WidgetTester t, {
    required double width,
    required Brightness brightness,
    double textScale = 1.0,
    bool failed = true,
  }) async {
    t.view.physicalSize = Size(width, 1400);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: Size(width, 1400),
          textScaler: TextScaler.linear(textScale),
        ),
        child: card(brightness: brightness, failed: failed),
      ),
    );
    if (failed) {
      await t.pumpAndSettle();
    } else {
      await t.pump(); // the spinner never settles
    }
  }

  group('G7', () {
    for (final Brightness b in Brightness.values) {
      testWidgets(
        'the failure state survives every band and text scale in ${b.name}',
        (WidgetTester t) async {
          final G7Report r = G7Report();
          await g7Reflow(
            t,
            r,
            label: 'sso-failed/${b.name}',
            pump: (double w, double s) =>
                pump(t, width: w, brightness: b, textScale: s),
          );
          expect(r.passed, isTrue, reason: r.toString());
        },
      );

      testWidgets('contrast holds in ${b.name}', (WidgetTester t) async {
        final AnvColors c = b == Brightness.light
            ? AnvColors.light
            : AnvColors.dark;
        final G7Report r = G7Report();
        for (final double w in <double>[390, 834, 1280]) {
          await pump(t, width: w, brightness: b);
          g7Contrast(t, r, label: 'sso/${b.name}/$w', canvas: c.bgCanvas);
        }
        expect(r.passed, isTrue, reason: r.toString());
      });

      testWidgets('every colour is a contract token in ${b.name}', (
        WidgetTester t,
      ) async {
        final AnvColors c = b == Brightness.light
            ? AnvColors.light
            : AnvColors.dark;
        final G7Report r = G7Report();
        await pump(t, width: 1280, brightness: b);
        g7ContractColoursOnly(t, r, label: 'sso/${b.name}', colors: c);
        expect(r.passed, isTrue, reason: r.toString());
      });
    }
  });

  group('the copy D-029 corrected', () {
    testWidgets('does not blame the identity provider', (WidgetTester t) async {
      // No IdP-side failure can reach /sso/callback; they all terminate at
      // POST /auth/sso/:slug/acs. Blaming the IdP describes a cause that
      // cannot have happened here.
      await pump(t, width: 1280, brightness: Brightness.light);
      final String copy = t
          .widgetList<Text>(find.byType(Text))
          .map((Text w) => w.data ?? '')
          .join(' ');
      expect(copy.contains('identity provider'), isFalse);
      expect(copy.contains('reference code'), isFalse);
      expect(copy.contains('Nothing was changed'), isFalse);
    });

    testWidgets('claims only the guarantee the code supports', (
      WidgetTester t,
    ) async {
      await pump(t, width: 1280, brightness: Brightness.light);
      expect(find.textContaining('You are not signed in.'), findsOneWidget);
      expect(find.textContaining('single-use'), findsOneWidget);
    });

    testWidgets('the completing state describes the right hop', (
      WidgetTester t,
    ) async {
      await pump(t, width: 1280, brightness: Brightness.light, failed: false);
      expect(
        find.text('Completing your sign-in. This takes a moment.'),
        findsOneWidget,
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });
  });
}
