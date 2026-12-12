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
import 'package:anvatrix_crm/widgets/app_table_header_filter.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/in_memory_windowed_list.dart';

// Render smoke for the unified Webhooks hub: the [Incoming | Outgoing] toggle renders,
// both embedded directions mount without exception, and toggling reveals the other side.
// Timed pump()s (BrandLoadingView animates → never pumpAndSettle).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeLeadWebhooksApi extends LeadWebhooksApi {
  _FakeLeadWebhooksApi({this.webhooks = const []}) : super(_DummyClient());

  final List<LeadWebhook> webhooks;

  @override
  Future<
    ({List<LeadWebhook> webhooks, bool notMigrated, bool encryptionConfigured})
  >
  list() async =>
      (webhooks: webhooks, notMigrated: false, encryptionConfigured: true);

  @override
  Future<LeadWebhookSecret> create({String? name}) async => LeadWebhookSecret(
    webhook: LeadWebhook(
      id: 'created-1',
      publicKey: 'created-key',
      url: 'https://example.test/v1/inbound/created-key',
      name: name?.isNotEmpty == true ? name! : 'Incoming webhook',
      hasSecret: true,
      requireSignature: false,
      fieldMap: const {},
      isActive: true,
      deliveryCount: 0,
    ),
    signingSecret: 'secret-shown-once',
  );
}

List<LeadWebhook> _leadWebhooks(int count) => [
  for (var index = 0; index < count; index++)
    LeadWebhook(
      id: 'incoming-$index',
      publicKey: 'public-$index',
      url: 'https://example.test/v1/inbound/public-$index',
      name: 'Inbound $index',
      hasSecret: true,
      requireSignature: index.isEven,
      fieldMap: const {},
      isActive: true,
      deliveryCount: index,
    ),
];

List<LeadWebhook> _filterableLeadWebhooks() {
  final now = DateTime.now();
  LeadWebhook webhook(
    String id, {
    required String name,
    required bool requireSignature,
    required bool isActive,
    DateTime? lastReceivedAt,
  }) => LeadWebhook(
    id: id,
    publicKey: 'public-$id',
    url: 'https://example.test/v1/inbound/public-$id',
    name: name,
    hasSecret: true,
    requireSignature: requireSignature,
    fieldMap: const {},
    isActive: isActive,
    deliveryCount: 1,
    lastReceivedAt: lastReceivedAt,
  );

  return [
    webhook(
      'recent-required-active',
      name: 'Recent required active',
      requireSignature: true,
      isActive: true,
      lastReceivedAt: now.subtract(const Duration(hours: 2)),
    ),
    webhook(
      'week-optional-paused',
      name: 'Three days optional paused',
      requireSignature: false,
      isActive: false,
      lastReceivedAt: now.subtract(const Duration(days: 3)),
    ),
    webhook(
      'month-optional-active',
      name: 'Ten days optional active',
      requireSignature: false,
      isActive: true,
      lastReceivedAt: now.subtract(const Duration(days: 10)),
    ),
    webhook(
      'old-required-paused',
      name: 'Forty days required paused',
      requireSignature: true,
      isActive: false,
      lastReceivedAt: now.subtract(const Duration(days: 40)),
    ),
    webhook(
      'never-required-active',
      name: 'Never received required active',
      requireSignature: true,
      isActive: true,
    ),
  ];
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

/// No-network notifications controller (the real one fires a dio poll + timer).
class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

/// The hub is an admin surface, so a realistic fixture is a signed-in admin.
/// [isCrmUser] drives whether the Incoming (lead) half is visible at all: incoming
/// webhooks receive LEADS and joined the CRM boundary in D-008, while outbound
/// events span asset/attendance/user/task and stay open to an HR-only admin.
Widget _host({
  List<LeadWebhook> webhooks = const [],
  bool isCrmUser = true,
  String role = 'admin',
}) {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: 'u1',
      tenantId: 't1',
      role: role,
      name: 'Tester',
      isCrmUser: isCrmUser,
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
      Provider<LeadWebhooksApi>.value(
        value: _FakeLeadWebhooksApi(webhooks: webhooks),
      ),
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

void _size(WidgetTester t, double w, double h) {
  t.view.physicalSize = Size(w, h);
  t.view.devicePixelRatio = 1.0;
  addTearDown(() {
    t.view.resetPhysicalSize();
    t.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('hub shows the direction toggle and lands on Incoming', (
    t,
  ) async {
    _size(t, 1100, 1400);
    await t.pumpWidget(_host());
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('Incoming'), findsWidgets); // toggle segment
    expect(find.text('Outgoing'), findsWidgets); // toggle segment
    expect(
      find.text('New webhook'),
      findsWidgets,
    ); // incoming side mounted its CTA
    expect(t.takeException(), isNull);
  });

  testWidgets('incoming registry uses an atomic attached table at 1024+', (
    t,
  ) async {
    _size(t, 1100, 1400);
    await t.pumpWidget(_host(webhooks: _leadWebhooks(2)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byType(DataTable), findsOneWidget);
    expect(find.text('NAME'), findsOneWidget);
    expect(find.text('WEBHOOK URL'), findsOneWidget);
    expect(find.text('RECEIVED'), findsOneWidget);
    expect(find.text('SIGNED REQUEST'), findsOneWidget);
    expect(find.text('STATUS'), findsOneWidget);
    expect(find.byTooltip('Copy webhook URL'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets('incoming desktop headers expose only the three useful filters', (
    t,
  ) async {
    _size(t, 1100, 1600);
    await t.pumpWidget(_host(webhooks: _filterableLeadWebhooks()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byTooltip('Last received filter'), findsOneWidget);
    expect(find.byTooltip('Signed request filter'), findsOneWidget);
    expect(find.byTooltip('Status filter'), findsOneWidget);
    expect(find.byTooltip('Action filter'), findsNothing);

    final filters = t
        .widgetList<AppTableHeaderFilter>(find.byType(AppTableHeaderFilter))
        .map((header) => header.filter)
        .toList();
    expect(filters.map((filter) => filter.label), [
      'Last received',
      'Signed request',
      'Status',
    ]);
    expect(filters.first.options.map((option) => option.label), [
      'Last 24 hours',
      '1 to 7 days ago',
      '8 to 30 days ago',
      'More than 30 days ago',
      'Never received',
    ]);
    expect(filters[1].options.map((option) => option.label), [
      'Required',
      'Optional',
    ]);
    expect(filters[2].options.map((option) => option.label), [
      'Active',
      'Paused',
    ]);
    expect(t.takeException(), isNull);
  });

  testWidgets('incoming local filters reset paging and constrain full rows', (
    t,
  ) async {
    _size(t, 1100, 1600);
    await t.pumpWidget(_host(webhooks: _filterableLeadWebhooks()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    FilterSpec filter(String label) => t
        .widgetList<AppTableHeaderFilter>(find.byType(AppTableHeaderFilter))
        .map((header) => header.filter)
        .singleWhere((candidate) => candidate.label == label);

    filter('Last received').onChanged('last_7d');
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Three days optional paused'), findsOneWidget);
    expect(find.text('Recent required active'), findsNothing);
    expect(find.text('Ten days optional active'), findsNothing);

    filter('Last received').onChanged(null);
    filter('Signed request').onChanged('required');
    filter('Status').onChanged('paused');
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Forty days required paused'), findsOneWidget);
    expect(find.text('Recent required active'), findsNothing);
    expect(find.text('Three days optional paused'), findsNothing);
    expect(find.text('Never received required active'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('incoming compact registry reuses one exact FilterFab set', (
    t,
  ) async {
    _size(t, 360, 900);
    await t.pumpWidget(_host(webhooks: _leadWebhooks(1)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byType(FilterFab), findsOneWidget);
    final fab = t.widget<FilterFab>(find.byType(FilterFab));
    expect(fab.filters.map((filter) => filter.label), [
      'Last received',
      'Signed request',
      'Status',
    ]);

    fab.filters
        .singleWhere((filter) => filter.label == 'Status')
        .onChanged('paused');
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('No matching inbound webhooks'), findsOneWidget);
    expect(find.text('Clear filters'), findsOneWidget);

    await t.ensureVisible(find.text('Clear filters'));
    await t.pumpAndSettle();
    await t.tap(find.text('Clear filters'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Inbound 0'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('incoming registry no-results can clear search', (t) async {
    _size(t, 1100, 1400);
    await t.pumpWidget(_host(webhooks: _leadWebhooks(1)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    await t.enterText(find.byType(TextField).last, 'missing');
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('No matching inbound webhooks'), findsOneWidget);
    await t.tap(find.text('Clear search'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(find.text('Inbound 0'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('toggling to Outgoing reveals the outbound description', (
    t,
  ) async {
    _size(t, 1100, 1600);
    await t.pumpWidget(_host());
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    final outgoingToggle = find.byIcon(Icons.north_east_rounded);
    expect(outgoingToggle, findsOneWidget);
    await t.tap(outgoingToggle);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    final outboundSearch = t.widget<AppSearchField>(
      find.byType(AppSearchField),
    );
    expect(outboundSearch.hintText, 'Search outbound webhooks');
    expect(find.text('No webhooks yet'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('hub does not overflow at 360px', (t) async {
    _size(t, 360, 800);
    await t.pumpWidget(_host(webhooks: _leadWebhooks(51)));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Incoming'), findsWidgets);
    expect(find.byType(DataTable), findsNothing);
    final registry = t.widget<InMemoryWindowedListView<LeadWebhook>>(
      find.byType(InMemoryWindowedListView<LeadWebhook>),
    );
    expect(registry.pageSize, 50);
    expect(registry.items, hasLength(51));
    expect(t.takeException(), isNull);
  });

  testWidgets('new-webhook consent keeps Create above the keyboard', (t) async {
    _size(t, 360, 640);
    addTearDown(t.view.resetViewInsets);
    await t.pumpWidget(_host());
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    final newWebhook = find.byTooltip('New webhook');
    await t.ensureVisible(newWebhook);
    await t.pump(const Duration(milliseconds: 100));
    await t.tap(newWebhook);
    await t.pump(const Duration(milliseconds: 300));
    await t.tap(find.byType(EditableText).last);
    t.view.viewInsets = const FakeViewPadding(bottom: 260);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    final media = MediaQuery.of(t.element(find.byType(WebhooksPage)));
    expect(
      t.getRect(find.text('Create')).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );
    expect(find.byType(SingleChildScrollView), findsWidgets);

    t.view.resetViewInsets();
    await t.pump();
    await t.pump(const Duration(milliseconds: 250));
    await t.tap(find.byType(Checkbox).last);
    await t.pump();
    await t.tap(find.text('Create'));
    await t.pump(const Duration(milliseconds: 350));

    expect(find.text('Webhook created'), findsOneWidget);
    expect(find.text('Signing secret (HMAC)'), findsOneWidget);
    expect(find.text('secret-shown-once'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(t.takeException(), isNull);
  });

  // D-008: incoming webhooks receive LEADS, so they sit inside the CRM boundary.
  // Outbound events span asset/attendance/user/task, so they do not — an HR-only
  // admin keeps the Outgoing half and must never be shown an Incoming tab that
  // would bounce them.
  testWidgets('an HR-only admin gets Outgoing only, with no toggle', (t) async {
    _size(t, 1100, 1400);
    await t.pumpWidget(_host(isCrmUser: false));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('Incoming'), findsNothing);
    expect(
      find.text('Outgoing'),
      findsNothing,
      reason: 'one option is not a choice',
    );
    expect(
      find.textContaining('attendance, assets, people and tasks'),
      findsOneWidget,
      reason: 'the copy must not call these CRM events when they are not',
    );
    expect(t.takeException(), isNull);
  });

  testWidgets('a CRM admin still gets both directions', (t) async {
    _size(t, 1100, 1400);
    await t.pumpWidget(_host(isCrmUser: true));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.text('Incoming'), findsWidgets);
    expect(find.text('Outgoing'), findsWidgets);
    expect(t.takeException(), isNull);
  });
}
