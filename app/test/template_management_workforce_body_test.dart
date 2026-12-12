import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/whatsapp_template.dart';
import 'package:anvatrix_crm/pages/app/template_management_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/whatsapp_template_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';

/// `/app/settings/whatsapp-templates` — the shared W4/W5 body contract
/// (`D-401`). Figma Message templates Desktop `97:252` / DARK `103:2169`,
/// Tablet `101:1036`, Mobile `102:1749` / DARK `103:3232`.
///
/// The page-level gutter is banded by `anvBandFor` (edges 600 and 1024), NOT by
/// `Responsive` (edge 900). 700 and 1000 are the decisive pair: the page used to
/// pad a flat 24 on all four sides at every width, so a 390px phone got 24 where
/// the frame asks for 16 and a 1280px desktop got 24 where the frame asks for
/// 28 — and any `Responsive`-banded replacement would have handed 700 a phone's
/// inset and 1000 a desktop's, both wrong against edges of 600 and 1024.
///
/// A dedicated file on purpose: `test/template_render_test.dart` is the shared
/// templates render suite (it also covers `SubmitTemplatePage`) and other agents
/// may be editing it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeTemplateApi extends WhatsAppTemplateApi {
  _FakeTemplateApi(this._items) : super(_DummyClient());
  final List<WhatsAppTemplate> _items;

  @override
  Future<List<WhatsAppTemplate>> list({bool sync = false}) async => _items;
}

const _templates = <WhatsAppTemplate>[
  WhatsAppTemplate(
    id: '1',
    name: 'gutter_probe_ready',
    language: 'en',
    category: 'UTILITY',
    body: 'Hi {{1}}, your order is ready.',
    status: WaTemplateStatus.approved,
  ),
  WhatsAppTemplate(
    id: '2',
    name: 'gutter_probe_promo',
    language: 'hi',
    category: 'MARKETING',
    body: 'Big sale!',
    status: WaTemplateStatus.pending,
  ),
];

Widget _wrap() {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<WhatsAppTemplateApi>.value(value: _FakeTemplateApi(_templates)),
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
      home: const TemplateManagementPage(),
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

  /// One pump per width, with the loaded-page assertions every band shares.
  /// Each width is its OWN test so a regression names every width it breaks,
  /// not just the first one the loop reached.
  Future<void> pumpAt(WidgetTester tester, double width) async {
    tester.view.physicalSize = Size(width, 1400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(_wrap());
    // Timed pumps — never pumpAndSettle; the page holds a 30s periodic refresh
    // timer and BrandLoadingView carries a repeating animation.
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 120));
    }

    // Non-vacuity: a screen stuck on its spinner throws nothing and still owns
    // both keys, so prove the LOADED page is on screen before measuring any
    // geometry. The title alone is not enough — `_stats()` and the grid only
    // exist once the fetch resolved.
    expect(
      find.text('WhatsApp templates'),
      findsOneWidget,
      reason: 'page header missing at ${width}px',
    );
    expect(
      find.text('gutter_probe_ready'),
      findsOneWidget,
      reason: 'template card missing at ${width}px — page not loaded',
    );
    expect(
      find.text('Needs attention'),
      findsOneWidget,
      reason: 'stat tile missing at ${width}px — page not loaded',
    );
  }

  group('TemplateManagementPage — W5 workforce header gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester
              .widget<Padding>(find.byKey(templateManagementHeaderKey))
              .padding,
          entry.padding,
          reason: 'header padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('TemplateManagementPage — W5 workforce body gutter', () {
    for (final entry in expectedBodyPadding) {
      testWidgets('body inset at ${entry.width}px is ${entry.padding}', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        expect(
          tester.widget<Padding>(find.byKey(templateManagementBodyKey)).padding,
          entry.padding,
          reason: 'body padding at ${entry.width}px',
        );

        expect(tester.takeException(), isNull);
      });
    }
  });

  group('TemplateManagementPage — header and body share one gutter', () {
    for (final entry in expectedHeaderPadding) {
      testWidgets('header and body start at the same x at ${entry.width}px', (
        tester,
      ) async {
        await pumpAt(tester, entry.width);

        final header = tester
            .widget<Padding>(find.byKey(templateManagementHeaderKey))
            .padding
            .resolve(TextDirection.ltr);
        final body = tester
            .widget<Padding>(find.byKey(templateManagementBodyKey))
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
}
