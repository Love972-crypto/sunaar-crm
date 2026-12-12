import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/lead_webhooks_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/lead_webhooks_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

// NOTE: file-level rationale, deliberately written with `//` and not `///`.
// A `///` block binds to the NEXT declaration, so an explanation of the
// contract would silently become the dartdoc of `_DummyClient` below.
//
// Inbound lead webhooks (/app/lead-webhooks) on the shared W4/W5 body contract.
// The header block and the body under it share ONE page gutter, banded by
// `anvBandFor` at the contract's 600 and 1024 edges:
//
//   320 / 390 / 599              -> gutter 16 across, 16 down, section gap 12
//   600 / 700 / 834 / 1000 /
//   1023 / 1024 / 1280           -> gutter 28 across, 24 down, section gap 16
//
// The padding edge that moves is 599 -> 600. 700 and 1000 are the decisive
// pair: the page used to spend flat spacing-scale constants that were picked
// (where they were responsive at all) on the mobile-nav switch at 900, so a
// 700px window got a phone's inset and a 1000px window a desktop's — both wrong
// against edges of 600 and 1024. Those two widths are why this file sweeps ten
// widths instead of one phone and one desktop.
//
// HOW THE TWO KEYS CARRY IT. On the data-table band (>=1024) the page draws a
// header `Padding` at `context.workforceHeaderPadding` and a `Padding` around
// the paged table at `context.workforceBodyPadding`. Below 1024 the header
// SCROLLS with the cards as the first row of one list, so the scroll view owns
// the horizontal gutter for every row including the header, and the header
// itself carries only the vertical half — the body's top pad above it and the
// section gap below it. Both branches land the header copy and the rows on one
// x; the assertions below spell out each branch rather than recomputing it from
// the getters under test.
//
// Figma Connections > Inbound lead webhooks — Desktop `519:3892` /
// DARK `519:4014`. This screen has a desktop frame and a dark twin but NO
// tablet or mobile frame, so the mobile row (16 / 16 / 12) is the house
// convention every other adopted body already uses rather than a frame-backed
// measurement. It is asserted, not skipped: the app genuinely renders this
// route on a phone inside the nav shell.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

List<LeadWebhook> _webhooks() => [
  LeadWebhook(
    id: 'incoming-0',
    publicKey: 'public-0',
    url: 'https://example.test/v1/inbound/public-0',
    name: 'Inbound 0',
    hasSecret: true,
    requireSignature: true,
    fieldMap: const {},
    isActive: true,
    deliveryCount: 3,
    lastReceivedAt: DateTime.now().subtract(const Duration(hours: 2)),
  ),
];

class _FakeLeadWebhooksApi extends LeadWebhooksApi {
  _FakeLeadWebhooksApi() : super(_DummyClient());

  @override
  Future<
    ({List<LeadWebhook> webhooks, bool notMigrated, bool encryptionConfigured})
  >
  list() async =>
      (webhooks: _webhooks(), notMigrated: false, encryptionConfigured: true);
}

/// No-network notifications controller (the real one fires a dio poll + timer).
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

Widget _wrap(Widget child) {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'me',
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
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
    ],
    child: MaterialApp(theme: buildAppTheme(), home: child),
  );
}

// The contract's own numbers, spelled out rather than recomputed from the
// getters under test — a test that asks the code what it does can never fail.
bool _isMobileBand(double width) => width < 600;

double _gutterX(double width) => _isMobileBand(width) ? 16 : 28;
double _padY(double width) => _isMobileBand(width) ? 16 : 24;
double _gap(double width) => _isMobileBand(width) ? 12 : 16;

// Extra scroll room under the last card so the floating Filters button never
// covers it. The page owns this number; this mirrors it. On a phone the total
// bottom inset (16 + 96) is exactly what the page shipped before the contract.
const double _filterFabClearance = 96;

/// >=1024 the header spends the whole inset; below it the scroll view around
/// the header owns the horizontal half, so only the vertical half is left here.
EdgeInsets _expectedHeader(double width) => width >= 1024
    ? EdgeInsets.fromLTRB(
        _gutterX(width),
        _padY(width),
        _gutterX(width),
        _gap(width),
      )
    : EdgeInsets.only(top: _padY(width), bottom: _gap(width));

/// >=1024 a `Padding` around the paged table; below it the card list's own
/// scroll padding, which adds the floating-filter clearance to the bottom pad.
EdgeInsets _expectedBody(double width) => width >= 1024
    ? EdgeInsets.fromLTRB(_gutterX(width), 0, _gutterX(width), _padY(width))
    : EdgeInsets.fromLTRB(
        _gutterX(width),
        0,
        _gutterX(width),
        _padY(width) + _filterFabClearance,
      );

const _widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];

void main() {
  for (final width in _widths) {
    testWidgets(
      'inbound lead webhooks header and body share the contract gutter at '
      '${width.toInt()}px',
      (tester) async {
        tester.view.physicalSize = Size(width, 1600);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_wrap(const LeadWebhooksPage()));

        // Non-vacuity: the webhook NAME only exists once rows are laid out.
        // The loading branch is a single centred BrandLoadingView captioned
        // "Loading your webhooks..." and nothing else, so 'Inbound 0' cannot
        // render on the spinner.
        var loaded = false;
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 120));
          if (find.text('Inbound 0').evaluate().isNotEmpty) loaded = true;
        }
        expect(
          loaded,
          isTrue,
          reason:
              'Inbound lead webhooks never left its loading state at ${width}px',
        );

        expect(
          tester.widget<Padding>(find.byKey(leadWebhooksHeaderKey)).padding,
          _expectedHeader(width),
          reason: 'header gutter at ${width}px',
        );

        if (width >= 1024) {
          expect(
            tester.widget<Padding>(find.byKey(leadWebhooksBodyKey)).padding,
            _expectedBody(width),
            reason: 'table body gutter at ${width}px',
          );
        } else {
          expect(
            tester
                .widget<InMemoryWindowedListView<LeadWebhook>>(
                  find.byKey(leadWebhooksBodyKey),
                )
                .padding,
            _expectedBody(width),
            reason: 'card registry gutter at ${width}px',
          );
        }

        expect(tester.takeException(), isNull);
      },
    );
  }
}
