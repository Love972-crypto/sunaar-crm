import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/widgets/app_inline_notice.dart';

// The Dart side of the approved Figma component `Inline notice`
// (Tone = Info | Success | Warning | Danger). D-305 found it declared in
// tools/state-homes.json as the home of FOUR states — partial, partial-page,
// partial-data and stale (Tone=Info) — with no implementation anywhere in
// app/lib or packages/anvatrix_ds, which is why ~30 approved banner strings
// could not be shipped at all.
//
// A notice is NOT an async state block: the data IS on screen and the notice
// qualifies it, so it must render ALONGSIDE content rather than replacing it.
// These tests lock that anatomy — indicator + title + optional message +
// optional single action — across both themes and the mobile band.

Widget _wrap(Widget child, {bool dark = false, double width = 800}) =>
    MaterialApp(
      theme: dark ? buildDarkTheme() : buildAppTheme(),
      home: Scaffold(
        body: Center(
          child: SizedBox(width: width, child: child),
        ),
      ),
    );

void _size(WidgetTester tester, double w, double h) {
  tester.view.physicalSize = Size(w, h);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('renders title, message and a single action', (tester) async {
    var tapped = 0;
    await tester.pumpWidget(
      _wrap(
        AppInlineNotice(
          title: 'Showing 41 of 63 people',
          message:
              'Two branches did not respond. The numbers below exclude them.',
          actionLabel: 'Retry those branches',
          onAction: () => tapped++,
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Showing 41 of 63 people'), findsOneWidget);
    expect(
      find.text(
        'Two branches did not respond. The numbers below exclude them.',
      ),
      findsOneWidget,
    );
    expect(find.text('Retry those branches'), findsOneWidget);

    await tester.tap(find.text('Retry those branches'));
    expect(tapped, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'title-only notices are valid — message and action are optional',
    (tester) async {
      await tester.pumpWidget(
        _wrap(
          const AppInlineNotice(
            title: 'Overtime here is recorded, not approved.',
          ),
        ),
      );
      await tester.pump();

      expect(
        find.text('Overtime here is recorded, not approved.'),
        findsOneWidget,
      );
      expect(find.byType(InkWell), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'every tone carries a distinct icon — meaning is never colour alone',
    (tester) async {
      final seen = <IconData>{};
      for (final tone in AppInlineNoticeTone.values) {
        await tester.pumpWidget(
          _wrap(AppInlineNotice(title: 'Tone ${tone.name}', tone: tone)),
        );
        await tester.pump();
        final icon = tester.widget<Icon>(find.byType(Icon).first);
        expect(
          icon.icon,
          isNotNull,
          reason: '${tone.name} must draw an indicator',
        );
        seen.add(icon.icon!);
      }
      // Four tones, four glyphs — a colour-blind reader can still tell them apart.
      expect(seen.length, AppInlineNoticeTone.values.length);
    },
  );

  testWidgets('renders in dark mode without exception', (tester) async {
    await tester.pumpWidget(
      _wrap(
        const AppInlineNotice(
          title: 'Finalizing can be undone. Marking a run paid cannot.',
          message:
              'A finalized run can be reopened while it is still being checked.',
          tone: AppInlineNoticeTone.warning,
        ),
        dark: true,
      ),
    );
    await tester.pump();

    expect(
      find.text('Finalizing can be undone. Marking a run paid cannot.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('wraps rather than overflows at the mobile band', (tester) async {
    _size(tester, 390, 900);
    await tester.pumpWidget(
      _wrap(
        const AppInlineNotice(
          title: 'This will use 1 of your 2 remaining requests this month',
          message:
              'Counts every request this month — including rejected ones. Check with '
              'your admin before re-filing.',
          tone: AppInlineNoticeTone.warning,
          dense: true,
        ),
        width: 358,
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
  });
}
