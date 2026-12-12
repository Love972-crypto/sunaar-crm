import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/import_wizard_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/import_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/step_indicator.dart';

import 'support/rendered_gutter.dart';

// `/app/import` (ImportWizardPage) — the shared workforce body contract
// (`D-401`).
//
// Figma: Imports > Import leads — Desktop `533:5935` / DARK `533:6155`.
//
// THIS SCREEN HAS NO TABLET AND NO MOBILE FRAME: a desktop frame and its dark
// twin, nothing else. The tablet band takes the desktop number because the
// contract's tablet and desktop values are equal right across this wave
// (28 / 24 / gap 16), and the mobile row — 16 across, 16 down, gap 12 — is the
// HOUSE CONVENTION every adopted screen uses at that band, NOT a frame
// measurement. It is asserted anyway rather than dropped: the route renders on
// a phone inside the nav shell, so the phone band has to resolve to something
// and that something has to be pinned.
//
// The page gutter is banded by `anvBandFor`, whose edges are 600 and 1024, NOT
// by `Responsive`, whose edge is 900. The padding edge that MOVES is 599 -> 600.
// **700 and 1000 are the decisive pair**: the old inset was a flat 24 on every
// side at every width — unbanded — so a 700px window and a 1000px window got
// the same number, and the contract asks 28 at both while a phone asks 16.
//
// WHY `expectNoAncestorGutter` AND NOT `expectReachesRightEdge`: this wizard
// lives inside a deliberate 720px max-width cap (`importWizardCapKey`) and is
// centred in whatever the shell leaves it, so the keyed block is NOT expected to
// touch the window's right edge — `expectReachesRightEdge` is designed to fail
// exactly this shape. The cap is therefore the reference: if the body block's
// left (and right) coincide with the cap's, nothing between the cap and the
// block is contributing a second inset, and the `.padding` assertion beside it
// becomes the whole truth about what the user sees.
//
// A dedicated file on purpose: `test/import_wizard_render_test.dart` is this
// page's behaviour smoke and `test/import_wizard_golden_test.dart` its visual
// regression; both may be edited by other agents.

Widget _wrap() {
  final appState = AppState();
  final api = ApiClient(appState);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: appState),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(NotificationApi(api), appState),
      ),
      Provider<ApiClient>.value(value: api),
      Provider<ImportApi>(create: (ctx) => ImportApi(ctx.read<ApiClient>())),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      home: const ImportWizardPage(),
    ),
  );
}

void main() {
  // Tablet and desktop are deliberately IDENTICAL here (28 / 24 / 28 / 16); the
  // edge that moves is 599 -> 600.
  const expectedBodyPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 16, 16, 12)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  ];

  // The footer action band: the page gutter on both sides so its buttons line up
  // with the card above them, and its OWN vertical rhythm (12 / 16), which is
  // toolbar spacing and not part of the body contract.
  const expectedBarPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 12, 16, 16)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 12, 16, 16)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 12, 16, 16)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 12, 28, 16)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 12, 28, 16)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 12, 28, 16)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 12, 28, 16)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 12, 28, 16)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 12, 28, 16)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 12, 28, 16)),
  ];

  // One pump per width. Each width is its own test so a regression names every
  // width it breaks, not just the first one a loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Timed pumps — never pumpAndSettle; the shell's entrance transitions and
    // the step-dot AnimatedContainers leave pending timers.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity, asserted from copy the page's LOADING branches cannot
    // produce: while a step is fetching, the card holds a `BrandLoadingView`
    // ("Reading your file…" / "Checking your file…") and neither of these two
    // strings exists anywhere in it. Both live inside the keyed body block, so
    // they also prove the block being measured actually has content in it and
    // is not a collapsed zero-size box. The shell title is deliberately NOT
    // used — the nav rail carries the same words.
    expect(
      find.text('Choose a file to import'),
      findsOneWidget,
      reason: 'dropzone heading missing at ${width}px — page body not built',
    );
    expect(
      find.text('CSV, XLSX, XLS · up to 25 MB'),
      findsOneWidget,
      reason: 'dropzone hint missing at ${width}px — page body not built',
    );
    expect(
      find.byKey(importWizardBodyKey),
      findsOneWidget,
      reason: 'body block missing at ${width}px',
    );
    expect(
      find.byKey(importWizardCapKey),
      findsOneWidget,
      reason: 'max-width cap missing at ${width}px — the gutter reference',
    );
    expect(
      find.byKey(importWizardBottomBarKey),
      findsOneWidget,
      reason: 'footer action band missing at ${width}px',
    );
  }

  group('ImportWizardPage — workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // RENDERED, not merely declared. Reading `.padding` below proves only
        // that the getter was called; this pair proves no ancestor between the
        // 720px cap and the keyed block adds a second inset on either side.
        expectNoAncestorGutter(tester, importWizardBodyKey, importWizardCapKey);
        expect(
          tester.getRect(find.byKey(importWizardBodyKey)).right,
          tester.getRect(find.byKey(importWizardCapKey)).right,
          reason:
              'the body block ends short of the wizard column at '
              '${entry.width}px, so an ancestor is insetting its right side',
        );

        expect(
          tester.widget<Padding>(find.byKey(importWizardBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('ImportWizardPage — the footer band shares that gutter', () {
    for (final entry in expectedBarPadding) {
      testWidgets('action-bar inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expectNoAncestorGutter(
          tester,
          importWizardBottomBarKey,
          importWizardCapKey,
        );
        expect(
          tester.getRect(find.byKey(importWizardBottomBarKey)).right,
          tester.getRect(find.byKey(importWizardCapKey)).right,
          reason:
              'the footer band must span the full wizard column at '
              '${entry.width}px — its top border is the page footer rule',
        );

        expect(
          tester
              .widget<Container>(find.byKey(importWizardBottomBarKey))
              .padding,
          entry.padding,
          reason: 'action-bar padding at ${entry.width}px',
        );

        // The whole point of touching the band at all: its buttons must start
        // on the same x as the card above them.
        final body = tester
            .widget<Padding>(find.byKey(importWizardBodyKey))
            .padding
            .resolve(TextDirection.ltr);
        final bar = tester
            .widget<Container>(find.byKey(importWizardBottomBarKey))
            .padding!
            .resolve(TextDirection.ltr);
        expect(bar.left, body.left, reason: 'left gutter at ${entry.width}px');
        expect(
          bar.right,
          body.right,
          reason: 'right gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // Values the conversion made load-bearing that sit OUTSIDE the two padding
  // assertions above, pinned here rather than left to drift:
  //
  //  * the scroll view used to spend the gutter itself (24 across, 8 above, 24
  //    below). It now spends nothing — the keyed block owns every inset — so a
  //    stray pad here would stack on top of the contract's and neither
  //    `.padding` assertion above would see it.
  //  * nothing may sit between the step rail and the body block. The body's top
  //    pad IS the gap under the stepper now; a spacer put back beside it would
  //    double that gap while every padding assertion above stayed green,
  //    because `.padding` says nothing about what is ABOVE the block.
  group('ImportWizardPage — the scroll view spends nothing of its own', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('scroll padding at ${entry.width}px is zero', (tester) async {
        await pumpAt(tester, entry.width);

        expect(
          tester
              .widget<SingleChildScrollView>(find.byKey(importWizardScrollKey))
              .padding,
          EdgeInsets.zero,
          reason:
              'the scroll view must spend nothing at ${entry.width}px — the '
              'keyed body block owns the page gutter',
        );

        expect(
          tester.getRect(find.byKey(importWizardBodyKey)).top,
          tester.getRect(find.byType(StepIndicator)).bottom,
          reason:
              'the body block must start exactly where the step rail ends at '
              '${entry.width}px; a spacer between them would sit on top of the '
              "block's own top pad",
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  // The 720px cap is the reference every assertion above measures against, so
  // pin that it is still a cap and still 720. At 1280 the shell leaves the page
  // 1208px (1280 minus the 72px collapsed rail), so a bound cap is unambiguous.
  testWidgets('the wizard column is still capped at 720px @ 1280', (
    tester,
  ) async {
    await pumpAt(tester, 1280);

    expect(
      tester.getRect(find.byKey(importWizardCapKey)).width,
      720,
      reason:
          'the wizard is centred in a 720px column; the gutter reference '
          'assertions are measured against it',
    );
    expect(
      tester.getRect(find.byKey(importWizardBodyKey)).width,
      720,
      reason: 'the body block fills that column',
    );

    expect(tester.takeException(), isNull);
  });
}
