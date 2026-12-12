import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/audit_log_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/audit_log_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// NOTE: this rationale is written with `//` on purpose. A `///` block binds to
// the next declaration, so a file-level explanation would silently become the
// dartdoc of `_DummyClient` below — eight files in this programme had to be
// swept for exactly that.
//
// D-401 — Audit log (/app/settings/audit-log) on the shared W4/W5 body
// contract. Figma: Audit log (append-only) Desktop 3906:12372 / DARK 103:2481,
// Tablet 101:1598, Mobile 102:2087 / DARK 103:3458.
//
// The page gutter is `context.workforceHeaderPadding` for the header block
// (banner + title + Export) and `context.workforceBodyPadding` for the table /
// card list under it. Both are banded by `anvBandFor` — 320-599 / 600-1023 /
// 1024+ — so the single padding edge that moves is 599 -> 600:
//
//   320, 390, 599                              -> (16, 16, 16, 12)
//   600, 700, 834, 1000, 1023, 1024, 1280      -> (28, 24, 28, 16)
//
// 700 and 1000 are the decisive pair. The page used to take the shared compact
// page-header inset, a two-way switch on `Responsive` whose edge is 900: at 700
// it handed a phone's inset where the contract asks for a tablet's, and at 1000
// a desktop's where the contract still asks for the tablet number. Both of
// those widths are on the WRONG side of 900 relative to the contract's own
// edges of 600 and 1024, which is why they are asserted here.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeAuditApi extends AuditLogApi {
  _FakeAuditApi({this.entries = const []}) : super(_DummyClient());

  final List<AuditLogEntry> entries;

  @override
  Future<({List<AuditLogEntry> entries, String? nextCursor})> list({
    AuditLogFilters? filters,
    String? cursor,
    int limit = 50,
  }) async => (entries: entries, nextCursor: null);

  @override
  Future<PagedResult<AuditLogEntry>> listPage({
    AuditLogFilters? filters,
    required int page,
    required int limit,
  }) async => PagedResult<AuditLogEntry>(entries, entries.length);
}

AuditLogEntry _entry() => AuditLogEntry(
  id: 'e1',
  eventType: 'customer.created',
  entityType: 'customer',
  source: 'human',
  actorUserId: 'u1',
  actorName: 'Ravi Kumar',
  actorEmail: 'ravi@anvatrix.test',
  entityId: 'C-1',
  occurredAt: DateTime(2026, 6, 26, 10, 0),
);

Widget _wrap(Widget page) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<AuditLogApi>.value(value: _FakeAuditApi(entries: [_entry()])),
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

// The card list adds floating-filter clearance on top of the contract's own
// bottom pad; the page owns that number, and this mirrors it.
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

void main() {
  // 1024 is the data-table edge: at and above it the page draws the server
  // paged table, below it the cursor card list. Both spend the same gutter.
  const widths = <double>[320, 390, 599, 600, 700, 834, 1000, 1023, 1024, 1280];

  for (final width in widths) {
    testWidgets('audit log header + body ride the W5 body contract at '
        '${width.toInt()}', (tester) async {
      tester.view.physicalSize = Size(width, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(_wrap(const AuditLogPage()));

      // Non-vacuity, asserted INSIDE the pump loop and before any geometry:
      // the loading branch draws a `BrandLoadingView` captioned "Loading the
      // audit trail..." and no entry at all, so the event type of the single
      // loaded row cannot exist on a spinner.
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 120));
      }
      expect(
        find.text('customer.created'),
        findsAtLeastNWidgets(1),
        reason: 'page never left its loading state at ${width.toInt()}',
      );

      expect(
        tester.widget<Padding>(find.byKey(auditLogHeaderKey)).padding,
        _expectedHeader(width),
        reason: 'header gutter at ${width.toInt()}',
      );

      // The body under it starts at the SAME x. On the data-table band that is
      // a `Padding` around the paged table; on the compact band it is the card
      // `ListView`'s own scroll padding, which adds the FAB clearance.
      final bodyFinder = find.byKey(auditLogBodyKey);
      final body = _expectedBody(width);
      if (width >= 1024) {
        expect(
          tester.widget<Padding>(bodyFinder).padding,
          body,
          reason: 'table body gutter at ${width.toInt()}',
        );
      } else {
        expect(
          tester.widget<ListView>(bodyFinder).padding,
          EdgeInsets.fromLTRB(
            body.left,
            body.top,
            body.right,
            body.bottom + _filterFabClearance,
          ),
          reason: 'card body gutter at ${width.toInt()}',
        );
      }

      expect(tester.takeException(), isNull);
    });
  }
}
