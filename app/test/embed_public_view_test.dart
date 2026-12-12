import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/services/embed_api.dart';
import 'package:anvatrix_crm/widgets/embed_public_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// `/embed/:token` is the FIRST screen built from the design contract (D-027).
/// These tests exist because "adopted" has to mean something checkable: the
/// screen must take its colours from the contract, must change layout at the
/// CONTRACT band boundary rather than a legacy one, and must render in dark
/// mode — which the version this replaced could not do at all.
void main() {
  const EmbedPayload payload = EmbedPayload(
    reportKey: 'funnel',
    title: 'Funnel report',
    subtitle: '2026-05-31 to 2026-08-28  ·  1,248 leads · 184 won',
    headers: <String>['Stage', 'Reached', '% of entry', 'Step conversion'],
    rows: <List<String>>[
      <String>['Leads', '1,248', '100%', '—'],
      <String>['Opportunity', '512', '41%', '41%'],
    ],
    footer: <String>['Lost (leakage)', '311', '—', '—'],
    poweredBy: 'Anvatrix',
  );

  Future<void> pump(
    WidgetTester tester, {
    required double width,
    Brightness brightness = Brightness.light,
    bool loading = false,
    bool error = false,
    EmbedPayload? data = payload,
  }) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: brightness == Brightness.light
            ? buildLightTheme()
            : buildDarkTheme(),
        home: AnvTheme(
          child: Builder(
            builder: (BuildContext c) => Scaffold(
              backgroundColor: c.anv.colors.bgCanvas,
              body: EmbedPublicView(loading: loading, error: error, data: data),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('the report', () {
    testWidgets('renders every cell the payload carries', (
      WidgetTester t,
    ) async {
      await pump(t, width: 1280);
      for (final String cell in <String>[
        'Funnel report',
        'Stage',
        'Step conversion',
        'Leads',
        '1,248',
        'Opportunity',
        '41%',
        'Lost (leakage)',
        '311',
        'Powered by Anvatrix',
      ]) {
        expect(find.text(cell), findsWidgets, reason: '"$cell" is missing');
      }
    });

    testWidgets(
      'switches to cards at the CONTRACT boundary, not a legacy one',
      (WidgetTester t) async {
        // 600 is where the contract's tablet band starts. The app's own legacy
        // thresholds are 480 and 900, so a screen that switched at either would
        // be transforming at a width no frame was drawn at (Q-010).
        await pump(t, width: 600);
        expect(
          find.text('% of entry'),
          findsOneWidget,
          reason: 'at 600 this is the tablet band and the table shows',
        );

        await pump(t, width: 599);
        expect(
          find.text('% of entry'),
          findsNothing,
          reason: 'at 599 this is mobile: the table becomes cards',
        );
        // The card repeats the column name, because a bare "41%" in a list of
        // cards has lost the header that named it.
        expect(find.textContaining('% of entry 100%'), findsOneWidget);
      },
    );

    testWidgets(
      'a fractional width just under the desktop edge is NOT mobile',
      (WidgetTester t) async {
        // Guards the bug the D-026 audit found: an inclusive integer band edge
        // left 1023.5 in no band, and the resolver fell back to the narrowest.
        await pump(t, width: 1023.5);
        expect(
          find.text('% of entry'),
          findsOneWidget,
          reason: '1023.5 is tablet, and tablet draws the table',
        );
      },
    );
  });

  group('the unavailable state', () {
    testWidgets('says what happened and what to do', (WidgetTester t) async {
      await pump(t, width: 1280, error: true, data: null);
      expect(find.text("This link isn't available"), findsOneWidget);
      expect(find.textContaining('Ask them for a new link'), findsOneWidget);
    });

    testWidgets('does NOT claim to know whether it expired or was revoked', (
      WidgetTester t,
    ) async {
      // The API returns an indistinguishable 404 on purpose (D-025). A screen
      // that names one of them is asserting something it cannot know, and
      // making it knowable would weaken the endpoint.
      await pump(t, width: 1280, error: true, data: null);
      final String copy = t
          .widgetList<Text>(find.byType(Text))
          .map((Text w) => w.data ?? '')
          .join(' ');
      expect(copy.contains('or it may have expired'), isTrue);
      expect(RegExp(r'\bhas expired\b').hasMatch(copy), isFalse);
      expect(RegExp(r'\bwas revoked\b').hasMatch(copy), isFalse);
    });
  });

  group('the contract, not the legacy theme', () {
    testWidgets('the card surface is the token, in BOTH modes', (
      WidgetTester t,
    ) async {
      for (final Brightness b in Brightness.values) {
        await pump(t, width: 1280, brightness: b);
        final AnvColors expected = b == Brightness.light
            ? AnvColors.light
            : AnvColors.dark;
        final Iterable<Container> boxes = t.widgetList<Container>(
          find.byType(Container),
        );
        final bool painted = boxes.any((Container c) {
          final Decoration? d = c.decoration;
          return d is BoxDecoration && d.color == expected.bgSurface;
        });
        expect(
          painted,
          isTrue,
          reason: '$b: no container painted with the contract bgSurface',
        );
      }
    });

    testWidgets('dark mode renders at all — the old version forced white', (
      WidgetTester t,
    ) async {
      await pump(t, width: 1280, brightness: Brightness.dark);
      final Scaffold s = t.widget<Scaffold>(find.byType(Scaffold));
      expect(s.backgroundColor, AnvColors.dark.bgCanvas);
      expect(s.backgroundColor, isNot(const Color(0xFFFFFFFF)));
    });
  });
}
