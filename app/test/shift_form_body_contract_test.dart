import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/shift_form_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/shift_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';

import 'support/rendered_gutter.dart';

// NOTE: file-level rationale, deliberately written with `//` and not `///`.
// A `///` block binds to the next declaration, so this explanation of the
// contract would silently become the dartdoc of `_DummyClient` below.
//
// New shift (`/app/shifts/new`) on the shared W4/W5 workforce body contract
// (`D-401`). The screen draws ONE section inside its `body` node, so it has a
// single keyed page-level block — the Correction request shape — and the block
// carries `context.workforceHeaderPadding`:
//
//   320 / 390 / 599            -> fromLTRB(16, 16, 16, 12)
//   600 .. 1280                -> fromLTRB(28, 24, 28, 16)
//
// The padding edge that moves is 599 -> 600. **700 and 1000 are the decisive
// pair.** The old inset was `EdgeInsets.all(context.isCompact ? 16 : 24)` — a
// two-way switch on `Responsive`, whose single edge is 900 — so a 700px window
// took a phone's 16 and a 1000px window a desktop's 24, where the contract
// asks 28 at both. Those two widths are why this file sweeps ten widths
// instead of one phone and one desktop. 1023/1024 is not a padding edge here
// (tablet and desktop pad the same) but is kept as a layout-mode edge.
//
// Figma: Workforce policy > New shift — Desktop `533:4517` / DARK `533:4731`.
// THIS SCREEN HAS NO TABLET AND NO MOBILE FRAME. The tablet row takes the
// desktop numbers because the contract's tablet and desktop values are equal
// across this wave; the mobile row (16 across, 16 down, gap 12) is the HOUSE
// CONVENTION every adopted screen uses at that band, not a frame measurement.
// It is asserted anyway rather than dropped — the route renders on a phone
// inside the nav shell, so that band has to resolve to something and that
// something has to be pinned.
//
// WHAT THE PROPERTY ASSERTION ALONE CANNOT SEE. Reading the keyed `Padding`'s
// own `.padding` proves the contract getter was called; it does not prove the
// page renders at that inset, because an ANCESTOR can add a second gutter no
// such assertion sees. `expectReachesRightEdge` is the right helper here (not
// `expectNoAncestorGutter`): the keyed block spans the full content width and
// the 560px cap lives INSIDE it, and the nav rail only ever shifts the LEFT
// edge, so the block's right edge landing on the window's right edge is a
// clean proof that nothing above it is spending horizontal space.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeShiftApi extends ShiftApi {
  _FakeShiftApi() : super(_DummyClient());
}

AppState _adminState() {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'me',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  return state;
}

Widget _host() {
  final state = _adminState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<ShiftApi>.value(value: _FakeShiftApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildAppTheme(),
      darkTheme: buildDarkTheme(),
      home: const ShiftFormPage(),
    ),
  );
}

// The contract's two answers. 599 takes the phone's, 600 the wide band's.
const _cases = <({double width, EdgeInsets gutter})>[
  (width: 320, gutter: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 390, gutter: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 599, gutter: EdgeInsets.fromLTRB(16, 16, 16, 12)),
  (width: 600, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 700, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 834, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1000, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1023, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1024, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
  (width: 1280, gutter: EdgeInsets.fromLTRB(28, 24, 28, 16)),
];

Future<void> _pumpAt(WidgetTester tester, double width) async {
  // `tester.view.physicalSize` + devicePixelRatio 1.0, with BOTH tear-down
  // resets — never `setSurfaceSize`, which leaves the view lying about its own
  // size to the next test in the file.
  tester.view.physicalSize = Size(width, 1600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(_host());

  // Timed pumps in a loop — never pumpAndSettle; the shell's entrance
  // transitions and the rail's AnimatedContainer leave pending timers.
  //
  // Non-vacuity, decided INSIDE the loop. This form has no fetch, so there is
  // no spinner to out-wait — but a page that never built throws nothing and
  // carries no keyed block, and the assertions below would then be measuring
  // an empty screen. 'Weekly offs' and 'Fine preview' are drawn by the form
  // body alone: the shell's context bar says 'Add shift' and the nav rail says
  // 'Shifts', so neither chrome can produce either string.
  var built = false;
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
    if (find.text('Weekly offs').evaluate().isNotEmpty &&
        find.text('Fine preview').evaluate().isNotEmpty) {
      built = true;
    }
  }
  expect(
    built,
    isTrue,
    reason: 'the New shift form body never rendered at ${width.toInt()}px',
  );
  expect(
    find.widgetWithText(AppButton, 'Create shift'),
    findsOneWidget,
    reason: 'the submit action is missing at ${width.toInt()}px',
  );
}

void main() {
  group('ShiftFormPage adopts the W4/W5 workforce body contract', () {
    for (final c in _cases) {
      final w = c.width;

      testWidgets('page gutter @ ${w.toInt()}px is ${c.gutter}', (
        tester,
      ) async {
        await _pumpAt(tester, w);

        // The rendered proof FIRST: if an ancestor were adding a gutter, the
        // property assertion under it would be a true statement about a number
        // the user never sees.
        expectReachesRightEdge(tester, shiftFormGutterKey, w);

        expect(
          tester.widget<Padding>(find.byKey(shiftFormGutterKey)).padding,
          c.gutter,
          reason: 'page gutter wrong @ ${w.toInt()}px',
        );

        // The scroll view must spend NOTHING of its own. An inset here would
        // stack on top of the contract's, and the assertion above would stay
        // green while the page rendered double the gutter. (It would also move
        // the block off the window's right edge, so the two nets overlap
        // deliberately.)
        expect(
          tester
              .widget<SingleChildScrollView>(find.byKey(shiftFormScrollKey))
              .padding,
          isNull,
          reason: 'the scroll view grew an inset @ ${w.toInt()}px',
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'ShiftFormPage overflowed @ ${w.toInt()}px',
        );
      });

      testWidgets('the 560 form column stays capped and centred @ '
          '${w.toInt()}px', (tester) async {
        await _pumpAt(tester, w);

        final Rect block = tester.getRect(find.byKey(shiftFormGutterKey));
        final Rect content = tester.getRect(find.byKey(shiftFormContentKey));
        final double g = c.gutter.left;
        final double inner = block.width - g * 2;

        // The conversion moved the inset OUTSIDE a full-width block, and a
        // `ConstrainedBox` under tight constraints is ignored — so the Center
        // that re-centres the 560 column is load-bearing, not decoration.
        // Without it this column measures `inner` (1152px at 1280) instead of
        // 560 and the page title row would stretch edge to edge.
        expect(
          content.width,
          math.min(560.0, inner),
          reason:
              'the form column is ${content.width}px wide inside a '
              '${block.width}px block @ ${w.toInt()}px',
        );
        expect(
          content.center.dx,
          block.center.dx,
          reason:
              'the form column is not centred in its block '
              '@ ${w.toInt()}px',
        );

        // Below the cap the column touches the contract's gutter on BOTH
        // sides, so the declared inset and the rendered one are the same
        // number at the widths where that can be measured directly.
        if (inner <= 560.0) {
          expect(
            content.left - block.left,
            g,
            reason: 'rendered left gutter @ ${w.toInt()}px',
          );
          expect(
            block.right - content.right,
            g,
            reason: 'rendered right gutter @ ${w.toInt()}px',
          );
        }

        // NOTHING MAY SIT ABOVE THE BLOCK INSIDE THE SCROLL VIEW. The block's
        // own top pad IS the body's top pad; a spacer added above it would
        // double that and no padding assertion in this file would see it.
        final Rect scroll = tester.getRect(find.byKey(shiftFormScrollKey));
        expect(
          block.top,
          scroll.top,
          reason:
              'the gutter block starts ${block.top - scroll.top}px below the '
              'scroll view @ ${w.toInt()}px',
        );
        expect(
          block.left,
          scroll.left,
          reason:
              'the gutter block is inset from the scroll view '
              '@ ${w.toInt()}px',
        );

        expect(
          tester.takeException(),
          isNull,
          reason: 'ShiftFormPage overflowed @ ${w.toInt()}px',
        );
      });
    }
  });
}
