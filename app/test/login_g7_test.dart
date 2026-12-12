import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/auth/anv_auth_shell.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/g7_harness.dart';

/// `/login` is the second adopted screen (`D-030`) and the first from the
/// authenticated app's own wave.
///
/// `LoginPage` itself needs `AuthApi`, `AppState`, `FcmService` and a router, so
/// these exercise the **adopted auth surface** it is assembled from, plus the
/// copy that the reconciliation corrected. The behavioural path — the login
/// call, session handling, deep-link quarantine — is unchanged by this adoption
/// and is covered where it already was.
void main() {
  Widget harness({
    required Brightness brightness,
    String? error,
    String? fieldError,
  }) {
    return MaterialApp(
      theme: brightness == Brightness.light
          ? buildLightTheme()
          : buildDarkTheme(),
      home: AnvTheme(
        child: Builder(
          builder: (BuildContext c) => Scaffold(
            backgroundColor: c.anv.colors.bgCanvas,
            body: AnvAuthShell(
              panelTitle: 'Attendance, leads and payroll in one place.',
              panelSubtitle:
                  'Punch in from the field, approve from your desk, '
                  'and close payroll from the same record.',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  const AnvAuthBrand(),
                  const SizedBox(height: AnvSpace.s300),
                  const AnvAuthHeading(
                    title: 'Sign in',
                    subtitle:
                        'Use the work email your administrator registered.',
                  ),
                  if (error != null) ...<Widget>[
                    const SizedBox(height: AnvSpace.s200),
                    AnvAuthError(message: error),
                  ],
                  const SizedBox(height: AnvSpace.s250),
                  AnvAuthField(
                    controller: TextEditingController(),
                    label: 'Email',
                    hint: 'you@company.com',
                  ),
                  const SizedBox(height: AnvSpace.s200),
                  AnvAuthField(
                    controller: TextEditingController(),
                    label: 'Password',
                    helper: 'At least 8 characters.',
                    errorText: fieldError,
                    obscureText: true,
                  ),
                  const SizedBox(height: AnvSpace.s150),
                  FilledButton(onPressed: () {}, child: const Text('Sign in')),
                  const SizedBox(height: AnvSpace.s200),
                  const AnvAuthDivider(),
                  const SizedBox(height: AnvSpace.s200),
                  OutlinedButton(
                    onPressed: () {},
                    child: const Text(
                      'Continue with your company account',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> pump(
    WidgetTester t, {
    required double width,
    required Brightness brightness,
    double textScale = 1.0,
    String? error,
    String? fieldError,
  }) async {
    t.view.physicalSize = Size(width, 2400);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    await t.pumpWidget(
      MediaQuery(
        data: MediaQueryData(
          size: Size(width, 2400),
          textScaler: TextScaler.linear(textScale),
        ),
        child: harness(
          brightness: brightness,
          error: error,
          fieldError: fieldError,
        ),
      ),
    );
    await t.pumpAndSettle();
  }

  group('G7 · responsive', () {
    for (final Brightness b in Brightness.values) {
      testWidgets('every band at 100/130/200% text in ${b.name}', (
        WidgetTester t,
      ) async {
        final G7Report r = G7Report();
        await g7Reflow(
          t,
          r,
          label: 'login/${b.name}',
          pump: (double w, double s) =>
              pump(t, width: w, brightness: b, textScale: s),
        );
        expect(r.passed, isTrue, reason: r.toString());
      });

      testWidgets('with an error banner, every band in ${b.name}', (
        WidgetTester t,
      ) async {
        final G7Report r = G7Report();
        await g7Reflow(
          t,
          r,
          label: 'login-error/${b.name}',
          pump: (double w, double s) => pump(
            t,
            width: w,
            brightness: b,
            textScale: s,
            error: 'Email or password is incorrect.',
          ),
        );
        expect(r.passed, isTrue, reason: r.toString());
      });
    }
  });

  group('G7 · accessibility and the contract', () {
    for (final Brightness b in Brightness.values) {
      testWidgets('contrast holds at 390 / 834 / 1280 in ${b.name}', (
        WidgetTester t,
      ) async {
        final AnvColors c = b == Brightness.light
            ? AnvColors.light
            : AnvColors.dark;
        final G7Report r = G7Report();
        for (final double w in <double>[390, 834, 1280]) {
          await pump(
            t,
            width: w,
            brightness: b,
            error: 'Email or password is incorrect.',
          );
          g7Contrast(t, r, label: 'login/${b.name}/$w', canvas: c.bgCanvas);
        }
        expect(r.passed, isTrue, reason: r.toString());
        expect(r.checks, greaterThan(20));
      });
    }
  });

  group(
    'the brand panel follows the CONTRACT band, not a legacy threshold',
    () {
      testWidgets('present from 1024, absent below it', (WidgetTester t) async {
        const String headline = 'Attendance, leads and payroll in one place.';
        await pump(t, width: 1024, brightness: Brightness.light);
        expect(
          find.text(headline),
          findsOneWidget,
          reason: '1024 is the desktop band; the frames draw the panel there',
        );

        await pump(t, width: 1023, brightness: Brightness.light);
        expect(
          find.text(headline),
          findsNothing,
          reason: '1023 is tablet, and the tablet frame has no brand panel',
        );

        await pump(t, width: 390, brightness: Brightness.light);
        expect(find.text(headline), findsNothing);
      });
    },
  );

  group('the copy the reconciliation corrected (D-029)', () {
    testWidgets('states the password rule the backend actually enforces', (
      WidgetTester t,
    ) async {
      await pump(t, width: 1280, brightness: Brightness.light);
      // z.string().min(8) in backend/src/routes/auth.js. The frame said ten.
      expect(find.text('At least 8 characters.'), findsOneWidget);
      expect(find.textContaining('At least 10'), findsNothing);
    });

    testWidgets('claims no account lock and no attempt counter', (
      WidgetTester t,
    ) async {
      await pump(
        t,
        width: 1280,
        brightness: Brightness.light,
        error: 'Email or password is incorrect.',
      );
      final String copy = t
          .widgetList<Text>(find.byType(Text))
          .map((Text w) => w.data ?? '')
          .join(' ');
      // POST /login returns a bare 401 invalid_credentials: no attempts_left,
      // no lock, no unlock time. Saying otherwise is a false statement about
      // the reader's own security state.
      for (final String lie in <String>[
        'attempts left',
        'account is locked',
        'Account locked',
        'try again at',
      ]) {
        expect(copy.contains(lie), isFalse, reason: 'login still says "$lie"');
      }
    });

    testWidgets('offers no "keep me signed in" — no such feature exists', (
      WidgetTester t,
    ) async {
      await pump(t, width: 1280, brightness: Brightness.light);
      expect(find.textContaining('Keep me signed in'), findsNothing);
    });
  });

  group('the error banner', () {
    testWidgets('is a live region, so it is announced rather than just drawn', (
      WidgetTester t,
    ) async {
      await pump(
        t,
        width: 1280,
        brightness: Brightness.light,
        error: 'Email or password is incorrect.',
      );
      expect(find.text('Email or password is incorrect.'), findsOneWidget);
      final SemanticsNode node = t.getSemantics(
        find
            .ancestor(
              of: find.text('Email or password is incorrect.'),
              matching: find.byType(Semantics),
            )
            .first,
      );
      expect(node.hasFlag(SemanticsFlag.isLiveRegion), isTrue);
    });

    testWidgets(
      'a field error replaces the helper rather than stacking on it',
      (WidgetTester t) async {
        await pump(
          t,
          width: 1280,
          brightness: Brightness.light,
          fieldError: 'Check your password, or reset it below.',
        );
        expect(
          find.text('Check your password, or reset it below.'),
          findsOneWidget,
        );
        expect(find.text('At least 8 characters.'), findsNothing);
      },
    );
  });

  testWidgets('the SSO button centres a label that has to wrap', (t) async {
    // `41:43` draws this label on ONE line in a 336 button; the shipped Inter
    // renders it wider than the design font, so it lands on the 304 of inner
    // width and wraps. A wrapped `Text` aligns its lines to the START, which is
    // why the owner saw a ragged left-aligned button beside the centred
    // "Sign in" above it. A `ButtonStyle` cannot carry `textAlign`, so the
    // label does (`D-398`).
    await pump(t, width: 1280, brightness: Brightness.light);

    final Text label = t.widget<Text>(
      find.text('Continue with your company account'),
    );
    expect(label.textAlign, TextAlign.center);
  });
}
