import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/webhooks_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/lead_webhooks_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/webhook_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_search_field.dart';

import 'support/rendered_gutter.dart';

// NOTE: this file-level rationale uses `//` on purpose. A `///` block binds to
// the NEXT declaration, so an explanation of the contract would silently become
// the dartdoc of `_DummyClient` below.
//
// D-401 — the unified Webhooks hub (/app/webhooks) on the shared W4/W5 body
// contract. Figma Connections > Webhooks — Desktop `524:15712` / DARK
// `524:15831`.
//
// The hub owns exactly ONE page-level inset: the header block holding the
// direction copy and the [ Incoming | Outgoing ] toggle. Everything beneath it
// is an embedded direction page (LeadWebhooksPage / WebhookSubscriptionsPage)
// that already carries the contract itself, so there is no second body gutter at
// this level to assert. The header therefore carries
// `context.workforceHeaderPadding`, banded by `anvBandFor` at the contract's 600
// and 1024 edges, and the single padding edge that MOVES is 599 -> 600:
//
//   320, 390, 599                          -> (16, 16, 16, 12)
//   600, 700, 834, 1000, 1023, 1024, 1280  -> (28, 24, 28, 16)
//
// 700 and 1000 are the decisive pair. The page used to pick between two spacing
// constants on the mobile-nav breakpoint, whose edge is 900 — so a 700px window
// got a phone's inset and a 1000px window a desktop's, split on a boundary the
// contract does not have. Those two widths are why this file sweeps ten widths
// instead of one phone and one desktop.
//
// This screen has a desktop frame and a dark twin but NO tablet or mobile frame.
// The phone row asserted here is the house convention every other adopted body
// uses (16 / 16 / 12), not a frame measurement — the route really does render on
// a phone inside the nav shell, so the mobile widths are asserted, not dropped.
//
// Why the geometry assertions sit beside the `.padding` one: reading the keyed
// Padding's own `.padding` proves the getter was CALLED, not that the page is
// inset by that amount — an ancestor can add a second gutter no such assertion
// can see. `expectReachesRightEdge` is the right tool for this page rather than
// `expectNoAncestorGutter`, because the header sits in a stretched Column with no
// max-width cap anywhere above it: AppShell insets the desktop body on the LEFT
// only (the floating rail is an overlay), so the block must end exactly at the
// window's right edge on every band. The four inset-vs-content measurements then
// prove all four contract numbers as rendered distances rather than as a
// property read back out of the widget that declared it.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeLeadWebhooksApi extends LeadWebhooksApi {
  _FakeLeadWebhooksApi() : super(_DummyClient());

  @override
  Future<
    ({List<LeadWebhook> webhooks, bool notMigrated, bool encryptionConfigured})
  >
  list() async => (
    webhooks: const <LeadWebhook>[],
    notMigrated: false,
    encryptionConfigured: true,
  );
}

class _FakeWebhookApi extends WebhookApi {
  _FakeWebhookApi() : super(_DummyClient());

  @override
  Future<
    ({
      List<WebhookSubscription> subscriptions,
      List<String> eventTypes,
      bool encryptionConfigured,
    })
  >
  listSubscriptions() async => (
    subscriptions: const <WebhookSubscription>[],
    eventTypes: const ['customer.created'],
    encryptionConfigured: true,
  );
}

// The real controller fires a dio poll plus a timer on start().
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

// The hub is an admin surface. `isCrmUser: true` is the shape that renders BOTH
// halves, so the header under test is the two-child version (copy + toggle).
Widget _host() {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<LeadWebhooksApi>.value(value: _FakeLeadWebhooksApi()),
      Provider<WebhookApi>.value(value: _FakeWebhookApi()),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: const WebhooksPage()),
  );
}

// The contract's own numbers, spelled out rather than recomputed from the
// getters under test — a test that asks the code what it does can never fail.
const double _mobileGutterX = 16;
const double _mobilePadY = 16;
const double _mobileGap = 12;
const double _wideGutterX = 28;
const double _widePadY = 24;
const double _wideGap = 16;

// The gap between the direction copy and the toggle INSIDE the header block.
// Not part of the gutter, and not a number this conversion moved — but the
// header is the only block this file pins, so a later edit deleting that spacer
// must not be able to leave the suite green.
const double _introToToggleGap = 12;

bool _isMobileBand(double width) => width < 600;

double _expectedGutterX(double width) =>
    _isMobileBand(width) ? _mobileGutterX : _wideGutterX;

double _expectedPadY(double width) =>
    _isMobileBand(width) ? _mobilePadY : _widePadY;

double _expectedGap(double width) =>
    _isMobileBand(width) ? _mobileGap : _wideGap;

EdgeInsets _expectedHeader(double width) => _isMobileBand(width)
    ? const EdgeInsets.fromLTRB(
        _mobileGutterX,
        _mobilePadY,
        _mobileGutterX,
        _mobileGap,
      )
    : const EdgeInsets.fromLTRB(
        _wideGutterX,
        _widePadY,
        _wideGutterX,
        _wideGap,
      );

void _size(WidgetTester tester, double width, double height) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

// Timed pumps in a loop — the embedded direction's loading branch is an animated
// BrandLoadingView, so pumpAndSettle would never return.
Future<void> _pumpLoaded(WidgetTester tester, double width) async {
  await tester.pumpWidget(_host());

  // Non-vacuity, asserted INSIDE the loop: AppSearchField belongs to the
  // embedded incoming registry's LOADED body. Its loading branch renders a
  // BrandLoadingView and nothing else, and the hub's own header contains no
  // search field, so a half-built page cannot produce this.
  var loaded = false;
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
    if (find.byType(AppSearchField).evaluate().isNotEmpty) loaded = true;
  }
  expect(
    loaded,
    isTrue,
    reason:
        'the embedded direction never left its loading state at '
        '${width.toInt()}px, so the header measured below is not the header a '
        'user sees',
  );
}

const _introCopy =
    'Incoming webhooks receive leads from external tools. '
    'Outbound webhooks send signed events to your own servers.';

// The header block's content box: the inner Column the page's Padding wraps.
// `_DirectionToggle` is built from Rows, so exactly one Column lives in here.
Finder get _headerContent => find.descendant(
  of: find.byKey(webhooksHubHeaderKey),
  matching: find.byType(Column),
);

void main() {
  const widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];

  for (final width in widths) {
    testWidgets(
      'webhooks hub header carries the contract gutter at ${width.toInt()}px',
      (tester) async {
        _size(tester, width, 1600);
        await _pumpLoaded(tester, width);

        // 1. The declared inset — all four numbers of the contract.
        expect(
          tester.widget<Padding>(find.byKey(webhooksHubHeaderKey)).padding,
          _expectedHeader(width),
          reason: 'header gutter at ${width.toInt()}px',
        );

        // 2. The RENDERED inset. No ancestor may add a second horizontal
        // gutter: the block must still end at the window's right edge.
        expectReachesRightEdge(tester, webhooksHubHeaderKey, width);

        // 3. ...and the declared inset must actually be SPENT — measured as the
        // distance between the block and its content on each of the four sides,
        // so a getter that is called but overridden downstream cannot pass.
        expect(_headerContent, findsOneWidget);
        final headerRect = tester.getRect(find.byKey(webhooksHubHeaderKey));
        final contentRect = tester.getRect(_headerContent);
        expect(
          contentRect.left - headerRect.left,
          _expectedGutterX(width),
          reason: 'rendered left gutter at ${width.toInt()}px',
        );
        expect(
          headerRect.right - contentRect.right,
          _expectedGutterX(width),
          reason: 'rendered right gutter at ${width.toInt()}px',
        );
        expect(
          contentRect.top - headerRect.top,
          _expectedPadY(width),
          reason: 'rendered top pad at ${width.toInt()}px',
        );
        expect(
          headerRect.bottom - contentRect.bottom,
          _expectedGap(width),
          reason: 'rendered closing gap at ${width.toInt()}px',
        );

        // 4. The copy must fill that content box rather than shrink-wrap or
        // centre inside it — the failure mode that once left forty tests green
        // while a page title collapsed to the middle of a 1280px window.
        final introRect = tester.getRect(find.text(_introCopy));
        expect(
          introRect.left,
          contentRect.left,
          reason: 'the direction copy must open at the content edge',
        );
        expect(
          introRect.right,
          contentRect.right,
          reason:
              'the direction copy ends ${contentRect.right - introRect.right}px '
              'short of the content box at ${width.toInt()}px, so the header '
              'stopped stretching',
        );

        // 5. The spacer holding the toggle off that copy.
        final toggleRect = tester.getRect(find.byKey(webhooksHubToggleKey));
        expect(
          toggleRect.top - introRect.bottom,
          _introToToggleGap,
          reason:
              '${toggleRect.top - introRect.bottom}px separates the direction '
              'copy from the toggle at ${width.toInt()}px',
        );
        expect(
          toggleRect.left,
          contentRect.left,
          reason: 'the toggle must share the copy gutter',
        );
        expect(
          toggleRect.right,
          contentRect.right,
          reason: 'the toggle must span the content box',
        );
        expect(
          toggleRect.bottom,
          contentRect.bottom,
          reason: 'the toggle is the header block\'s last row',
        );

        expect(tester.takeException(), isNull);
      },
    );
  }
}
