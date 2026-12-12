import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/website_forms_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/lead_forms_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

// `D-401` — WebsiteFormsPage (`/app/website-forms`) adopts the shared workforce
// body: 28 across and 24 down on BOTH wide bands, 16 / 16 on a phone, with the
// header's bottom carrying the body's section gap (16 / 12).
//
// Frames: Connections > Website forms Desktop `519:4136` / DARK `519:4258`.
// There is NO tablet or mobile frame for this screen, so the mobile row below
// is the house convention rather than frame-backed — the route really does
// render on a phone inside the nav shell, and every other adopted screen spends
// 16 there. It is asserted here for the same reason it is implemented: skipping
// the phone widths would leave the band that users actually hit unpinned.
//
// The widths are not decorative. The header's inset was a flat const that never
// moved with width at all, and the compact band underneath spent a different
// flat number, so nothing here turned over at any breakpoint. The pages in this
// family switch on `Responsive`, whose edge is 900, while the contract's edges
// are 600 and 1024 — which makes **700 and 1000 the decisive pair**: a
// 900-banded expression hands 700 a phone's inset and 1000 a desktop's, and
// both are wrong against 600 / 1024. Drop those two and this file can no longer
// tell a 900-boundary regression from the real contract.
//
// This file is page-dedicated ON PURPOSE.
// `test/website_forms_registry_render_test.dart` is the screen's functional
// smoke (table-vs-cards, filters, windowing, keyboard clearance) and is shared
// ground in a wave where several agents edit at once; the band group lives here
// so neither file has to be merged by two owners.
class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

const List<LeadForm> _forms = [
  LeadForm(
    id: 'form-1',
    publicKey: 'pk_website_form_1',
    name: 'Main website enquiry',
    isActive: true,
    submissionCount: 42,
    embedSnippet: '<script src="https://example.test/form.js"></script>',
    fields: [
      FormFieldConfig(
        key: 'name',
        label: 'Name',
        enabled: true,
        required: true,
      ),
      FormFieldConfig(
        key: 'phone',
        label: 'Phone',
        enabled: true,
        required: true,
      ),
    ],
  ),
];

class _FakeLeadFormsApi extends LeadFormsApi {
  _FakeLeadFormsApi() : super(_DummyClient());

  @override
  Future<List<LeadForm>> list() async => _forms;
}

class _FakeNotifications extends NotificationsController {
  _FakeNotifications(super.api, super.state);

  @override
  void start() {}

  @override
  Future<void> refreshUnread() async {}
}

Widget _host() {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'admin-1',
      tenantId: 'tenant-1',
      role: 'admin',
      name: 'Admin User',
      isCrmUser: true,
    ),
    accessToken: 'token',
    refreshToken: 'refresh',
  );
  final notificationApi = NotificationApi(_DummyClient());
  final notifications = _FakeNotifications(notificationApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<LeadFormsApi>.value(value: _FakeLeadFormsApi()),
      Provider<NotificationApi>.value(value: notificationApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: const WebsiteFormsPage(),
    ),
  );
}

void main() {
  group('D-401 Website forms pads the workforce body on every band', () {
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
      final double gutterX = expected.left;
      final double padY = expected.top;
      // The table representation replaces the card registry at 1024
      // (`Responsive.dataTable`), so the body block under the header is a
      // different widget on the two sides of that edge.
      final bool table = width >= 1024;

      testWidgets('header pads $expected at ${width.toInt()}w', (tester) async {
        tester.view.physicalSize = Size(width, 2400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host());
        // The shell runs an entrance animation and the page opens on
        // BrandLoadingView, which animates forever — one short pump leaves the
        // fake `list()` future unlanded and pumpAndSettle would never return.
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
        }

        // Non-vacuity. The header block exists even while the page is still on
        // its spinner (it lives outside the loading branch), so the header
        // check alone would prove nothing about the body. The form NAME cannot
        // exist on a spinner: it only renders once the fake `list()` has landed
        // and the registry has been laid out at THIS width.
        expect(
          find.descendant(
            of: find.byKey(websiteFormsHeaderKey),
            matching: find.text('Website forms'),
          ),
          findsOneWidget,
          reason: 'the keyed page header is not on stage at ${width.toInt()}w',
        );
        expect(
          find.text('Loading your website forms...'),
          findsNothing,
          reason: 'still on the spinner at ${width.toInt()}w',
        );

        expect(
          tester.widget<Padding>(find.byKey(websiteFormsHeaderKey)).padding,
          expected,
          reason:
              'workforceHeaderPadding must stay banded at ${width.toInt()}w. '
              'The flat const inset this replaced never moved with width, and '
              'a 900-banded replacement would go wrong at 700 and 1000 first.',
        );

        if (table) {
          expect(
            find.descendant(
              of: find.byKey(websiteFormsBodyKey),
              matching: find.text('Main website enquiry'),
            ),
            findsOneWidget,
            reason: 'no table row rendered at ${width.toInt()}w',
          );
          expect(find.byKey(websiteFormsControlBandKey), findsNothing);
          // The contract's promise: the table shell starts at the header's x.
          // The header already spent the top pad, so this opens at 0 and closes
          // the block with the body's own bottom pad.
          expect(
            tester.widget<Padding>(find.byKey(websiteFormsBodyKey)).padding,
            EdgeInsets.fromLTRB(gutterX, 0, gutterX, padY),
            reason:
                'the table shell must share the header gutter at '
                '${width.toInt()}w; it used to sit flush to the window edge',
          );
        } else {
          final list = find.byType(InMemoryWindowedListView<LeadForm>);
          expect(
            find.descendant(
              of: list,
              matching: find.text('Main website enquiry'),
            ),
            findsOneWidget,
            reason: 'no form card rendered at ${width.toInt()}w',
          );
          expect(find.byKey(websiteFormsBodyKey), findsNothing);
          // The search/control row. Its bottom is the control-band-to-list gap
          // (component geometry, deliberately flat across bands) — pinned here
          // so a future edit cannot quietly re-band it without this failing.
          expect(
            tester
                .widget<Padding>(find.byKey(websiteFormsControlBandKey))
                .padding,
            EdgeInsets.fromLTRB(gutterX, 0, gutterX, 12),
            reason:
                'the compact control band must share the header gutter at '
                '${width.toInt()}w',
          );
          // The card list keeps its gutter INSIDE the scroll view so the cards
          // scroll under the top edge. The 112 bottom is the compact Filters
          // FAB's clearance, not a page inset, so it stays flat — asserted so
          // that stays a decision rather than an accident.
          expect(
            tester.widget<InMemoryWindowedListView<LeadForm>>(list).padding,
            EdgeInsets.fromLTRB(gutterX, 0, gutterX, 112),
            reason:
                'the card list must share the header gutter at '
                '${width.toInt()}w',
          );
        }

        expect(tester.takeException(), isNull);
      });
    }
  });
}
