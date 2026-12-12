import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/comm_message.dart';
import 'package:anvatrix_crm/models/whatsapp_template.dart';
import 'package:anvatrix_crm/pages/app/conversation_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/customer_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/whatsapp_template_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_error_state.dart';

import 'support/g7_harness.dart';

// §7.6 Day 76 — the WhatsApp ConversationPage: thread bubbles + status ticks, the empty state, and
// the window-gated composer (free-form when open; template picker when closed). Timed pump() (NOT
// pumpAndSettle) because the window chip + page run live 30s tickers; dpr=1.0; dispose to cancel them.

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeApi extends CustomerApi {
  _FakeApi(this._page) : super(_DummyClient());
  final CommThreadPage _page;
  @override
  Future<CommThreadPage> fetchMessages(
    String id, {
    String? before,
    String? beforeId,
  }) async => _page;
}

class _FakeTemplates extends WhatsAppTemplateApi {
  _FakeTemplates(this._list) : super(_DummyClient());
  final List<WhatsAppTemplate> _list;
  @override
  Future<List<WhatsAppTemplate>> list({bool sync = false}) async =>
      throw StateError('Conversation must not call the admin template list.');

  @override
  Future<List<WhatsAppTemplate>> listApprovedForSending() async => _list;
}

// Fetches an open thread, but a free-form send hits an expired window (the gate's 422) — exercises
// the window-expired → keep-draft → switch-to-template handler deterministically (no real-clock race).
class _WindowExpiredApi extends CustomerApi {
  _WindowExpiredApi(this._page) : super(_DummyClient());
  final CommThreadPage _page;
  @override
  Future<CommThreadPage> fetchMessages(
    String id, {
    String? before,
    String? beforeId,
  }) async => _page;
  @override
  Future<CommMessage> sendText(
    String id, {
    required String text,
    String messageType = 'transactional',
    String? idempotencyKey,
  }) async => throw const WhatsAppSendException(
    'blocked',
    reason: 'whatsapp_window_expired',
  );
}

class _LoadErrorApi extends CustomerApi {
  _LoadErrorApi(this.statusCode) : super(_DummyClient());

  final int statusCode;

  @override
  Future<CommThreadPage> fetchMessages(
    String id, {
    String? before,
    String? beforeId,
  }) async {
    final request = RequestOptions(path: '/v1/customers/$id/messages');
    throw DioException(
      requestOptions: request,
      response: Response<void>(requestOptions: request, statusCode: statusCode),
    );
  }
}

Widget _wrap(
  CommThreadPage page, {
  List<WhatsAppTemplate> templates = const [],
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1.0,
}) => _wrapApi(
  _FakeApi(page),
  templates: templates,
  themeMode: themeMode,
  textScale: textScale,
);

Widget _wrapApi(
  CustomerApi api, {
  List<WhatsAppTemplate> templates = const [],
  ThemeMode themeMode = ThemeMode.light,
  double textScale = 1.0,
}) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<CustomerApi>.value(value: api),
      Provider<WhatsAppTemplateApi>.value(value: _FakeTemplates(templates)),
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
      themeMode: themeMode,
      // MaterialApp installs its OWN MediaQuery from the test view, so a
      // MediaQuery wrapped OUTSIDE it would be shadowed and the scale silently
      // ignored. `builder` is the only hook that lands inside. Left null at
      // 1.0 so the twelve tests above see an unchanged tree.
      builder: textScale == 1.0
          ? null
          : (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: child!,
            ),
      home: const ConversationPage(id: 'c1', name: 'Ravi Sharma'),
    ),
  );
}

WhatsappWindow _open() => WhatsappWindow(
  open: true,
  expiresAt: DateTime.now().add(const Duration(hours: 12)),
);
const _closed = WhatsappWindow(open: false);

CommMessage _msg(
  CommStatus s, {
  CommDirection dir = CommDirection.outbound,
  String content = 'Hello',
  String? type,
}) => CommMessage(
  id: 'm-${s.name}',
  direction: dir,
  status: s,
  createdAt: DateTime.now(),
  content: content,
  msgType: type,
);

/// The populated open-window thread the G7 sweep drives: an AI-tagged failed
/// outbound (the tightest metadata row on the screen), a plain outbound, a long
/// wrapping inbound, an inbound media placeholder, and `hasMore` so the
/// "Load earlier messages" tile renders too.
CommThreadPage _g7OpenThread() => CommThreadPage(
  messages: [
    CommMessage(
      id: 'm-ai',
      direction: CommDirection.outbound,
      status: CommStatus.failed,
      createdAt: DateTime.now(),
      content: 'Thanks for reaching out — your order ships tomorrow.',
      sentBy: 'ai_agent',
      aiSource: 'faq',
    ),
    _msg(CommStatus.read, content: 'Sent reply'),
    _msg(
      CommStatus.received,
      dir: CommDirection.inbound,
      content:
          'A long customer question that has to wrap inside the bubble '
          'rather than push the row wider than the viewport allows.',
    ),
    _msg(
      CommStatus.received,
      dir: CommDirection.inbound,
      content: '',
      type: 'image',
    ),
  ],
  hasMore: true,
  window: _open(),
);

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
    t.view.resetViewInsets();
  });
}

void main() {
  testWidgets('open window → free-form composer + bubbles render', (t) async {
    _size(t, 900, 1600);
    await t.pumpWidget(
      _wrap(
        CommThreadPage(
          messages: [
            _msg(CommStatus.read, content: 'Sent reply'),
            _msg(
              CommStatus.received,
              dir: CommDirection.inbound,
              content: 'Customer asked something',
            ),
          ],
          hasMore: false,
          window: _open(),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('Sent reply'), findsOneWidget);
    expect(find.text('Customer asked something'), findsOneWidget);
    expect(
      find.text('Send'),
      findsOneWidget,
    ); // free-form composer present (window open)
    expect(
      find.textContaining('Free reply window:'),
      findsOneWidget,
    ); // shared chip
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('empty thread → "No messages yet"', (t) async {
    _size(t, 900, 1600);
    await t.pumpWidget(
      _wrap(
        CommThreadPage(messages: const [], hasMore: false, window: _open()),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('No messages yet'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('load failure shows shared error and no unsafe composer', (
    t,
  ) async {
    _size(t, 900, 1600);
    await t.pumpWidget(_wrapApi(_LoadErrorApi(404)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byType(AppErrorState), findsOneWidget);
    expect(
      find.text("You don't have access to this conversation."),
      findsOneWidget,
    );
    expect(find.text('Send'), findsNothing);
    expect(find.text('Choose template'), findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('320px keyboard keeps the composer visible without overflow', (
    t,
  ) async {
    _size(t, 320, 720);
    await t.pumpWidget(
      _wrap(
        CommThreadPage(messages: const [], hasMore: false, window: _open()),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    await t.tap(find.byType(EditableText).first);
    t.view.viewInsets = const FakeViewPadding(bottom: 260);
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('WhatsApp · Ravi Sharma'), findsOneWidget);
    expect(find.text('Send'), findsOneWidget);
    expect(t.getRect(find.text('Send')).bottom, lessThanOrEqualTo(461));
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('light and dark responsive matrix renders without overflow', (
    t,
  ) async {
    _size(t, 320, 720);
    const widths = <double>[320, 360, 390, 768, 1024, 1440];
    for (final mode in ThemeMode.values.where(
      (mode) => mode != ThemeMode.system,
    )) {
      for (final width in widths) {
        t.view.physicalSize = Size(
          width,
          width <= 390 ? 720 : (width == 768 ? 1024 : 900),
        );
        await t.pumpWidget(
          _wrap(
            CommThreadPage(
              messages: [_msg(CommStatus.delivered)],
              hasMore: false,
              window: _open(),
            ),
            themeMode: mode,
          ),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 300));

        expect(
          t.takeException(),
          isNull,
          reason: '${mode.name} mode at ${width.toInt()}px',
        );
        await t.pumpWidget(const SizedBox());
        await t.pump();
      }
    }
  });

  testWidgets('scrolled history exposes a working latest-message affordance', (
    t,
  ) async {
    _size(t, 360, 720);
    final now = DateTime.now();
    final messages = List<CommMessage>.generate(
      40,
      (i) => CommMessage(
        id: 'm$i',
        direction: i.isEven ? CommDirection.outbound : CommDirection.inbound,
        status: i.isEven ? CommStatus.delivered : CommStatus.received,
        createdAt: now.subtract(Duration(minutes: i)),
        content:
            'Conversation message $i with enough text to make history scroll.',
      ),
    );
    await t.pumpWidget(
      _wrap(
        CommThreadPage(messages: messages, hasMore: false, window: _open()),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    await t.drag(find.byType(ListView).last, const Offset(0, 360));
    await t.pump(const Duration(milliseconds: 100));
    final latest = find.byKey(const ValueKey('conversation-scroll-latest'));
    expect(latest, findsOneWidget);

    await t.tap(
      find.descendant(of: latest, matching: find.byType(FilledButton)),
    );
    await t.pump(const Duration(milliseconds: 350));
    await t.pump();
    expect(latest, findsNothing);
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('every status tick + a non-text inbound render without crashing', (
    t,
  ) async {
    _size(t, 900, 1600);
    await t.pumpWidget(
      _wrap(
        CommThreadPage(
          messages: [
            _msg(CommStatus.queued, content: 'q'),
            _msg(CommStatus.sent, content: 's'),
            _msg(CommStatus.delivered, content: 'd'),
            _msg(CommStatus.read, content: 'r'),
            _msg(CommStatus.failed, content: 'f'),
            _msg(CommStatus.blocked, content: 'b'),
            _msg(CommStatus.unknown, content: 'u'),
            _msg(
              CommStatus.received,
              dir: CommDirection.inbound,
              content: '',
              type: 'image',
            ),
          ],
          hasMore: false,
          window: _open(),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('Not delivered'), findsOneWidget); // the failed tick
    expect(
      find.text('Photo'),
      findsOneWidget,
    ); // non-text inbound → labelled, never blank
    // the four promotable statuses render DISTINCT ticks (not just "no crash")
    expect(find.byIcon(Icons.access_time_rounded), findsOneWidget); // queued
    expect(
      find.byIcon(Icons.done_rounded),
      findsOneWidget,
    ); // sent — single tick
    expect(
      find.byIcon(Icons.done_all_rounded),
      findsNWidgets(2),
    ); // delivered + read — double tick
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'send into a just-expired window → banner + switch to template mode (draft not dropped)',
    (t) async {
      _size(t, 900, 1600);
      final state = AppState();
      final notifApi = NotificationApi(_DummyClient());
      await t.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppState>.value(value: state),
            Provider<NotificationApi>.value(value: notifApi),
            ChangeNotifierProvider<NotificationsController>(
              create: (_) => NotificationsController(notifApi, state),
            ),
            ChangeNotifierProvider<ThemeController>(
              create: (_) => ThemeController.initial(),
            ),
            Provider<CustomerApi>.value(
              value: _WindowExpiredApi(
                CommThreadPage(
                  messages: const [],
                  hasMore: false,
                  window: _open(),
                ),
              ),
            ),
            Provider<WhatsAppTemplateApi>.value(
              value: _FakeTemplates(const [
                WhatsAppTemplate(
                  id: 't1',
                  name: 'order_update',
                  language: 'en',
                  category: 'UTILITY',
                  body: 'Your order is ready.',
                  status: WaTemplateStatus.approved,
                ),
              ]),
            ),
          ],
          child: MaterialApp(
            theme: buildAppTheme(),
            home: const ConversationPage(id: 'c1', name: 'Ravi Sharma'),
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      await t.enterText(
        find.byType(EditableText).first,
        'careful reply',
      ); // window open → free-form field present
      await t.pump();
      expect(find.text('Send'), findsOneWidget);

      await t.tap(find.text('Send'));
      await t.pump();
      await t.pump(
        const Duration(milliseconds: 400),
      ); // the 422 handler + async template load settle

      expect(
        find.textContaining('window just closed'),
        findsOneWidget,
      ); // explanatory banner
      expect(
        find.text('Choose template'),
        findsOneWidget,
      ); // composer switched to template mode
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'closed window → template composer ("Choose template" when one is approved)',
    (t) async {
      _size(t, 900, 1600);
      await t.pumpWidget(
        _wrap(
          CommThreadPage(
            messages: [
              _msg(
                CommStatus.received,
                dir: CommDirection.inbound,
                content: 'old msg',
              ),
            ],
            hasMore: false,
            window: _closed,
          ),
          templates: const [
            WhatsAppTemplate(
              id: 't1',
              name: 'order_update',
              language: 'en',
              category: 'UTILITY',
              body: 'Your order is ready.',
              status: WaTemplateStatus.approved,
            ),
          ],
        ),
      );
      await t.pump();
      await t.pump(
        const Duration(milliseconds: 300),
      ); // lazy template load (post-frame) settles

      expect(find.text('Send'), findsNothing); // NOT the free-form composer
      expect(find.text('Choose template'), findsOneWidget);
      expect(t.takeException(), isNull);
      await t.pumpWidget(const SizedBox());
    },
  );

  // ── the thread gutter, one per band (`D-395`) ──────────────────────────────
  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 20, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets('the conversation thread takes the ${band.gutter} gutter on '
        '${band.name}', (t) async {
      _size(t, band.width, 1000);
      await t.pumpWidget(
        _wrap(
          CommThreadPage(
            messages: [_msg(CommStatus.read, content: 'Sent reply')],
            hasMore: false,
          ),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 120));

      // `600:19752` pads 28/20/28/16, `66:1292` pads 20/20/20/16 and `63:683`
      // pads 16/14/16/10 — a different top and bottom, which the symmetric 12
      // this used to carry could not express.
      final ListView thread = t.widget<ListView>(
        find.byKey(conversationThreadKey),
      );
      final EdgeInsets pad = thread.padding! as EdgeInsets;
      expect(pad.left, band.gutter);
      expect(pad.top, band.name == 'mobile' ? 14 : 20);
      expect(pad.bottom, band.name == 'mobile' ? 10 : 16);
      expect(t.takeException(), isNull);
    });
  }

  // ── G7 reflow sweep — SC 1.4.10 (reflow) + SC 1.4.4 (resize text) ──────────
  //
  // Every width in `G7.widths` (320 … 2560, with 599/600 and 1023/1024
  // straddling the band edges this page switches its gutter at) crossed with
  // text scale 1.0 and 1.3.
  //
  // textScale 2.0 IS DELIBERATELY NOT RUN HERE. The harness offers it in
  // `G7.textScales` and this pass does not exercise it — 200% text is out of
  // scope for this sweep, so a green run below says nothing whatsoever about
  // SC 1.4.4 at 200%. Stated here so the gap is visible rather than implied by
  // a passing test.
  const g7Scales = <double>[1.0, 1.3];

  // A plausible window height for each width, so the sweep is not silently made
  // easy by giving a 320px phone 900px of vertical room.
  double heightFor(double width) =>
      width <= 390 ? 720 : (width <= 834 ? 1024 : 900);

  /// Pumps [build] at every width x scale and records — never throws on — each
  /// overflow, so one run names every bad combination instead of the first.
  Future<void> sweep(
    WidgetTester t,
    G7Report report, {
    required String label,
    required Widget Function(double scale) build,
  }) async {
    for (final width in G7.widths) {
      for (final scale in g7Scales) {
        t.view.physicalSize = Size(width, heightFor(width));
        await t.pumpWidget(build(scale));
        await t.pump(); // the fake fetch resolves
        await t.pump(
          const Duration(milliseconds: 400),
        ); // entrance + the post-frame lazy template load settle
        final boom = t.takeException();
        report.check(
          boom == null,
          '$label: overflow at ${width.toInt()}px, textScale $scale — $boom',
        );
        // Tear the tree down: cancels the page's 30s/12s tickers (otherwise the
        // binding fails at teardown with "A Timer is still pending") AND gives
        // the next iteration fresh RenderFlex instances, which matters because
        // a RenderFlex reports its overflow only once per instance.
        await t.pumpWidget(const SizedBox());
        await t.pump();
      }
    }
  }

  testWidgets(
    'G7 reflow: open window, populated thread, every width x 1.0/1.3',
    (t) async {
      _size(t, 320, 720);
      final thread = _g7OpenThread();

      final report = G7Report();
      await sweep(
        t,
        report,
        label: 'conversation (open window)',
        build: (scale) => _wrap(thread, textScale: scale),
      );
      expect(report.passed, isTrue, reason: report.toString());
    },
  );

  testWidgets('G7 reflow: closed window template composer, every width x '
      '1.0/1.3', (t) async {
    _size(t, 320, 720);
    final thread = CommThreadPage(
      messages: [
        _msg(
          CommStatus.received,
          dir: CommDirection.inbound,
          content: 'Can you send the invoice?',
        ),
      ],
      hasMore: false,
      window: _closed,
    );

    final report = G7Report();
    await sweep(
      t,
      report,
      label: 'conversation (closed window)',
      build: (scale) => _wrap(
        thread,
        textScale: scale,
        templates: const [
          WhatsAppTemplate(
            id: 't1',
            name: 'order_update',
            language: 'en',
            category: 'UTILITY',
            body: 'Your order is ready.',
            status: WaTemplateStatus.approved,
          ),
        ],
      ),
    );
    expect(report.passed, isTrue, reason: report.toString());
  });
}
