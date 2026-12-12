import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/embed_api.dart';
import 'package:anvatrix_crm/widgets/embed_public_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/g7_harness.dart';

/// **G7 — parity / quality, on the first adopted screen.**
///
/// `/embed/:token` is the only screen in `tools/design-adoption.json`, so it is
/// the only one G7 can honestly be run against. The harness in
/// `support/g7_harness.dart` is the reusable part; this file is one screen's
/// application of it.
void main() {
  const EmbedPayload payload = EmbedPayload(
    reportKey: 'funnel',
    title: 'Funnel report',
    subtitle:
        '2026-05-31 to 2026-08-28  ·  1,248 leads · 184 won · 15% conversion',
    headers: <String>['Stage', 'Reached', '% of entry', 'Step conversion'],
    rows: <List<String>>[
      <String>['Leads', '1,248', '100%', '—'],
      <String>['Opportunity', '512', '41%', '41%'],
      <String>['Customer', '236', '19%', '46%'],
      <String>['Won', '184', '15%', '78%'],
    ],
    footer: <String>['Lost (leakage)', '311', '—', '—'],
    poweredBy: 'Anvatrix',
  );

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    required Brightness brightness,
    double textScale = 1.0,
    bool loading = false,
    bool error = false,
    EmbedPayload? data = payload,
  }) async {
    tester.view.physicalSize = Size(width, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: brightness == Brightness.light
            ? buildLightTheme()
            : buildDarkTheme(),
        home: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 2000),
            textScaler: TextScaler.linear(textScale),
          ),
          child: AnvTheme(
            child: Builder(
              builder: (BuildContext c) => Scaffold(
                backgroundColor: c.anv.colors.bgCanvas,
                body: EmbedPublicView(
                  loading: loading,
                  error: error,
                  data: data,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // A CircularProgressIndicator animates forever, so pumpAndSettle never
    // returns while loading.
    if (loading) {
      await tester.pump();
    } else {
      await tester.pumpAndSettle();
    }
  }

  group('G7 · responsive — SC 1.4.10 reflow and SC 1.4.4 text scaling', () {
    for (final Brightness b in Brightness.values) {
      testWidgets(
        'the report survives every band at 100/130/200% text in ${b.name}',
        (WidgetTester t) async {
          final G7Report r = G7Report();
          await g7Reflow(
            t,
            r,
            label: 'report/${b.name}',
            pump: (double w, double s) =>
                pump(t, width: w, brightness: b, textScale: s),
          );
          expect(r.passed, isTrue, reason: r.toString());
        },
      );

      testWidgets('the unavailable state survives them too in ${b.name}', (
        WidgetTester t,
      ) async {
        final G7Report r = G7Report();
        await g7Reflow(
          t,
          r,
          label: 'unavailable/${b.name}',
          pump: (double w, double s) => pump(
            t,
            width: w,
            brightness: b,
            textScale: s,
            error: true,
            data: null,
          ),
        );
        expect(r.passed, isTrue, reason: r.toString());
      });
    }
  });

  group('G7 · accessibility — SC 1.4.3 contrast, as actually painted', () {
    for (final Brightness b in Brightness.values) {
      for (final double width in <double>[390, 834, 1280]) {
        testWidgets('every rendered string clears its threshold at '
            '${width.toInt()}px in ${b.name}', (WidgetTester t) async {
          final AnvColors c = b == Brightness.light
              ? AnvColors.light
              : AnvColors.dark;
          final G7Report r = G7Report();
          await pump(t, width: width, brightness: b);
          g7Contrast(
            t,
            r,
            label: 'report/${b.name}/$width',
            canvas: c.bgCanvas,
          );
          await pump(t, width: width, brightness: b, error: true, data: null);
          g7Contrast(
            t,
            r,
            label: 'unavailable/${b.name}/$width',
            canvas: c.bgCanvas,
          );
          expect(r.passed, isTrue, reason: r.toString());
          expect(
            r.checks,
            greaterThan(8),
            reason: 'the walker found almost nothing — it is not looking',
          );
        });
      }
    }
  });

  group('G7 · the contract, not a lookalike', () {
    for (final Brightness b in Brightness.values) {
      testWidgets('every colour painted is a contract token in ${b.name}', (
        WidgetTester t,
      ) async {
        final AnvColors c = b == Brightness.light
            ? AnvColors.light
            : AnvColors.dark;
        final G7Report r = G7Report();
        await pump(t, width: 1280, brightness: b);
        g7ContractColoursOnly(t, r, label: 'report/${b.name}', colors: c);
        await pump(t, width: 390, brightness: b);
        g7ContractColoursOnly(t, r, label: 'cards/${b.name}', colors: c);
        await pump(t, width: 1280, brightness: b, error: true, data: null);
        g7ContractColoursOnly(t, r, label: 'unavailable/${b.name}', colors: c);
        expect(r.passed, isTrue, reason: r.toString());
      });
    }
  });

  group('G7 · security — this page is served to strangers', () {
    testWidgets('offers no way to sign in', (WidgetTester t) async {
      // A sign-in affordance on a link someone forwarded you is phishing-shaped,
      // and there is no account behind this URL to sign in to (D-025).
      for (final bool broken in <bool>[false, true]) {
        await pump(
          t,
          width: 1280,
          brightness: Brightness.light,
          error: broken,
          data: broken ? null : payload,
        );
        final String copy = t
            .widgetList<Text>(find.byType(Text))
            .map((Text w) => w.data ?? '')
            .join(' ')
            .toLowerCase();
        for (final String word in <String>[
          'sign in',
          'log in',
          'login',
          'password',
          'continue with',
        ]) {
          expect(
            copy.contains(word),
            isFalse,
            reason: 'broken=$broken: the public embed offers "$word"',
          );
        }
        expect(find.byType(TextField), findsNothing);
        expect(find.byType(TextFormField), findsNothing);
      }
    });

    testWidgets('renders nothing beyond the payload — no token, no PII', (
      WidgetTester t,
    ) async {
      await pump(t, width: 1280, brightness: Brightness.light);
      final Set<String> allowed = <String>{
        payload.title,
        payload.subtitle,
        ...payload.headers,
        for (final List<String> r in payload.rows) ...r,
        ...payload.footer!,
        'Powered by ${payload.poweredBy}',
      };
      for (final Text w in t.widgetList<Text>(find.byType(Text))) {
        final String s = (w.data ?? '').trim();
        if (s.isEmpty) continue;
        final bool known =
            allowed.contains(s) ||
            allowed.any((String a) => a.contains(s) || s.contains(a));
        expect(
          known,
          isTrue,
          reason: 'the embed renders "$s", which the payload never sent',
        );
      }
    });
  });

  group('G7 · functional parity with what it replaced', () {
    testWidgets('the loading state still exists', (WidgetTester t) async {
      await pump(t, width: 1280, brightness: Brightness.light, loading: true);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
    });

    testWidgets('a payload with no footer renders without one', (
      WidgetTester t,
    ) async {
      // funnelTable() omits the footer when lost == 0, so this is a real case.
      const EmbedPayload noFooter = EmbedPayload(
        reportKey: 'funnel',
        title: 'Funnel report',
        subtitle: 'no leakage',
        headers: <String>['Stage', 'Reached'],
        rows: <List<String>>[
          <String>['Leads', '10'],
        ],
        poweredBy: 'Anvatrix',
      );
      await pump(t, width: 1280, brightness: Brightness.light, data: noFooter);
      expect(t.takeException(), isNull);
      expect(find.text('Lost (leakage)'), findsNothing);
      expect(find.text('Leads'), findsOneWidget);
    });

    testWidgets('an empty row set does not crash the table', (
      WidgetTester t,
    ) async {
      const EmbedPayload empty = EmbedPayload(
        reportKey: 'funnel',
        title: 'Funnel report',
        subtitle: '',
        headers: <String>['Stage', 'Reached'],
        rows: <List<String>>[],
        poweredBy: 'Anvatrix',
      );
      await pump(t, width: 1280, brightness: Brightness.light, data: empty);
      expect(t.takeException(), isNull);
      expect(find.text('Stage'), findsOneWidget);
    });
  });
}
