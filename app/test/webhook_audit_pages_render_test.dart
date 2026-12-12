import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/pages/app/audit_log_page.dart';
import 'package:anvatrix_crm/pages/app/webhook_deliveries_page.dart';
import 'package:anvatrix_crm/pages/app/webhook_subscriptions_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/audit_log_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/webhook_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_button.dart';
import 'package:anvatrix_crm/widgets/app_paged_data_table.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/app_side_sheet.dart';
import 'package:anvatrix_crm/widgets/app_table_pagination_footer.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';

// Day 136/137/139 — render smoke for the outbound-webhook + audit-log admin pages (list/empty
// states render without exception). Timed pump()s (BrandLoadingView animates → never pumpAndSettle).

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeWebhookApi extends WebhookApi {
  _FakeWebhookApi({
    this.subs = const [],
    this.deliveries = const [],
    this.nextBefore,
    this.deliveryTotal,
  }) : super(_DummyClient());
  final List<WebhookSubscription> subs;
  final List<String> eventTypes = const ['customer.created', 'task.completed'];
  final List<WebhookDelivery> deliveries;
  final String? nextBefore;
  final int? deliveryTotal;
  int? requestedDeliveryPage;
  int? requestedDeliveryLimit;
  String? requestedDeliveryStatus;
  String? requestedDeliveryEventType;
  String? requestedDeliveryHttpStatus;
  DateTime? requestedDeliveryCreatedFrom;
  DateTime? requestedDeliveryCreatedTo;
  String? requestedDeliveryErrorState;

  @override
  Future<
    ({
      List<WebhookSubscription> subscriptions,
      List<String> eventTypes,
      bool encryptionConfigured,
    })
  >
  listSubscriptions() async =>
      (subscriptions: subs, eventTypes: eventTypes, encryptionConfigured: true);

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
  }) async {
    requestedDeliveryStatus = status;
    requestedDeliveryEventType = eventType;
    requestedDeliveryHttpStatus = httpStatus;
    requestedDeliveryCreatedFrom = createdFrom;
    requestedDeliveryCreatedTo = createdTo;
    requestedDeliveryErrorState = errorState;
    return (deliveries: deliveries, nextBefore: nextBefore);
  }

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
  }) async {
    requestedDeliveryPage = page;
    requestedDeliveryLimit = limit;
    requestedDeliveryStatus = status;
    requestedDeliveryEventType = eventType;
    requestedDeliveryHttpStatus = httpStatus;
    requestedDeliveryCreatedFrom = createdFrom;
    requestedDeliveryCreatedTo = createdTo;
    requestedDeliveryErrorState = errorState;
    return PagedResult<WebhookDelivery>(
      deliveries,
      deliveryTotal ?? deliveries.length,
    );
  }

  @override
  Future<List<String>> listDeliveryEventTypes() async => eventTypes;

  @override
  Future<WebhookDelivery> getDelivery(String id) async => deliveries.first;

  @override
  Future<WebhookSubscriptionSecret> createSubscription({
    required String url,
    required List<String> eventTypes,
    String? name,
  }) async => WebhookSubscriptionSecret(
    subscription: WebhookSubscription(
      id: 'created-subscription',
      name: name?.isNotEmpty == true ? name! : 'Outbound webhook',
      webhookUrl: url,
      eventTypes: eventTypes,
      isActive: true,
      hasSecret: true,
    ),
    signingSecret: 'outbound-secret-shown-once',
  );
}

class _FakeAuditApi extends AuditLogApi {
  _FakeAuditApi({this.entries = const [], this.nextCursor, this.total})
    : super(_DummyClient());
  final List<AuditLogEntry> entries;
  final String? nextCursor;
  final int? total;
  int? requestedPage;
  int? requestedLimit;
  @override
  Future<({List<AuditLogEntry> entries, String? nextCursor})> list({
    AuditLogFilters? filters,
    String? cursor,
    int limit = 50,
  }) async => (entries: entries, nextCursor: nextCursor);

  @override
  Future<PagedResult<AuditLogEntry>> listPage({
    AuditLogFilters? filters,
    required int page,
    required int limit,
  }) async {
    requestedPage = page;
    requestedLimit = limit;
    return PagedResult<AuditLogEntry>(entries, total ?? entries.length);
  }
}

Widget _wrap(
  Widget page, {
  WebhookApi? webhookApi,
  AuditLogApi? auditApi,
  bool dark = false,
}) {
  final state = AppState();
  final notifApi = NotificationApi(_DummyClient());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      Provider<WebhookApi>.value(value: webhookApi ?? _FakeWebhookApi()),
      Provider<AuditLogApi>.value(value: auditApi ?? _FakeAuditApi()),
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
      darkTheme: buildDarkTheme(),
      themeMode: dark ? ThemeMode.dark : ThemeMode.light,
      home: page,
    ),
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

WebhookSubscription _sub() => const WebhookSubscription(
  id: '1',
  name: 'Orders service',
  webhookUrl: 'https://x.test/hook',
  eventTypes: ['customer.created'],
  isActive: true,
  hasSecret: true,
);
WebhookSubscription _windowSub(int index) => WebhookSubscription(
  id: 'window-$index',
  name: 'Webhook endpoint $index',
  webhookUrl: 'https://x.test/hook/$index',
  eventTypes: const ['customer.created'],
  isActive: true,
  hasSecret: true,
);
WebhookDelivery _del() => const WebhookDelivery(
  id: '10',
  eventType: 'customer.created',
  status: 'delivered',
  retryCount: 1,
  responseStatus: 200,
  requestBody: '{"customer":"C-10"}',
  responseBody: '{"accepted":true}',
);
AuditLogEntry _entry() => AuditLogEntry(
  id: 'e1',
  eventType: 'customer.created',
  entityType: 'customer',
  source: 'human',
  actorName: 'Ravi Kumar',
  occurredAt: DateTime(2026, 6, 26, 10, 0),
);

void main() {
  for (final dark in [false, true]) {
    for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
      testWidgets('subscriptions use ${width >= 1024 ? 'table' : 'cards'} at '
          '${width.toInt()} in ${dark ? 'dark' : 'light'} mode', (t) async {
        _size(t, width, 1100);
        await t.pumpWidget(
          _wrap(
            const WebhookSubscriptionsPage(),
            webhookApi: _FakeWebhookApi(subs: [_sub()]),
            dark: dark,
          ),
        );
        await t.pump();
        await t.pump(const Duration(milliseconds: 350));

        expect(
          find.byType(DataTable),
          width >= 1024 ? findsOneWidget : findsNothing,
        );
        expect(find.text('Orders service'), findsOneWidget);
        if (width >= 1024) {
          final registry = t.widget<AppPagedDataTable<WebhookSubscription>>(
            find.byType(AppPagedDataTable<WebhookSubscription>),
          );
          expect(registry.columnFilters.keys, [2, 3, 4, 5]);
          expect(registry.columnFilters[2]!.label, 'Events');
          expect(registry.columnFilters[3]!.label, 'Last delivery');
          expect(registry.columnFilters[4]!.label, 'Secret');
          expect(registry.columnFilters[5]!.label, 'Status');
        } else {
          final fab = t.widget<FilterFab>(find.byType(FilterFab));
          expect(fab.filters.map((filter) => filter.label), [
            'Events',
            'Last delivery',
            'Secret',
            'Status',
          ]);
        }
        expect(t.takeException(), isNull);
      });

      testWidgets(
        'delivery ledger uses ${width >= 1024 ? 'an exact paged table' : 'cards'} at '
        '${width.toInt()} in ${dark ? 'dark' : 'light'} mode',
        (t) async {
          _size(t, width, 1100);
          final api = _FakeWebhookApi(
            deliveries: [_del()],
            nextBefore: 'cursor-1',
          );
          await t.pumpWidget(
            _wrap(const WebhookDeliveriesPage(), webhookApi: api, dark: dark),
          );
          await t.pump();
          await t.pump(const Duration(milliseconds: 350));

          expect(
            find.byType(DataTable),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          if (width >= 1024) {
            expect(
              find.byType(AppPagedDataTable<WebhookDelivery>),
              findsOneWidget,
            );
            expect(find.byType(AppTablePaginationFooter), findsOneWidget);
            expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
            expect(find.text('Page 1'), findsOneWidget);
            expect(find.text('1 loaded'), findsNothing);
            expect(find.text('Load next 50'), findsNothing);
            expect(api.requestedDeliveryPage, 1);
            expect(api.requestedDeliveryLimit, 50);
            final registry = t.widget<AppPagedDataTable<WebhookDelivery>>(
              find.byType(AppPagedDataTable<WebhookDelivery>),
            );
            expect(registry.columnFilters.keys, [0, 1, 2, 4, 6]);
            expect(
              registry.columnFilters.values.map((filter) => filter.label),
              ['Event', 'Status', 'HTTP status', 'Created', 'Error'],
            );
          } else {
            expect(find.byType(AppTablePaginationFooter), findsNothing);
            expect(api.requestedDeliveryPage, isNull);
            final fab = t.widget<FilterFab>(find.byType(FilterFab));
            expect(fab.filters.map((filter) => filter.label), [
              'Event',
              'Status',
              'HTTP status',
              'Created',
              'Error',
            ]);
          }
          expect(find.text('customer.created'), findsWidgets);
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets(
    'delivery filters use the authoritative catalog and forward one exact scope',
    (t) async {
      _size(t, 1024, 1100);
      final api = _FakeWebhookApi(deliveries: [_del()]);
      await t.pumpWidget(_wrap(const WebhookDeliveriesPage(), webhookApi: api));
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));

      final registry = t.widget<AppPagedDataTable<WebhookDelivery>>(
        find.byType(AppPagedDataTable<WebhookDelivery>),
      );
      final filters = registry.columnFilters;
      expect(
        filters[0]!.options.map((option) => option.value),
        containsAll(['customer.created', 'task.completed']),
      );
      expect(
        filters[0]!.options.map((option) => option.value),
        contains('task.completed'),
        reason: 'event options must not come from the visible delivery row',
      );

      filters[0]!.onChanged('task.completed');
      filters[1]!.onChanged('dead');
      filters[2]!.onChanged('5xx');
      filters[4]!.onChanged('today');
      filters[6]!.onChanged('has_error');
      await t.pump();
      await t.pump(const Duration(milliseconds: 350));

      expect(api.requestedDeliveryEventType, 'task.completed');
      expect(api.requestedDeliveryStatus, 'dead');
      expect(api.requestedDeliveryHttpStatus, '5xx');
      expect(api.requestedDeliveryCreatedFrom, isNotNull);
      expect(api.requestedDeliveryCreatedTo, isNotNull);
      expect(api.requestedDeliveryErrorState, 'has_error');
      expect(api.requestedDeliveryPage, 1);
      expect(api.requestedDeliveryLimit, 50);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('subscription event and secret filters use the full registry', (
    t,
  ) async {
    _size(t, 1024, 1100);
    final api = _FakeWebhookApi(
      subs: const [
        WebhookSubscription(
          id: 'customer-hook',
          name: 'Customer hook',
          webhookUrl: 'https://x.test/customer',
          eventTypes: ['customer.created'],
          isActive: true,
          hasSecret: true,
        ),
        WebhookSubscription(
          id: 'task-hook',
          name: 'Task hook',
          webhookUrl: 'https://x.test/task',
          eventTypes: ['task.completed'],
          isActive: false,
          hasSecret: false,
        ),
      ],
    );
    await t.pumpWidget(
      _wrap(const WebhookSubscriptionsPage(), webhookApi: api),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));

    var registry = t.widget<AppPagedDataTable<WebhookSubscription>>(
      find.byType(AppPagedDataTable<WebhookSubscription>),
    );
    registry.columnFilters[2]!.onChanged('task.completed');
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    expect(find.text('Task hook'), findsOneWidget);
    expect(find.text('Customer hook'), findsNothing);

    registry = t.widget<AppPagedDataTable<WebhookSubscription>>(
      find.byType(AppPagedDataTable<WebhookSubscription>),
    );
    registry.columnFilters[4]!.onChanged('missing');
    await t.pump();
    await t.pump(const Duration(milliseconds: 80));
    expect(find.text('Task hook'), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  for (final dark in [false, true]) {
    for (final width in [320.0, 360.0, 390.0, 768.0, 1023.0, 1024.0, 1440.0]) {
      testWidgets(
        'audit log uses ${width >= 1024 ? 'an exact paged table' : 'cards'} at '
        '${width.toInt()} in ${dark ? 'dark' : 'light'} mode',
        (t) async {
          _size(t, width, 1200);
          final api = _FakeAuditApi(
            entries: [_entry()],
            nextCursor: 'cursor-1',
          );
          await t.pumpWidget(
            _wrap(const AuditLogPage(), auditApi: api, dark: dark),
          );
          await t.pump();
          await t.pump(const Duration(milliseconds: 350));

          expect(
            find.byType(DataTable),
            width >= 1024 ? findsOneWidget : findsNothing,
          );
          if (width >= 1024) {
            expect(
              find.byType(AppPagedDataTable<AuditLogEntry>),
              findsOneWidget,
            );
            expect(find.byType(AppTablePaginationFooter), findsOneWidget);
            expect(find.text('Total pages: 1 | Records: 1'), findsOneWidget);
            expect(find.text('Page 1'), findsOneWidget);
            expect(find.text('1 loaded'), findsNothing);
            expect(find.text('Load next 50'), findsNothing);
            expect(api.requestedPage, 1);
            expect(api.requestedLimit, 50);
            expect(find.text('ACTION'), findsOneWidget);
            expect(find.byTooltip('Export CSV'), findsOneWidget);
            final filters = t
                .widgetList<AppSearchableSelect<String?>>(
                  find.byType(AppSearchableSelect<String?>),
                )
                .where((filter) => filter.tableHeaderTrigger);
            expect(filters, hasLength(4));
            expect(find.byTooltip('Action filter'), findsOneWidget);
          } else {
            expect(find.byType(AppTablePaginationFooter), findsNothing);
            expect(api.requestedPage, isNull);
          }
          expect(find.text('customer.created'), findsWidgets);
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  testWidgets('desktop delivery and audit empty tables keep zero footers', (
    t,
  ) async {
    _size(t, 1024, 1000);
    final deliveryApi = _FakeWebhookApi(deliveryTotal: 0);
    await t.pumpWidget(
      _wrap(const WebhookDeliveriesPage(), webhookApi: deliveryApi),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byType(AppPagedDataTable<WebhookDelivery>), findsOneWidget);
    expect(find.text('No deliveries yet'), findsOneWidget);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(deliveryApi.requestedDeliveryPage, 1);
    expect(deliveryApi.requestedDeliveryLimit, 50);
    expect(t.takeException(), isNull);

    final auditApi = _FakeAuditApi(total: 0);
    await t.pumpWidget(_wrap(const AuditLogPage(), auditApi: auditApi));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byType(AppPagedDataTable<AuditLogEntry>), findsOneWidget);
    expect(find.text('No activity yet'), findsOneWidget);
    expect(find.byType(AppTablePaginationFooter), findsOneWidget);
    expect(find.text('Total pages: 1 | Records: 0'), findsOneWidget);
    expect(find.text('Page 1'), findsOneWidget);
    expect(auditApi.requestedPage, 1);
    expect(auditApi.requestedLimit, 50);
    expect(t.takeException(), isNull);
  });

  testWidgets('subscriptions: empty state + New webhook CTA', (t) async {
    _size(t, 420, 1200);
    await t.pumpWidget(_wrap(const WebhookSubscriptionsPage()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No webhooks yet'), findsOneWidget);
    expect(find.text('New webhook'), findsWidgets);
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'subscription form side sheet is keyboard-safe and preserves typed create',
    (t) async {
      _size(t, 360, 1100);
      addTearDown(t.view.resetViewInsets);
      final api = _FakeWebhookApi();
      await t.pumpWidget(
        _wrap(const WebhookSubscriptionsPage(), webhookApi: api),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));

      // On a phone the header's create action is icon-only, so the labelled
      // CTA this taps is the EMPTY STATE's action, near the end of the
      // scrolling registry. The mobile nav overlays the last ~72px of that
      // scroll viewport, and ensureVisible aligns a target flush with the
      // viewport edge — i.e. behind the nav. Scroll the registry to its end
      // instead (the drag clamps at max extent); its bottom padding reserves
      // the floating-Filters/nav clearance, so the button lands well clear.
      final newWebhook = find.widgetWithText(AppButton, 'New webhook').first;
      await t.drag(
        find.byKey(webhookSubscriptionsBodyKey),
        const Offset(0, -400),
      );
      await t.pump();
      await t.tap(newWebhook);
      await t.pump(const Duration(milliseconds: 300));
      expect(find.byType(AppSideSheetScaffold), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);

      t.view.physicalSize = const Size(360, 640);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final sheetFields = find.descendant(
        of: find.byType(AppSideSheetScaffold),
        matching: find.byType(EditableText),
      );
      await t.tap(sheetFields.first);
      t.view.viewInsets = const FakeViewPadding(bottom: 260);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      final media = MediaQuery.of(
        t.element(find.byType(WebhookSubscriptionsPage)),
      );
      expect(
        t.getRect(find.text('Create')).bottom,
        lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
      );

      t.view.resetViewInsets();
      await t.pump();
      await t.pump(const Duration(milliseconds: 250));
      await t.enterText(sheetFields.at(1), 'https://x.test/new');
      await t.tap(find.byType(Checkbox).first);
      await t.pump();
      await t.tap(find.text('Create'));
      await t.pump(const Duration(milliseconds: 350));

      expect(find.text('Webhook created'), findsOneWidget);
      expect(find.text('Signing secret'), findsOneWidget);
      expect(find.text('outbound-secret-shown-once'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'subscriptions: renders a subscription card with its event chip',
    (t) async {
      _size(t, 420, 1600);
      await t.pumpWidget(
        _wrap(
          const WebhookSubscriptionsPage(),
          webhookApi: _FakeWebhookApi(subs: [_sub()]),
        ),
      );
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Orders service'), findsOneWidget);
      expect(
        find.text('customer.created'),
        findsWidgets,
      ); // the subscribed-event chip

      await t.tap(find.byType(Switch));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Pause this webhook?'), findsOneWidget);
      expect(find.widgetWithText(AppButton, 'Pause'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('compact webhook registry reveals subscriptions 50 at a time', (
    t,
  ) async {
    _size(t, 390, 1100);
    await t.pumpWidget(
      _wrap(
        const WebhookSubscriptionsPage(),
        webhookApi: _FakeWebhookApi(
          subs: List.generate(51, (index) => _windowSub(index + 1)),
        ),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));

    expect(find.text('Webhook endpoint 51'), findsNothing);
    final scrollable = find.descendant(
      of: find.byKey(const ValueKey('in-memory-window-list-view')),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Scrollable &&
            widget.physics is AlwaysScrollableScrollPhysics,
      ),
    );
    expect(scrollable, findsOneWidget);
    await t.scrollUntilVisible(
      find.byKey(const ValueKey('in-memory-window-load-more')),
      2400,
      scrollable: scrollable,
    );
    await t.tap(find.byKey(const ValueKey('in-memory-window-load-more')));
    await t.pump();
    await t.scrollUntilVisible(
      find.text('Webhook endpoint 51'),
      800,
      scrollable: scrollable,
    );

    expect(find.text('Webhook endpoint 51'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('deliveries: empty state', (t) async {
    _size(t, 420, 1000);
    await t.pumpWidget(_wrap(const WebhookDeliveriesPage()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('No deliveries yet'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('deliveries: renders a delivery card with status + replay', (
    t,
  ) async {
    _size(t, 420, 1200);
    await t.pumpWidget(
      _wrap(
        const WebhookDeliveriesPage(),
        webhookApi: _FakeWebhookApi(deliveries: [_del()]),
      ),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Delivered'), findsWidgets); // status badge
    expect(find.text('customer.created'), findsWidgets); // the event type

    await t.tap(find.byTooltip('View request / response'));
    await t.pump(const Duration(milliseconds: 350));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(find.byType(AppSideSheetScaffold), findsOneWidget);
    expect(find.text('REQUEST BODY (SIGNED)'), findsOneWidget);
    expect(find.text('{"customer":"C-10"}'), findsOneWidget);
    expect(find.text('{"accepted":true}'), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('audit log: renders an entry row + the export control', (
    t,
  ) async {
    _size(t, 420, 1200);
    await t.pumpWidget(
      _wrap(const AuditLogPage(), auditApi: _FakeAuditApi(entries: [_entry()])),
    );
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('customer.created'), findsWidgets);
    expect(find.textContaining('Ravi Kumar'), findsOneWidget);
    expect(find.byIcon(Icons.download_rounded), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('audit back is shown only for the CRM hub source', (t) async {
    _size(t, 390, 900);
    await t.pumpWidget(_wrap(const AuditLogPage()));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(find.byTooltip('Back'), findsNothing);

    await t.pumpWidget(_wrap(const AuditLogPage(activeNav: 'crm-settings')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 350));
    expect(find.byTooltip('Back'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
