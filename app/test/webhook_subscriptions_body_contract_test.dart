import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/webhook_subscriptions_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/webhook_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

// NOTE: this file-level rationale is written with `//` on purpose. A `///`
// block binds to the NEXT declaration, so an explanation of the contract would
// silently become the dartdoc of `_DummyClient` below — eight files in this
// programme had to be swept for exactly that.
//
// D-401 — Outbound webhooks (/app/settings/webhooks) on the shared W4/W5 body
// contract. Figma Connections > Outbound webhooks Desktop `519:3402` / DARK
// `519:3524`.
//
// The page header block (the pause/rotate banner) carries
// `context.workforceHeaderPadding`; everything under it — the table shell on
// the data-table band, the scrolling card registry below it — carries
// `context.workforceBodyPadding`. Both are banded by `anvBandFor` at the
// contract's 600 and 1024 edges, so the single padding edge that MOVES is
// 599 -> 600:
//
//   320, 390, 599                          -> header (16, 16, 16, 12)
//   600, 700, 834, 1000, 1023, 1024, 1280  -> header (28, 24, 28, 16)
//
// 700 and 1000 are the decisive pair. The page used to hardcode its insets off
// the spacing scale and switch representation on `Responsive`, whose edge is
// 900 — so a 700px window and a 1000px window sat on opposite sides of a
// boundary the contract does not have, while the banner, the table and the
// cards each opened at a different x on EVERY band. Those two widths are why
// this file sweeps ten widths instead of one phone and one desktop.
//
// This screen has a desktop frame and a dark twin but no tablet or mobile
// frame. The phone row asserted here is therefore the house convention every
// other adopted body uses (16), not a frame measurement — the route really does
// render on a phone inside the nav shell, so the mobile widths are asserted
// rather than skipped.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeWebhookApi extends WebhookApi {
  _FakeWebhookApi({this.subs = const [], this.encryptionConfigured = true})
    : super(_DummyClient());

  final List<WebhookSubscription> subs;
  final bool encryptionConfigured;

  @override
  Future<
    ({
      List<WebhookSubscription> subscriptions,
      List<String> eventTypes,
      bool encryptionConfigured,
    })
  >
  listSubscriptions() async => (
    subscriptions: subs,
    eventTypes: const ['customer.created', 'task.completed'],
    encryptionConfigured: encryptionConfigured,
  );
}

const _sub = WebhookSubscription(
  id: '1',
  name: 'Orders service',
  webhookUrl: 'https://x.test/hook',
  eventTypes: ['customer.created'],
  isActive: true,
  hasSecret: true,
);

Widget _wrap(WebhookApi api) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<WebhookApi>.value(value: api),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>(
        create: (_) => NotificationsController(notifApi, state),
      ),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      home: const WebhookSubscriptionsPage(),
    ),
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

// The compact registry adds floating-Filters clearance on top of the contract's
// own bottom pad; the page owns that number and this mirrors it. On a phone
// 16 + 96 is exactly the 112 the list always reserved.
const double _filterFabClearance = 96;

bool _isMobileBand(double width) => width < 600;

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

EdgeInsets _expectedBody(double width) => _isMobileBand(width)
    ? const EdgeInsets.fromLTRB(_mobileGutterX, 0, _mobileGutterX, _mobilePadY)
    : const EdgeInsets.fromLTRB(_wideGutterX, 0, _wideGutterX, _widePadY);

EdgeInsets _expectedListPadding(double width) {
  final body = _expectedBody(width);
  return EdgeInsets.fromLTRB(
    body.left,
    body.top,
    body.right,
    body.bottom + _filterFabClearance,
  );
}

double _expectedGap(double width) =>
    _isMobileBand(width) ? _mobileGap : _wideGap;

Future<void> _pumpLoaded(
  WidgetTester tester,
  WebhookApi api, {
  required String settledText,
  required double width,
}) async {
  await tester.pumpWidget(_wrap(api));

  // Non-vacuity, asserted INSIDE the pump loop: the loading branch is a
  // BrandLoadingView captioned "Loading your webhooks..." and nothing else, so
  // neither a subscription name nor the empty-state title can exist on it.
  var loaded = false;
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
    if (find.text(settledText).evaluate().isNotEmpty) loaded = true;
  }
  expect(
    loaded,
    isTrue,
    reason: 'page never left its loading state at ${width.toInt()}px',
  );
}

void _size(WidgetTester tester, double width, double height) {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  // 1024 is the data-table edge: at and above it the page draws the paged
  // table, below it the compact card registry. Both spend the same gutter.
  const widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];
  const compactWidths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023];

  for (final width in widths) {
    testWidgets(
      'outbound webhooks header and registry share the contract gutter at '
      '${width.toInt()}px',
      (tester) async {
        _size(tester, width, 1600);
        await _pumpLoaded(
          tester,
          _FakeWebhookApi(subs: const [_sub]),
          settledText: 'Orders service',
          width: width,
        );

        expect(
          tester
              .widget<Padding>(find.byKey(webhookSubscriptionsHeaderKey))
              .padding,
          _expectedHeader(width),
          reason: 'header gutter at ${width.toInt()}px',
        );

        if (width >= 1024) {
          expect(
            tester
                .widget<AppPagedDataTable<WebhookSubscription>>(
                  find.byType(AppPagedDataTable<WebhookSubscription>),
                )
                .padding,
            _expectedBody(width),
            reason: 'table shell gutter at ${width.toInt()}px',
          );
          expect(
            find.byKey(webhookSubscriptionsBodyKey),
            findsNothing,
            reason: 'the compact registry must not exist on the table band',
          );
        } else {
          expect(
            tester
                .widget<InMemoryWindowedListView<WebhookSubscription>>(
                  find.byKey(webhookSubscriptionsBodyKey),
                )
                .padding,
            _expectedListPadding(width),
            reason: 'card registry gutter at ${width.toInt()}px',
          );
          // The section gap this conversion also moved: the compact header
          // block used to close with a flat 12 on every band and is now banded
          // 16 / 12 with the rest of the body.
          expect(
            tester
                .widget<Padding>(find.byKey(webhookSubscriptionsCardHeaderKey))
                .padding,
            EdgeInsets.only(bottom: _expectedGap(width)),
            reason: 'compact header section gap at ${width.toInt()}px',
          );
        }

        expect(tester.takeException(), isNull);
      },
    );
  }

  // The empty registry is a DIFFERENT scroll view carrying the same body key,
  // and it lost its own per-child horizontal inset to the list's padding, so it
  // is swept at every compact width too. Above 1024 the empty state is drawn by
  // the table shell's emptyBuilder and never reaches this branch.
  for (final width in compactWidths) {
    testWidgets('outbound webhooks empty registry keeps the contract gutter at '
        '${width.toInt()}px', (tester) async {
      _size(tester, width, 1600);
      await _pumpLoaded(
        tester,
        _FakeWebhookApi(),
        settledText: 'No webhooks yet',
        width: width,
      );

      expect(
        tester
            .widget<Padding>(find.byKey(webhookSubscriptionsHeaderKey))
            .padding,
        _expectedHeader(width),
        reason: 'header gutter at ${width.toInt()}px',
      );
      expect(
        tester
            .widget<ListView>(find.byKey(webhookSubscriptionsBodyKey))
            .padding,
        _expectedListPadding(width),
        reason: 'empty registry gutter at ${width.toInt()}px',
      );
      expect(
        tester
            .widget<Padding>(find.byKey(webhookSubscriptionsCardHeaderKey))
            .padding,
        EdgeInsets.only(bottom: _expectedGap(width)),
        reason: 'compact header section gap at ${width.toInt()}px',
      );

      expect(tester.takeException(), isNull);
    });
  }

  // The unconfigured-encryption strip only the table branch draws. It used to
  // sit at the table shell's old inset; it now opens at the body gutter so it
  // starts at the same x as the column titles below it, with the banded section
  // gap between them.
  for (final width in <double>[1024, 1280]) {
    testWidgets('outbound webhooks encryption notice rides the body gutter at '
        '${width.toInt()}px', (tester) async {
      _size(tester, width, 1600);
      await _pumpLoaded(
        tester,
        _FakeWebhookApi(encryptionConfigured: false),
        settledText: 'No webhooks yet',
        width: width,
      );

      final body = _expectedBody(width);
      expect(
        tester
            .widget<Padding>(find.byKey(webhookSubscriptionsTableNoticeKey))
            .padding,
        EdgeInsets.fromLTRB(body.left, 0, body.right, _expectedGap(width)),
        reason: 'encryption notice gutter at ${width.toInt()}px',
      );
      expect(
        tester
            .widget<AppPagedDataTable<WebhookSubscription>>(
              find.byType(AppPagedDataTable<WebhookSubscription>),
            )
            .padding,
        body,
        reason: 'table shell gutter at ${width.toInt()}px',
      );

      expect(tester.takeException(), isNull);
    });
  }
}
