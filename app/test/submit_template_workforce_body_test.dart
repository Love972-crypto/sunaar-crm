import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/submit_template_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/whatsapp_connect_api.dart';
import 'package:anvatrix_crm/services/whatsapp_template_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/form_section.dart';
import 'package:anvatrix_crm/widgets/page_header.dart';

import 'support/rendered_gutter.dart';

// `/app/settings/whatsapp-templates/new` — the shared W4/W5 body contract
// (`D-401`). Figma Message templates > Submit a template, Desktop `533:5445` /
// DARK `533:5690`.
//
// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
// `Responsive` (edge 900). The composer's scroll view used to spend ONE
// unbanded scale token on the left, the top and the right at every width, so a
// 390px phone got 24 where the house convention is 16 and a 1280px desktop got
// 24 where the frame asks for 28.
//
// 700 and 1000 are the decisive pair, and they catch DIFFERENT wrong edges.
// Measured by breaking this file, not assumed:
//   * a two-way split on `Responsive`'s 900 edge (`isCompact ? 16 : 28`) reds
//     600, 700 and 834 and leaves 1000 GREEN. On this screen the contract's
//     tablet and desktop gutters are BOTH 28, so nothing banded on 900 can be
//     wrong above 900 — 700 is the width that catches it.
//   * a two-way split on the 1024 data-table edge (`useDataTable ? 28 : 16`)
//     reds 600, 700, 834, 1000 and 1023. 1000 is the width that catches that
//     one, so it is not decoration.
//   * the flat inset the page actually shipped reds all ten.
//
// This screen has a desktop frame and a dark twin and NO tablet or mobile
// frame. The 600-1023 row takes the contract's tablet number (28, identical to
// the desktop one); the 320-599 row is the house convention every other adopted
// body uses, not a frame measurement. It is asserted anyway — dropping the
// mobile widths would leave the only band the page is most used at unpinned.
//
// Why `expectReachesRightEdge` and not `expectNoAncestorGutter`: both keyed
// blocks are the OUTERMOST children of the scroll view and span the whole
// window. The composer's 720/392 max-width caps live INSIDE the body block, so
// the block itself must still touch the window's right edge. If it does not, an
// ancestor (the scroll view's own inset, or the shell) is adding a second
// gutter that the `.padding` assertions beside it cannot see.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const _readyConnection = WaConnection(
  connected: true,
  phoneNumberId: 'phone-1',
  wabaId: 'waba-1',
  accessTokenSet: true,
  webhookConfigured: true,
  webhookVerifyTokenSet: true,
  appSecretSet: true,
  webhookUrl: 'https://example.test/webhook',
  notMigrated: false,
  embeddedSignupConfigured: true,
  embeddedSignupAppId: 'app-1',
  embeddedSignupConfigId: 'config-1',
  graphApiVersion: 'v26.0',
);

class _FakeConnectApi extends WhatsAppConnectApi {
  _FakeConnectApi() : super(_DummyClient());

  @override
  Future<WaConnection> get() async => _readyConnection;
}

Widget _wrap() {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<WhatsAppTemplateApi>.value(
        value: WhatsAppTemplateApi(_DummyClient()),
      ),
      Provider<WhatsAppConnectApi>.value(value: _FakeConnectApi()),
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
      home: const SubmitTemplatePage(),
    ),
  );
}

void main() {
  // Tablet and desktop are deliberately IDENTICAL here (28/24/28/16); the band
  // edge that moves is 599 -> 600.
  const expectedHeaderPadding = <({double width, EdgeInsets padding})>[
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

  // gutterX per band, padY at the bottom — the header above already spent the
  // body's top pad, so this block opens at 0.
  const expectedBodyPadding = <({double width, EdgeInsets padding})>[
    (width: 320, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 390, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 599, padding: EdgeInsets.fromLTRB(16, 0, 16, 16)),
    (width: 600, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 700, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 834, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1000, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1023, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1024, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
    (width: 1280, padding: EdgeInsets.fromLTRB(28, 0, 28, 24)),
  ];

  // One pump per width, with the loaded-page assertions every band shares. Each
  // width is its OWN test so a regression names every width it breaks, not just
  // the first one the loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 2000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Timed pumps — never pumpAndSettle; BrandLoadingView carries a repeating
    // animation that would never settle.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity. The readiness preflight owns the body block while it runs, so
    // a page still on its spinner throws nothing and STILL owns both keys — the
    // padding assertions below would pass against a screen that renders none of
    // the composer. Prove the loaded composer is on screen with copy the
    // loading branch and the two failure branches cannot produce.
    expect(
      find.text('Create WhatsApp template'),
      findsOneWidget,
      reason: 'page header missing at ${width}px',
    );
    expect(
      find.textContaining('Checking WhatsApp readiness'),
      findsNothing,
      reason: 'still on the readiness spinner at ${width}px',
    );
    expect(
      find.text('Template details'),
      findsOneWidget,
      reason: 'composer section missing at ${width}px — page not loaded',
    );
    expect(
      find.text('Submit for review'),
      findsOneWidget,
      reason: 'submit action missing at ${width}px — page not loaded',
    );
    expect(
      find.text('Live preview'),
      findsOneWidget,
      reason: 'live preview missing at ${width}px — page not loaded',
    );
  }

  group('SubmitTemplatePage — W5 workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(submitTemplateHeaderKey)).padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );
        // …and that this is what actually renders: no ancestor inset.
        expectReachesRightEdge(tester, submitTemplateHeaderKey, entry.width);

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SubmitTemplatePage — W5 workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(submitTemplateBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );
        expectReachesRightEdge(tester, submitTemplateBodyKey, entry.width);

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SubmitTemplatePage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body start at the same x at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(submitTemplateHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(submitTemplateBodyKey))
            .padding
            .resolve(TextDirection.ltr);

        expect(
          body.left,
          header.left,
          reason: 'left gutter at ${entry.width}px',
        );
        expect(
          body.right,
          header.right,
          reason: 'right gutter at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SubmitTemplatePage — the scroll view adds no inset of its own', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('scroll inset at ${entry.width}px is bottom-only', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // The contract gutter lives in the two keyed blocks. Anything here is a
        // SECOND inset: horizontally it would double the gutter, at the top it
        // would push the title away from the contract's own padY. Only the
        // composer's bottom clearance (plus the keyboard, 0 in a test) belongs.
        expect(
          tester.widget<ListView>(find.byKey(submitTemplateScrollKey)).padding,
          const EdgeInsets.only(bottom: 80),
          reason: 'scroll view inset at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SubmitTemplatePage — nothing sits between header and body', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('the gap below the header is the contract gap at '
          '${entry.width}px', (tester) async {
        await pumpAt(tester, entry.width);

        // The header block's BOTTOM pad is the contract gap (16 wide / 12
        // mobile, asserted above). A spacer between the two blocks would add a
        // second gap that no `.padding` assertion can see, so pin the blocks as
        // touching. This is the regression a verifier re-introduced elsewhere in
        // the wave and 40 green tests missed.
        final header = tester.getRect(find.byKey(submitTemplateHeaderKey));
        final body = tester.getRect(find.byKey(submitTemplateBodyKey));

        expect(
          body.top,
          header.bottom,
          reason:
              'a ${body.top - header.bottom}px spacer sits between the header '
              'block and the body block at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SubmitTemplatePage — the header content fills its block', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('title row spans the inner width at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        // The rendered twin of the `.padding` assertion: it re-derives the
        // gutter from the block's OWN rect, so a block that declares one inset
        // and lays its content out at another is caught here and nowhere else.
        //
        // Proved by breaking it: a `Center` + max-width cap around this row
        // reds 8 of the 10 widths (320 and 390 stay green only because their
        // inner width is already under the cap). A bare narrow `SizedBox`
        // cannot reproduce it — the scroll view hands its children a TIGHT
        // cross-axis width, so from this position the row cannot hug its own
        // content; centring is the reachable failure, and it is caught.
        final block = tester.getRect(find.byKey(submitTemplateHeaderKey));
        final row = tester.getRect(find.byType(PageHeaderRow));
        final gutterX = entry.padding.left;

        expect(
          row.left,
          block.left + gutterX,
          reason: 'title row left edge at ${entry.width}px',
        );
        expect(
          row.right,
          block.right - gutterX,
          reason:
              'the title row is ${block.right - gutterX - row.right}px short of '
              'the gutter at ${entry.width}px — it is not filling its block',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('SubmitTemplatePage — the composer bands on its own width', () {
    // The composer splits into editing + preview columns at 980. It must band on
    // the width INSIDE the page gutter, not on the page width before it: at
    // 1060 the two answers disagree (988 before the gutter, 932 after), and the
    // side-by-side branch would hand the preview a fixed 392 that the block
    // never measured against.
    testWidgets('1060px is one column — the gutter is subtracted first', (
      tester,
    ) async {
      await pumpAt(tester, 1060);

      final preview = tester.getRect(
        find.ancestor(
          of: find.text('Live preview'),
          matching: find.byType(FormSection),
        ),
      );
      expect(
        preview.width,
        720.0,
        reason:
            'the preview is ${preview.width}px wide at 1060px, so the composer '
            'took the side-by-side branch on a width the page gutter had not '
            'been subtracted from',
      );

      expect(tester.takeException(), isNull);
    });

    testWidgets('1440px still splits into two columns', (tester) async {
      await pumpAt(tester, 1440);

      final preview = tester.getRect(
        find.ancestor(
          of: find.text('Live preview'),
          matching: find.byType(FormSection),
        ),
      );
      expect(
        preview.width,
        392.0,
        reason:
            'the preview is ${preview.width}px wide at 1440px — the two-column '
            'branch is gone',
      );

      expect(tester.takeException(), isNull);
    });
  });
}
