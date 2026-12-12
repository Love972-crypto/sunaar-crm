import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/notification_item.dart';
import 'package:anvatrix_crm/pages/app/notifications_panel.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'support/g7_harness.dart';

/// The notifications panel is the fourth adopted surface (`D-033`).
///
/// It is the first adopted thing that is a **list with states**, so it exercises
/// parts of the harness the three page-shaped screens did not: an unread row and
/// a read row side by side, and per-event tone.
class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeApi extends NotificationApi {
  _FakeApi(this._items) : super(_DummyClient());
  final List<NotificationItem> _items;

  @override
  Future<NotificationPage> list({
    bool? unread,
    int page = 1,
    int limit = 25,
  }) async => NotificationPage(
    items: _items,
    page: 1,
    limit: limit,
    total: _items.length,
  );
}

void main() {
  NotificationItem item({
    required int id,
    required String title,
    required String type,
    bool unread = true,
    String? body,
    Map<String, dynamic>? payload,
  }) {
    return NotificationItem(
      id: id,
      eventType: type,
      title: title,
      body: body,
      payload: payload,
      readAt: unread ? null : DateTime.now(),
      createdAt: DateTime.now().subtract(const Duration(hours: 4)),
      deepLink: null,
    );
  }

  final List<NotificationItem> rows = <NotificationItem>[
    item(
      id: 1,
      type: 'leave.leave_decided',
      title: 'Leave approved',
      body: 'Rajalakshmi Venkataraman · 2 days casual · 21–22 Aug',
      payload: <String, dynamic>{'final_status': 'approved'},
    ),
    item(
      id: 2,
      type: 'lead.assigned',
      title: 'New lead assigned to you',
      body: 'Priya Sharma — 3 BHK, Whitefield.',
    ),
    item(
      id: 3,
      type: 'customer.sla_breach',
      title: 'SLA breached',
      body: 'Acme Realty · 2h over',
      unread: false,
    ),
  ];

  Future<void> pump(
    WidgetTester t, {
    required double width,
    required Brightness brightness,
    double textScale = 1.0,
  }) async {
    t.view.physicalSize = Size(width, 1600);
    t.view.devicePixelRatio = 1.0;
    addTearDown(t.view.reset);
    // Deliberately UNAUTHENTICATED: the controller starts a polling timer in its
    // constructor when the session is live, and a pending timer fails the test
    // binding. The panel calls load() itself, so the rows arrive either way.
    final NotificationsController c = NotificationsController(
      _FakeApi(rows),
      AppState(),
    );
    addTearDown(c.dispose);
    await t.pumpWidget(
      ChangeNotifierProvider<NotificationsController>.value(
        value: c,
        child: MaterialApp(
          theme: brightness == Brightness.light
              ? buildLightTheme()
              : buildDarkTheme(),
          home: MediaQuery(
            data: MediaQueryData(
              size: Size(width, 1600),
              textScaler: TextScaler.linear(textScale),
            ),
            child: const NotificationsPanel(),
          ),
        ),
      ),
    );
    await t.pump();
    await t.pump();
  }

  group('G7', () {
    for (final Brightness b in Brightness.values) {
      testWidgets('every band and text scale in ${b.name}', (
        WidgetTester t,
      ) async {
        final G7Report r = G7Report();
        await g7Reflow(
          t,
          r,
          label: 'notifications/${b.name}',
          pump: (double w, double s) =>
              pump(t, width: w, brightness: b, textScale: s),
        );
        expect(r.passed, isTrue, reason: r.toString());
      });

      testWidgets('contrast holds in ${b.name}', (WidgetTester t) async {
        final AnvColors c = b == Brightness.light
            ? AnvColors.light
            : AnvColors.dark;
        final G7Report r = G7Report();
        for (final double w in <double>[390, 834]) {
          await pump(t, width: w, brightness: b);
          g7Contrast(
            t,
            r,
            label: 'notifications/${b.name}/$w',
            canvas: c.bgCanvas,
          );
        }
        expect(r.passed, isTrue, reason: r.toString());
      });
    }
  });

  group('what the row actually means', () {
    testWidgets('renders every row it is given', (WidgetTester t) async {
      await pump(t, width: 390, brightness: Brightness.light);
      expect(find.text('Leave approved'), findsOneWidget);
      expect(find.text('New lead assigned to you'), findsOneWidget);
      expect(find.text('SLA breached'), findsOneWidget);
    });

    testWidgets('tone comes from the event, and is never colour alone', (
      WidgetTester t,
    ) async {
      // An approved leave reads as success, an SLA breach as danger — and the
      // GLYPH differs too, which is what satisfies SC 1.4.1.
      await pump(t, width: 390, brightness: Brightness.light);
      expect(find.byIcon(Icons.check_circle_rounded), findsOneWidget);
      expect(find.byIcon(Icons.flag_rounded), findsOneWidget);
      expect(find.byIcon(Icons.person_add_rounded), findsOneWidget);
    });

    testWidgets('the unread dot is on unread rows only', (
      WidgetTester t,
    ) async {
      await pump(t, width: 390, brightness: Brightness.light);
      // Two of the three rows are unread.
      final Iterable<Container> dots = t
          .widgetList<Container>(find.byType(Container))
          .where((Container c) {
            final Decoration? d = c.decoration;
            return d is BoxDecoration &&
                d.shape == BoxShape.circle &&
                c.constraints?.maxWidth == 8;
          });
      expect(dots.length, 2);
    });
  });
}
