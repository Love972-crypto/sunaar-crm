import 'package:anvatrix_crm/core/theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:dio/dio.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/models/notification_item.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/notifications_panel.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';

/// A NotificationApi that returns a canned page + count — no network. Lets the
/// panel/controller render real lifecycles without a backend.
class _FakeNotificationApi extends NotificationApi {
  _FakeNotificationApi(
    super.client, {
    this.page = const NotificationPage(items: [], page: 1, limit: 25, total: 0),
  });

  final NotificationPage page;

  @override
  Future<NotificationPage> list({
    bool? unread,
    int page = 1,
    int limit = 25,
  }) async => this.page;
  @override
  Future<int> unreadCount() async => page.total;
  @override
  Future<void> markRead(int id) async {}
  @override
  Future<void> markAllRead() async {}
}

class _FailingNotificationApi extends NotificationApi {
  _FailingNotificationApi(super.client, this.error);

  final DioException error;
  int unreadCalls = 0;

  @override
  Future<int> unreadCount() async {
    unreadCalls++;
    throw error;
  }
}

/// Like [_FakeNotificationApi] but records which ids were marked read, so a tap
/// test can assert the optimistic mark-read actually fired.
class _RecordingNotificationApi extends _FakeNotificationApi {
  _RecordingNotificationApi(super.client, {super.page});

  final List<int> markReadCalls = [];

  @override
  Future<void> markRead(int id) async => markReadCalls.add(id);
}

DioException _connectionRefused() => DioException(
  requestOptions: RequestOptions(path: '/v1/notifications/unread-count'),
  type: DioExceptionType.connectionError,
  error: 'connection refused',
);

DioException _unauthorized() => DioException(
  requestOptions: RequestOptions(path: '/v1/notifications/unread-count'),
  response: Response(
    requestOptions: RequestOptions(path: '/v1/notifications/unread-count'),
    statusCode: 401,
    data: const {'error': 'unauthorized'},
  ),
  type: DioExceptionType.badResponse,
);

AppState _authedState() {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'me',
      tenantId: 't1',
      role: 'admin',
      name: 'Tester',
      email: 'tester@anvatrix.org',
    ),
    accessToken: 'access',
    refreshToken: 'refresh',
  );
  return state;
}

NotificationItem _n({
  int id = 1,
  String type = 'customer.sla_breach',
  String title = 'SLA breached',
  String? body = 'A lead is past its SLA',
  bool read = false,
}) => NotificationItem(
  id: id,
  eventType: type,
  title: title,
  body: body,
  deepLink: 'anvatrix://customers/c$id',
  priority: 'HIGH',
  readAt: read ? DateTime.now() : null,
  createdAt: DateTime.now().subtract(const Duration(minutes: 5)),
);

void main() {
  // dpr=1.0 so logical == physical (default test dpr is 3.0).
  void useSize(WidgetTester tester, Size size) {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Widget host(_FakeNotificationApi api) {
    // Unauthenticated AppState → the controller's 45s poll Timer never starts,
    // so there is no "Timer still pending" teardown failure.
    final appState = AppState();
    final controller = NotificationsController(api, appState);
    addTearDown(controller.dispose);
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppState>.value(value: appState),
        Provider<NotificationApi>.value(value: api),
        ChangeNotifierProvider<NotificationsController>.value(
          value: controller,
        ),
      ],
      // The panel was adopted into the design system (D-033), so it needs a
      // theme carrying AnvTokens. `context.anv` throws rather than guessing a
      // mode, which is what caught this.
      child: MaterialApp(
        theme: buildLightTheme(),
        home: const NotificationsPanel(),
      ),
    );
  }

  testWidgets('panel opens + loads WITHOUT a "setState during build" crash', (
    tester,
  ) async {
    useSize(tester, const Size(520, 900));
    final api = _FakeNotificationApi(
      ApiClient(AppState()),
      page: NotificationPage(
        items: [
          _n(id: 1),
          _n(id: 2, type: 'task.due_now', title: 'Task due now'),
        ],
        page: 1,
        limit: 25,
        total: 2,
      ),
    );
    await tester.pumpWidget(host(api));
    // The deferred load() fires on the post-frame callback — pump it through.
    await tester.pump(); // first frame (must NOT throw setState-during-build)
    await tester.pump(); // post-frame load() → notifyListeners
    await tester.pump(const Duration(milliseconds: 50)); // resolve list future

    expect(
      tester.takeException(),
      isNull,
      reason: 'panel open must not throw (setState-during-build regression)',
    );
    expect(find.text('Notifications'), findsOneWidget);
    expect(find.text('SLA breached'), findsOneWidget);
    expect(find.text('Task due now'), findsOneWidget);
  });

  testWidgets('empty state renders (no blank screen)', (tester) async {
    useSize(tester, const Size(520, 900));
    final api = _FakeNotificationApi(ApiClient(AppState())); // empty page
    await tester.pumpWidget(host(api));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(tester.takeException(), isNull);
    expect(find.text('No notifications yet'), findsOneWidget);
  });

  testWidgets('unread polling backs off when the backend is offline', (
    tester,
  ) async {
    final appState = _authedState();
    final api = _FailingNotificationApi(
      ApiClient(AppState()),
      _connectionRefused(),
    );
    final controller = NotificationsController(api, appState);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(api.unreadCalls, 1);

    await controller.refreshUnread();
    await controller.refreshUnread();
    expect(
      api.unreadCalls,
      1,
      reason: 'connection-refused should enter cooldown, not spam polling',
    );
    controller.dispose();
  });

  testWidgets('unread polling clears a dead session on 401', (tester) async {
    final appState = _authedState();
    final api = _FailingNotificationApi(ApiClient(AppState()), _unauthorized());
    final controller = NotificationsController(api, appState);

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));

    expect(api.unreadCalls, 1);
    expect(appState.isAuthenticated, isFalse);
    await controller.refreshUnread();
    expect(api.unreadCalls, 1);
    controller.dispose();
  });

  testWidgets('long title/body does not overflow at narrow + wide widths', (
    tester,
  ) async {
    final longApi = _FakeNotificationApi(
      ApiClient(AppState()),
      page: NotificationPage(
        items: [
          _n(
            title:
                'A very very long notification title that should ellipsize and never overflow the card horizontally',
            body:
                'An equally long body line describing the SLA breach in exhaustive detail so it must wrap to two lines and then ellipsize cleanly without painting past the edge',
          ),
        ],
        page: 1,
        limit: 25,
        total: 1,
      ),
    );
    for (final w in [432.0, 1100.0]) {
      useSize(tester, Size(w, 900));
      await tester.pumpWidget(host(longApi));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull, reason: 'overflow at width $w');
    }
  });

  testWidgets('tap a row → marks it read AND deep-links to the target page', (
    tester,
  ) async {
    useSize(tester, const Size(520, 900));
    final api = _RecordingNotificationApi(
      ApiClient(AppState()),
      // _n(id: 7) builds deepLink 'anvatrix://customers/c7' → routeForDeepLink →
      // '/app/leads/c7'. type lead.assigned also exercises that icon arm.
      page: NotificationPage(
        items: [_n(id: 7, type: 'lead.assigned', title: 'New lead assigned')],
        page: 1,
        limit: 25,
        total: 1,
      ),
    );
    final controller = NotificationsController(api, AppState());
    addTearDown(controller.dispose);

    final router = GoRouter(
      initialLocation: '/home',
      routes: [
        GoRoute(
          path: '/home',
          builder: (_, _) => Scaffold(
            body: Builder(
              builder: (ctx) => Center(
                child: TextButton(
                  onPressed: () => ctx.push('/panel'),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
        // Pushed (not the initial location) so the panel's tap-handler
        // Navigator.pop() — which closes the real side-sheet route — is valid here.
        GoRoute(path: '/panel', builder: (_, _) => const NotificationsPanel()),
        GoRoute(
          path: '/app/leads/:id',
          builder: (_, st) =>
              Scaffold(body: Text('LEAD ${st.pathParameters['id']}')),
        ),
      ],
    );

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          Provider<NotificationApi>.value(value: api),
          ChangeNotifierProvider<NotificationsController>.value(
            value: controller,
          ),
        ],
        child: MaterialApp.router(
          theme: buildLightTheme(),
          routerConfig: router,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('open'));
    await tester.pump(); // start the push
    await tester.pump(const Duration(milliseconds: 400)); // settle the push
    await tester.pump(); // post-frame load()
    await tester.pump(
      const Duration(milliseconds: 50),
    ); // resolve the canned page
    expect(find.text('New lead assigned'), findsOneWidget);

    await tester.tap(find.text('New lead assigned'));
    await tester.pump(); // optimistic mark-read + pop sheet + go
    await tester.pump(const Duration(milliseconds: 400)); // settle navigation

    expect(
      find.text('LEAD c7'),
      findsOneWidget,
      reason: 'tapping the row must deep-link to /app/leads/c7',
    );
    expect(
      api.markReadCalls,
      contains(7),
      reason: 'tapping an unread row must mark it read',
    );
  });
}
