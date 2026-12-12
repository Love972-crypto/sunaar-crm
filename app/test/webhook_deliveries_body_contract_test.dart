import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/webhook_deliveries_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/webhook_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// NOTE: this rationale is written with `//` on purpose. A `///` block binds to
// the next declaration, so a file-level explanation would silently become the
// dartdoc of `_DummyClient` below — eight files in this programme had to be
// swept for exactly that.
//
// D-401 — Webhook delivery ledger (/app/settings/webhook-deliveries) on the
// shared W4/W5 body contract. Figma: Connections › Webhook delivery ledger,
// Desktop 519:3646 / DARK 519:3769.
//
// The page carries no in-body header block (the shell owns the title), so one
// `context.workforceHeaderPadding` wraps whichever body the width renders — the
// desktop paged table or the compact card feed. It is banded by `anvBandFor`
// (320-599 / 600-1023 / 1024+), so the single padding edge that moves is
// 599 -> 600:
//
//   320, 390, 599                          -> (16, 16, 16, 12)
//   600, 700, 834, 1000, 1023, 1024, 1280  -> (28, 24, 28, 16)
//
// 700 and 1000 are the decisive pair. The page used to spend a flat phone-sized
// inset inside the card feed's own scroll padding and nothing at all around the
// desktop table — one number for every window, moving at no edge. The pages in
// this wave that did branch, branched on `Responsive` (edge 900), so 700 took a
// phone's inset where the contract asks for a tablet's and 1000 a desktop's
// where the contract still asks for the tablet number. Both widths sit on the
// wrong side of 900 relative to the contract's own edges of 600 and 1024, which
// is why they are asserted here.
//
// There is no tablet and no mobile frame for this screen, so the mobile row is
// the house convention rather than a frame-backed measurement; it is asserted
// anyway because the route really does render on a phone inside the nav shell.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeWebhookApi extends WebhookApi {
  _FakeWebhookApi({this.deliveries = const []}) : super(_DummyClient());

  final List<WebhookDelivery> deliveries;

  @override
  Future<({List<WebhookDelivery> deliveries, String? nextBefore})>
  listDeliveries({
    String? webhookId,
    String? status,
    String? eventType,
    String? httpStatus,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? errorState,
    String? before,
    int limit = 50,
  }) async => (deliveries: deliveries, nextBefore: null);

  @override
  Future<PagedResult<WebhookDelivery>> listDeliveriesPage({
    String? webhookId,
    String? status,
    String? eventType,
    String? httpStatus,
    DateTime? createdFrom,
    DateTime? createdTo,
    String? errorState,
    required int page,
    required int limit,
  }) async => PagedResult<WebhookDelivery>(deliveries, deliveries.length);

  @override
  Future<List<String>> listDeliveryEventTypes() async => const [
    'customer.created',
  ];
}

WebhookDelivery _delivery() => const WebhookDelivery(
  id: '10',
  eventType: 'customer.created',
  status: 'delivered',
  retryCount: 1,
  responseStatus: 200,
  requestBody: '{"customer":"C-10"}',
  responseBody: '{"accepted":true}',
);

Widget _wrap(Widget page) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<WebhookApi>.value(
        value: _FakeWebhookApi(deliveries: [_delivery()]),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildLightTheme(), home: page),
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

// The card feed keeps the floating-filter clearance and nothing else; the page
// owns that number, and this mirrors it.
const double _filterFabClearance = 96;

bool _isMobileBand(double width) => width < 600;

EdgeInsets _expectedGutter(double width) => _isMobileBand(width)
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

void main() {
  // 1024 is the data-table edge: at and above it the page draws the server
  // paged table, below it the cursor card feed. Both sit inside the same
  // page gutter.
  const widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];

  for (final width in widths) {
    testWidgets('webhook delivery ledger rides the W5 body contract at '
        '${width.toInt()}', (tester) async {
      tester.view.physicalSize = Size(width, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(const WebhookDeliveriesPage()));

      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }

      // Non-vacuity, before a single pixel of geometry is read. The compact
      // band gates its feed behind a `BrandLoadingView` captioned "Loading
      // deliveries..." and the desktop band behind the paged table's own
      // loader; neither draws a delivery row, so the loaded row's event type
      // cannot exist while the page is still spinning.
      expect(
        find.text('customer.created'),
        findsAtLeastNWidgets(1),
        reason: 'page never left its loading state at ${width.toInt()}',
      );

      expect(
        tester.widget<Padding>(find.byKey(webhookDeliveriesGutterKey)).padding,
        _expectedGutter(width),
        reason: 'page gutter at ${width.toInt()}',
      );

      // Everything the gutter moved beyond itself: the card feed's scroll
      // padding used to carry the horizontal inset and a top inset of its own.
      // Both now belong to the gutter above it, so all that is left inside the
      // scroll view is the clearance under the last card. On the data-table
      // band there is no card feed at all.
      final cardList = find.byKey(webhookDeliveriesCardListKey);
      if (width >= 1024) {
        expect(cardList, findsNothing, reason: 'table band draws no card feed');
      } else {
        expect(
          tester.widget<ListView>(cardList).padding,
          const EdgeInsets.only(bottom: _filterFabClearance),
          reason: 'card feed scroll padding at ${width.toInt()}',
        );
      }

      expect(tester.takeException(), isNull);
    });
  }
}
