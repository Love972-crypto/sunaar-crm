import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/consent_import_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/import_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

// NOTE: this rationale is deliberately `//` and not `///`. A `///` block binds
// to the next declaration, so an explanation of the contract would silently
// become the dartdoc of `_DummyClient` below.
//
// `D-401` — ConsentImportPage (`/app/import/consent`) adopts the shared
// workforce body: 28 across and 24 down on BOTH wide bands, 16 / 16 on a phone,
// with the block's bottom carrying the body's section gap (16 / 12).
//
// Frames: Consent import Desktop `97:386` / DARK `103:2252`, Tablet `101:1191`,
// Mobile `102:1828` / DARK `103:3284`, plus FILE PICKED `594:18276`. In `97:386`
// the `Content` frame `97:445` opens every child at x 28 and the first at y 24.
//
// The widths below are not decorative. This page did NOT band its gutter at
// all — it spent a flat 16 on all four sides at every width, from a scroll
// view's own `padding`. So the failure here is not the usual 900-vs-600/1024
// boundary slip: it is a single number that happens to be right on a phone and
// wrong on both wide bands. Every one of the ten widths catches that.
//
// The second regression this group has to catch is a "fix" banded on
// `Responsive` (`isCompact` / `useMobileNav`, boundary 900) instead of on
// `anvBandFor`. That one was run deliberately, and the result is worth writing
// down because it is NOT what the wave brief predicts: it fails at 600, 700 and
// 834 and PASSES at 1000. The workforce contract gives tablet and desktop the
// SAME numbers (28 / 24), so a 900 boundary can only go wrong on the 600–900
// slice of the tablet band — 1000 lands on the desktop side of both bandings
// and agrees by coincidence. **700 is therefore the decisive width here, and
// 1000 is not**; 1000 stays in the list as the guard for the day tablet and
// desktop stop agreeing, and 1023/1024 stay as the contract's own edge.
//
// This file is page-dedicated ON PURPOSE: six agents are editing this wave at
// once, and the screen has no other test file to merge into.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

Widget _host() {
  final state = AppState();
  final client = _DummyClient();
  final notifApi = NotificationApi(client);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<ImportApi>.value(value: ImportApi(client)),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const ConsentImportPage()),
  );
}

void main() {
  group('D-401 Consent import pads the workforce body, not a flat 16', () {
    for (final band in const <({double width, EdgeInsets expected})>[
      (width: 320, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 390, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 599, expected: EdgeInsets.fromLTRB(16, 16, 16, 12)),
      (width: 600, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 700, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 834, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1000, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1023, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1024, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
      (width: 1280, expected: EdgeInsets.fromLTRB(28, 24, 28, 16)),
    ]) {
      final double width = band.width;
      final EdgeInsets expected = band.expected;

      testWidgets('page block pads $expected at ${width.toInt()}w', (
        tester,
      ) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host());
        // The shell runs an entrance animation and posts a frame callback of
        // its own; the page's busy state swaps the whole body for
        // BrandLoadingView, which animates forever, so pumpAndSettle is not
        // safe here. Pump a fixed number of short frames instead.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity: while `_busy` the body is a BrandLoadingView and carries
        // NO keyed Padding at all, which would make every geometry expectation
        // below silently vacuous. Prove the LOADED pick state is on stage at
        // THIS width first. Both of these live INSIDE the keyed block and
        // neither can exist on a spinner: the section title is the card's
        // header, and the primary action only renders in the pick state.
        expect(
          find.descendant(
            of: find.byKey(consentImportHeaderKey),
            matching: find.text('Bulk consent import'),
          ),
          findsOneWidget,
          reason: 'the keyed page block is not on stage at ${width.toInt()}w',
        );
        expect(
          find.descendant(
            of: find.byKey(consentImportHeaderKey),
            matching: find.text('Choose CSV'),
          ),
          findsOneWidget,
          reason: 'the pick action did not render at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(consentImportHeaderKey)).padding,
          expected,
          reason:
              'the page gutter must be banded at ${width.toInt()}w. The flat '
              'scroll-view inset this replaced was one number for every width, '
              'so it read correct on a phone and wrong on both wide bands; a '
              'fix banded on Responsive instead turns over at 900, which shows '
              'up at 600/700/834 first.',
        );

        // Rule: a takeException at a new width is a finding, not an obstacle.
        // The narrow bands squeeze the section's action row and the picked-file
        // chip, so this is the only thing standing between a phone and an
        // overflow stripe.
        expect(tester.takeException(), isNull);
      });
    }
  });
}
