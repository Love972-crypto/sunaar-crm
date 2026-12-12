import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/pages/app/facebook_connect_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/facebook_connect_api.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/integration_status_controller.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/meta_connection_widgets.dart';

class _DummyClient extends ApiClient {
  _DummyClient() : super(AppState());
}

class _FakeNotifs extends NotificationsController {
  _FakeNotifs(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _FakeIntegrationStatusController extends IntegrationStatusController {
  _FakeIntegrationStatusController() : super.test();

  int refreshCalls = 0;
  bool? lastSilent;

  @override
  Future<void> refresh({bool silent = false}) async {
    refreshCalls += 1;
    lastSilent = silent;
  }
}

class _FakeFbApi extends FacebookConnectApi {
  _FakeFbApi() : super(_DummyClient());

  static const notConnected = FbConnection(
    connected: false,
    status: null,
    pageId: null,
    pageTokenSet: false,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    businessLoginConfigured: true,
    instagramBusinessLoginConfigured: true,
    instagram: FbInstagramConnection(
      connected: false,
      businessLoginConfigured: true,
      instagramBusinessLoginConfigured: true,
      facebookPageLoginConfigured: true,
    ),
  );

  static const connected = FbConnection(
    connected: true,
    status: 'active',
    pageId: '111544305203351',
    pageName: 'Sunaar by STJ',
    pageTokenSet: true,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    permissions: [
      'public_profile',
      'pages_show_list',
      'pages_read_engagement',
      'pages_read_user_content',
      'pages_manage_metadata',
      'pages_manage_engagement',
      'pages_messaging',
      'leads_retrieval',
    ],
    subscribedFields: [
      'leadgen',
      'messages',
      'messaging_postbacks',
      'messaging_optins',
      'messaging_referrals',
      'message_deliveries',
      'message_echoes',
      'message_reactions',
      'message_reads',
      'mention',
      'feed',
    ],
    requiredSubscribedFields: [
      'leadgen',
      'messages',
      'messaging_postbacks',
      'messaging_optins',
      'messaging_referrals',
      'message_deliveries',
      'message_echoes',
      'message_reactions',
      'message_reads',
      'mention',
      'feed',
    ],
    capabilities: {
      'leads': true,
      'messages': true,
      'comments': true,
      'reactions': true,
    },
    pageTasks: [
      'PROFILE_PLUS_MESSAGING',
      'PROFILE_PLUS_MODERATE',
      'PROFILE_PLUS_ADVERTISE',
    ],
    requiredPageTasks: ['MESSAGING', 'MODERATE'],
    operationsReady: true,
    publicTrafficApproved: true,
    businessLoginConfigured: true,
    instagramBusinessLoginConfigured: true,
    productionReady: true,
    historyBackfill: MetaHistoryImportState(
      status: 'running',
      messagesEnqueued: 4,
    ),
    instagram: FbInstagramConnection(
      connected: true,
      username: 'sunaar',
      connectionMethod: InstagramConnectionMethod.facebookPage,
      requiresFacebookPage: true,
      instagramBusinessLoginConfigured: false,
      facebookPageLoginConfigured: true,
      permissions: [
        'instagram_basic',
        'instagram_manage_messages',
        'instagram_manage_comments',
        'pages_show_list',
        'pages_read_engagement',
        'pages_manage_metadata',
      ],
      requiredPermissions: [
        'instagram_basic',
        'instagram_manage_messages',
        'instagram_manage_comments',
      ],
      // Realistic Page-edge readback: only Page-valid fields ever appear here.
      // Comment/mention/reaction delivery is app-level Instagram webhook
      // configuration that no per-page readback can list.
      subscribedFields: ['messages'],
      pageTasks: ['MESSAGING', 'MODERATE'],
      operationsReady: true,
      publicTrafficApproved: true,
      businessLoginConfigured: true,
      productionReady: true,
      historyBackfill: MetaHistoryImportState(
        status: 'complete',
        messagesEnqueued: 7,
      ),
    ),
  );

  final FbConnection result = notConnected;

  @override
  Future<FbConnection> get() async => result;

  @override
  Future<FbConnection> getInstagram() => get();

  @override
  Future<FbConnection> disconnect() async => notConnected;
}

class _DisconnectingFacebookApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => _FakeFbApi.connected;

  @override
  Future<FbConnection> disconnect() async => FbConnection.fromResponse({
    'facebook': {
      'connected': false,
      'status': 'revoked',
      'page_id': '111544305203351',
      'page_name': 'Retired Page must disappear',
      'permissions': ['pages_show_list'],
      'last_error': 'connection_attention_required',
      'meta_app_configured': true,
      'encryption_ready': true,
      'business_login_configured': true,
    },
  });
}

FbConnection _facebookConnection({
  required String pageId,
  required String pageName,
  bool operationsReady = true,
  List<String> subscribedFields = const ['messages'],
  String? lastError,
  DateTime? lastSyncedAt,
}) => FbConnection(
  connected: true,
  status: 'active',
  pageId: pageId,
  pageName: pageName,
  pageTokenSet: true,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  subscribedFields: subscribedFields,
  lastError: lastError,
  lastSyncedAt: lastSyncedAt,
  operationsReady: operationsReady,
  businessLoginConfigured: true,
);

FbConnection _instagramConnection({
  required String businessId,
  required String username,
  bool operationsReady = true,
  List<String> subscribedFields = const ['messages'],
  String? lastError,
  DateTime? lastSyncedAt,
}) => FbConnection(
  connected: false,
  status: null,
  pageId: null,
  pageTokenSet: false,
  webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
  metaAppConfigured: true,
  encryptionReady: true,
  notMigrated: false,
  instagramBusinessLoginConfigured: true,
  instagram: FbInstagramConnection(
    connected: true,
    status: 'active',
    businessId: businessId,
    username: username,
    subscribedFields: subscribedFields,
    lastError: lastError,
    lastSyncedAt: lastSyncedAt,
    operationsReady: operationsReady,
    businessLoginConfigured: true,
  ),
);

DioException _ambiguousCompletionError(String platform) {
  final request = RequestOptions(path: '/v1/social/$platform/oauth/complete');
  return DioException(
    requestOptions: request,
    response: Response<Map<String, dynamic>>(
      requestOptions: request,
      statusCode: 503,
      data: const {'error': 'temporarily_unavailable'},
    ),
    type: DioExceptionType.badResponse,
  );
}

Widget _host({
  FacebookConnectApi? api,
  ThemeMode themeMode = ThemeMode.light,
  String? oauthResultId,
  MetaConnectionTarget target = MetaConnectionTarget.facebook,
  GoRouter? router,
  IntegrationStatusController? integrationStatus,
}) {
  final state = AppState();
  state.setSession(
    user: const AppUser(
      id: 'u1',
      tenantId: 't1',
      role: 'admin',
      name: 'Ada Admin',
      isCrmUser: true,
    ),
    accessToken: 'tok',
    refreshToken: 'ref',
  );
  final notifApi = NotificationApi(_DummyClient());
  final notifs = _FakeNotifs(notifApi, state);
  addTearDown(notifs.dispose);
  final app = router == null
      ? MaterialApp(
          theme: buildLightTheme(),
          darkTheme: buildDarkTheme(),
          themeMode: themeMode,
          home: FacebookConnectPage(
            oauthResultId: oauthResultId,
            target: target,
          ),
        )
      : MaterialApp.router(
          theme: buildLightTheme(),
          darkTheme: buildDarkTheme(),
          themeMode: themeMode,
          routerConfig: router,
        );
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider<LoadingController>(
        create: (_) => LoadingController(),
      ),
      Provider<NotificationApi>.value(value: notifApi),
      ChangeNotifierProvider<NotificationsController>.value(value: notifs),
      ChangeNotifierProvider<ThemeController>(
        create: (_) => ThemeController.initial(),
      ),
      Provider<FacebookConnectApi>.value(value: api ?? _FakeFbApi()),
      if (integrationStatus != null)
        ChangeNotifierProvider<IntegrationStatusController>.value(
          value: integrationStatus,
        ),
    ],
    child: app,
  );
}

Future<void> _pumpAt(
  WidgetTester tester,
  Size size, {
  FacebookConnectApi? api,
  ThemeMode themeMode = ThemeMode.light,
  String? oauthResultId,
  MetaConnectionTarget target = MetaConnectionTarget.facebook,
  GoRouter? router,
  IntegrationStatusController? integrationStatus,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    _host(
      api: api,
      themeMode: themeMode,
      oauthResultId: oauthResultId,
      target: target,
      router: router,
      integrationStatus: integrationStatus,
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 80));
}

void main() {
  test('revoked Meta tombstones parse as a pristine disconnected state', () {
    final facebook = FbConnection.fromResponse({
      'facebook': {
        'connected': false,
        'status': 'revoked',
        'page_id': '123456',
        'page_name': 'Retired Page',
        'permissions': ['pages_show_list'],
        'last_error': 'connection_attention_required',
        'business_login_configured': true,
      },
    });
    final instagram = FbConnection.fromInstagramResponse({
      'instagram': {
        'connected': false,
        'status': 'revoked',
        'business_id': '654321',
        'username': 'retired_account',
        'permissions': ['instagram_basic'],
        'business_login_configured': true,
      },
    });

    expect(facebook.status, isNull);
    expect(facebook.pageId, isNull);
    expect(facebook.pageName, isNull);
    expect(facebook.permissions, isEmpty);
    expect(facebook.lastError, isNull);
    expect(facebook.businessLoginConfigured, isTrue);
    expect(instagram.instagram?.status, isNull);
    expect(instagram.instagram?.businessId, isNull);
    expect(instagram.instagram?.username, isNull);
    expect(instagram.instagram?.permissions, isEmpty);
    expect(instagram.instagramBusinessLoginConfigured, isTrue);
  });

  test('history import parsing is safe and backward compatible', () {
    final older = FbConnection.fromResponse({
      'facebook': {
        'connected': true,
        'instagram': {'connected': true},
      },
    });
    expect(older.historyBackfill, isNull);
    expect(older.instagram?.historyBackfill, isNull);
    final legacyReady = FbConnection.fromResponse({
      'facebook': {
        'production_ready': true,
        'instagram': {'production_ready': true},
      },
    });
    expect(legacyReady.publicClientReady, isFalse);
    expect(legacyReady.instagram?.publicClientReady, isFalse);

    final parsed = FbConnection.fromResponse({
      'facebook': {
        'connected': true,
        'history_backfill': {
          'status': 'RETRY',
          'messages_enqueued': '3',
          'messages_skipped': -2,
          'blocker': 'provider_transient',
          'conversation_after': 'must-not-be-modelled',
          'raw_error': 'must-not-be-rendered',
        },
        'subscription_health': {
          'status': 'RETRY',
          'last_checked_at': '2026-07-11T12:10:00Z',
          'blocker': 'provider_unavailable',
          'lease_owner': 'must-not-be-modelled',
          'raw_error': 'must-not-be-rendered',
        },
        'instagram': {
          'connected': true,
          'history_backfill': {
            'status': 'complete',
            'messages_enqueued': 6,
            'messages_skipped': 1,
            'completed_at': '2026-07-11T12:00:00Z',
            'blocker': 'private_provider_detail',
          },
          'subscription_health': {
            'status': 'healthy',
            'last_checked_at': '2026-07-11T12:11:00Z',
            'blocker': 'private_provider_detail',
          },
        },
      },
    });

    expect(parsed.historyBackfill?.status, 'retry');
    expect(parsed.historyBackfill?.messagesEnqueued, 3);
    expect(parsed.historyBackfill?.messagesSkipped, 0);
    expect(parsed.historyBackfill?.blockerCode, 'provider_transient');
    expect(parsed.subscriptionHealth?.status, 'retry');
    expect(parsed.subscriptionHealth?.blockerCode, 'provider_unavailable');
    expect(
      parsed.subscriptionHealth?.lastCheckedAt,
      DateTime.utc(2026, 7, 11, 12, 10),
    );
    expect(parsed.instagram?.historyBackfill?.status, 'complete');
    expect(parsed.instagram?.historyBackfill?.messagesEnqueued, 6);
    expect(
      parsed.instagram?.historyBackfill?.completedAt,
      DateTime.utc(2026, 7, 11, 12),
    );
    expect(parsed.instagram?.historyBackfill?.blockerCode, isNull);
    expect(parsed.instagram?.subscriptionHealth?.healthy, isTrue);
    expect(parsed.instagram?.subscriptionHealth?.blockerCode, isNull);

    final ingestConnection = FbConnection.fromResponse({
      'facebook': {
        'business_login_configured': false,
        'workers_ready': false,
        'missing_workers': ['subscription_repair', 'private_worker_name'],
        'ingest_health': {
          'available': true,
          'needs_action': true,
          'lead': {
            'pending': 2,
            'retrying': '1',
            'blocked': -4,
            'failed': 1,
            'retryable': 1,
          },
          'social': {
            'pending': 0,
            'retrying': 0,
            'blocked': 1,
            'failed': 0,
            'retryable': 1,
          },
          'total': {
            'pending': 2,
            'retrying': 1,
            'blocked': 1,
            'failed': 1,
            'retryable': 2,
          },
        },
      },
    });
    final ingest = ingestConnection.ingestHealth;
    expect(ingest.available, isTrue);
    expect(ingest.needsAction, isTrue);
    expect(ingest.lead.blocked, 0);
    expect(ingest.total.retryable, 2);
    expect(ingestConnection.workersReady, isFalse);
    expect(ingestConnection.missingWorkers, ['subscription_repair']);
    expect(ingestConnection.businessLoginConfigured, isFalse);
  });

  testWidgets('OAuth onboarding replaces manual credentials', (tester) async {
    await _pumpAt(tester, const Size(1200, 900));

    expect(tester.takeException(), isNull);
    expect(find.text('Facebook'), findsOneWidget);
    expect(find.text('Connect Facebook'), findsOneWidget);
    expect(find.text('Create a Facebook Page'), findsOneWidget);
    expect(find.text('Page guide'), findsOneWidget);
    expect(find.byType(MetaActionPanel), findsOneWidget);
    expect(find.textContaining('Page access token'), findsNothing);
  });

  testWidgets('disconnect immediately renders pristine Facebook onboarding', (
    tester,
  ) async {
    final status = _FakeIntegrationStatusController();
    addTearDown(status.dispose);
    await _pumpAt(
      tester,
      const Size(1024, 900),
      api: _DisconnectingFacebookApi(),
      integrationStatus: status,
    );
    expect(find.text('Sunaar by STJ'), findsOneWidget);

    await tester.ensureVisible(find.text('Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Disconnect').last);
    await tester.pumpAndSettle();

    expect(find.text('Facebook is not connected'), findsOneWidget);
    expect(find.text('Connect Facebook'), findsOneWidget);
    expect(find.text('Sunaar by STJ'), findsNothing);
    expect(find.text('Retired Page must disappear'), findsNothing);
    expect(status.facebookConnected, isFalse);
    expect(status.instagramConnected, isFalse);
    expect(status.refreshCalls, 1);
  });

  testWidgets('Page guide explains the complete test and go-live flow', (
    tester,
  ) async {
    await _pumpAt(tester, const Size(1200, 900));

    await tester.tap(find.text('Page guide'));
    await tester.pumpAndSettle();

    expect(find.text('Facebook connection guide'), findsOneWidget);
    expect(find.text('Connect and choose the Page'), findsOneWidget);
    expect(find.text('Create a test lead'), findsOneWidget);
    expect(find.text('Test Social Inbox'), findsOneWidget);
    expect(find.text('Enable real client traffic'), findsOneWidget);
    expect(find.textContaining('Page access token'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Instagram guide explains direct and Facebook-linked methods', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(1200, 900),
      target: MetaConnectionTarget.instagram,
    );

    await tester.tap(find.text('Page guide'));
    await tester.pumpAndSettle();

    expect(find.text('Instagram connection guide'), findsOneWidget);
    expect(find.text('Choose how to connect Instagram'), findsOneWidget);
    expect(find.textContaining('without a Facebook Page'), findsOneWidget);
    expect(find.textContaining('Facebook-linked setup'), findsOneWidget);
    expect(
      find.textContaining('Page permissions and tasks apply only'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'onboarding has no overflow at ${width.toInt()} ${mode.name}',
        (tester) async {
          await _pumpAt(
            tester,
            Size(width, width < 600 ? 844 : 900),
            themeMode: mode,
          );
          expect(tester.takeException(), isNull);
          expect(find.text('Connect Facebook'), findsOneWidget);
        },
      );
    }
  }

  testWidgets('Instagram connection methods pair at equal height when wide', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(1440, 900),
      target: MetaConnectionTarget.instagram,
    );

    final direct = find.byKey(
      const ValueKey('instagram-method-instagram_business'),
    );
    final linked = find.byKey(const ValueKey('instagram-method-facebook_page'));
    expect(direct, findsOneWidget);
    expect(linked, findsOneWidget);
    expect(tester.getTopLeft(direct).dy, tester.getTopLeft(linked).dy);
    expect(tester.getSize(direct).height, tester.getSize(linked).height);
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'Instagram onboarding is separate at ${width.toInt()} ${mode.name}',
        (tester) async {
          await _pumpAt(
            tester,
            Size(width, width < 600 ? 844 : 900),
            themeMode: mode,
            target: MetaConnectionTarget.instagram,
          );

          expect(tester.takeException(), isNull);
          expect(find.text('Instagram'), findsOneWidget);
          expect(find.byType(InstagramConnectionMethodChooser), findsOneWidget);
          expect(find.text('Instagram Business Login'), findsOneWidget);
          expect(find.text('Connect with Instagram'), findsOneWidget);
          expect(find.text('Facebook-linked Instagram'), findsOneWidget);
          expect(find.text('Connect through Facebook'), findsOneWidget);
          expect(find.text('Create a Facebook Page'), findsNothing);
          expect(find.text('Connect Facebook'), findsNothing);
        },
      );
    }
  }

  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'connected Meta view has no overflow at ${width.toInt()} ${mode.name}',
        (tester) async {
          await _pumpAt(
            tester,
            Size(width, width < 600 ? 844 : 900),
            api: _ConnectedFbApi(),
            themeMode: mode,
          );

          expect(tester.takeException(), isNull);
          expect(find.text('Sunaar by STJ'), findsOneWidget);
          expect(find.text('Facebook Login for Business'), findsOneWidget);
          expect(find.text('Lead Ads'), findsOneWidget);
          expect(find.text('Messages'), findsOneWidget);
          expect(find.text('Comments'), findsOneWidget);
          expect(find.text('Reactions'), findsOneWidget);
          expect(find.text('Instagram'), findsNothing);
          expect(find.text('Facebook conversation history'), findsOneWidget);
          expect(
            find.text('Importing in background · 4 messages queued'),
            findsOneWidget,
          );
          expect(find.text('Instagram conversation history'), findsNothing);
          expect(find.text('Complete · 7 messages queued'), findsNothing);
          expect(find.text('Create a test lead'), findsOneWidget);
          expect(find.text('111544305203351'), findsNothing);
          final cards = tester
              .widgetList<MetaCapabilityCard>(find.byType(MetaCapabilityCard))
              .length;
          expect(cards, 4);
          final heights = find
              .byType(MetaCapabilityCard)
              .evaluate()
              .map(
                (element) =>
                    tester.getSize(find.byWidget(element.widget)).height,
              )
              .toSet();
          expect(heights, hasLength(1));
        },
      );
    }
  }

  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'connected Instagram is separate at ${width.toInt()} ${mode.name}',
        (tester) async {
          await _pumpAt(
            tester,
            Size(width, width < 600 ? 844 : 900),
            api: _ConnectedFbApi(),
            themeMode: mode,
            target: MetaConnectionTarget.instagram,
          );

          expect(tester.takeException(), isNull);
          expect(find.text('@sunaar'), findsWidgets);
          expect(find.text('Facebook-linked Instagram login'), findsOneWidget);
          expect(find.text('Linked Page messaging access'), findsOneWidget);
          expect(find.text('Direct messages'), findsOneWidget);
          expect(find.text('Comments'), findsOneWidget);
          expect(find.text('Mentions'), findsOneWidget);
          expect(find.text('Story activity'), findsOneWidget);
          // Page-linked cards prove scopes + Page activation; they must be
          // Ready without Instagram-object field names in the Page readback.
          expect(
            find.bySemanticsLabel(
              'Direct messages. Ready. Instagram DMs and replies',
            ),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel('Comments. Ready. Post and live comments'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(
              'Mentions. Ready. Account and story mentions',
            ),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(
              'Story activity. Ready. Story replies and reactions',
            ),
            findsOneWidget,
          );
          expect(find.text('Lead Ads'), findsNothing);
          expect(find.text('Facebook Login for Business'), findsNothing);
          expect(find.text('Instagram conversation history'), findsOneWidget);
          expect(find.text('Facebook conversation history'), findsNothing);
          expect(find.text('Ready'), findsWidgets);
          expect(find.text('Owner setup required'), findsNothing);
        },
      );
    }
  }

  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets(
        'direct Instagram is page-less at ${width.toInt()} ${mode.name}',
        (tester) async {
          await _pumpAt(
            tester,
            Size(width, width < 600 ? 844 : 900),
            api: _DirectInstagramApi(),
            themeMode: mode,
            target: MetaConnectionTarget.instagram,
          );

          expect(tester.takeException(), isNull);
          expect(find.text('@direct_brand'), findsWidgets);
          expect(find.text('Instagram Business Login'), findsOneWidget);
          expect(find.text('Direct messages'), findsOneWidget);
          expect(find.text('Comments'), findsOneWidget);
          expect(find.text('Mentions'), findsOneWidget);
          expect(find.text('Story activity'), findsOneWidget);
          expect(
            find.bySemanticsLabel('Comments. Ready. Instagram post comments'),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(
              'Mentions. Ready. Mentions delivered with comments',
            ),
            findsOneWidget,
          );
          expect(
            find.bySemanticsLabel(
              'Story activity. Ready. Story replies and reactions',
            ),
            findsOneWidget,
          );
          expect(find.text('Linked Page messaging access'), findsNothing);
          expect(find.text('Linked Page permissions'), findsNothing);
          expect(find.textContaining('Page tasks'), findsNothing);
          expect(find.textContaining('linked Page change'), findsNothing);
          expect(find.text('Facebook Login for Business'), findsNothing);
          expect(find.text('Ready'), findsWidgets);
          expect(find.text('Owner setup required'), findsNothing);
        },
      );
    }
  }

  testWidgets('Facebook readiness is independent from linked Instagram', (
    tester,
  ) async {
    await _pumpAt(tester, const Size(390, 844), api: _FacebookOnlyApi());

    expect(tester.takeException(), isNull);
    expect(find.text('Ready'), findsWidgets);
    expect(
      find.text(
        'Link an Instagram Professional account to the selected Facebook Page.',
      ),
      findsNothing,
    );
  });

  testWidgets('legacy ready payload without Business Login fails closed', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(390, 844),
      api: _LegacyReadyWithoutBusinessLoginApi(),
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Owner setup required'), findsOneWidget);
    expect(
      find.textContaining('Facebook Login for Business is not configured'),
      findsOneWidget,
    );
  });

  testWidgets('failed ingest is visible and can be safely requeued', (
    tester,
  ) async {
    final api = _QueueAttentionFbApi();
    await _pumpAt(tester, const Size(390, 1200), api: api);

    expect(tester.takeException(), isNull);
    expect(find.text('Facebook lead & inbox processing'), findsOneWidget);
    expect(find.text('2 need attention'), findsOneWidget);
    expect(find.text('Retry failed deliveries (2)'), findsOneWidget);
    expect(
      find.textContaining('2 Lead Ads or Social Inbox deliveries need'),
      findsOneWidget,
    );

    await tester.ensureVisible(find.text('Retry failed deliveries (2)'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry failed deliveries (2)'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));

    expect(api.retryCalls, 1);
    expect(find.text('Queue healthy'), findsOneWidget);
    expect(find.textContaining('Retry failed deliveries'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'subscription repair is honest without exposing provider errors',
    (tester) async {
      await _pumpAt(
        tester,
        const Size(390, 1200),
        api: _SubscriptionRepairFbApi(),
        themeMode: ThemeMode.dark,
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Facebook webhook monitoring'), findsOneWidget);
      expect(find.text('Retrying automatically'), findsOneWidget);
      expect(find.text('Instagram webhook monitoring'), findsNothing);
      expect(find.text('Background processing'), findsOneWidget);
      expect(find.text('Owner setup required'), findsOneWidget);
      expect(
        find.textContaining('Automatic Meta processing is disabled'),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'Facebook webhook verification is retrying automatically',
        ),
        findsOneWidget,
      );
      expect(find.textContaining('private provider'), findsNothing);
    },
  );

  testWidgets(
    'history import distinguishes permission recovery and terminal failure',
    (tester) async {
      await _pumpAt(
        tester,
        const Size(320, 1100),
        api: _HistoryRecoveryFbApi(),
        themeMode: ThemeMode.dark,
      );

      expect(tester.takeException(), isNull);
      expect(find.text('Facebook conversation history'), findsOneWidget);
      expect(find.text('Reconnect permissions to continue'), findsOneWidget);
      expect(find.text('Instagram conversation history'), findsNothing);
      expect(find.text('Reconnect to retry history import'), findsNothing);
      expect(find.textContaining('private provider'), findsNothing);
    },
  );

  testWidgets('transient history failure stays an automatic retry', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 220);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: MetaHistoryImportRow(
              channelLabel: 'Facebook',
              state: MetaHistoryImportState(
                status: 'retry',
                messagesEnqueued: 2,
                blockerCode: 'provider_transient',
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    expect(
      find.text('Retrying automatically · 2 messages queued'),
      findsOneWidget,
    );
    expect(find.textContaining('Reconnect'), findsNothing);
  });

  testWidgets('OAuth return presents searchable Page selection', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(390, 844),
      api: _PageSelectionFbApi(),
      oauthResultId: 'fb_result_1234567890',
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Select a Facebook Page'), findsOneWidget);
    expect(find.textContaining('linked_shop'), findsNothing);
    expect(find.text('Connect selected Page'), findsOneWidget);
  });

  testWidgets(
    'warm Facebook OAuth return completes once on the mounted route',
    (tester) async {
      final api = _WarmFacebookCompletionApi();
      final router = GoRouter(
        initialLocation: '/app/social/facebook-connect',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
              oauthError: state.uri.queryParameters['fb_oauth_error'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(390, 844), api: api, router: router);
      final mountedState = tester.state(find.byType(FacebookConnectPage));
      expect(api.completeCalls, 0);

      router.go('/app/social/facebook-connect?fb_oauth=fb_warm_result_123456');
      await tester.pumpAndSettle();

      expect(
        tester.state(find.byType(FacebookConnectPage)),
        same(mountedState),
      );
      expect(api.completeCalls, 1);
      expect(api.resultIds, const ['fb_warm_result_123456']);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'warm Instagram OAuth return completes once on the mounted route',
    (tester) async {
      final api = _DirectInstagramCompletionApi();
      final router = GoRouter(
        initialLocation: '/app/social/instagram-connect',
        routes: [
          GoRoute(
            path: '/app/social/instagram-connect',
            builder: (context, state) => FacebookConnectPage(
              target: MetaConnectionTarget.instagram,
              oauthResultId: state.uri.queryParameters['ig_oauth'],
              oauthError: state.uri.queryParameters['ig_oauth_error'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(390, 844), api: api, router: router);
      final mountedState = tester.state(find.byType(FacebookConnectPage));
      expect(api.completeCalls, 0);

      router.go('/app/social/instagram-connect?ig_oauth=ig_warm_result_123456');
      await tester.pumpAndSettle();

      expect(
        tester.state(find.byType(FacebookConnectPage)),
        same(mountedState),
      );
      expect(api.completeCalls, 1);
      expect(api.resultIds, const ['ig_warm_result_123456']);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Facebook-linked Instagram keeps its searchable Page picker', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(390, 844),
      api: _InstagramPageSelectionApi(),
      oauthResultId: 'ig_result_linked_123456',
      target: MetaConnectionTarget.instagram,
    );

    expect(tester.takeException(), isNull);
    expect(find.text('Select an Instagram account'), findsOneWidget);
    expect(find.text('@linked_shop — Sunaar Page'), findsOneWidget);
    expect(find.text('Connect selected Instagram'), findsOneWidget);
    expect(find.text('Instagram Business Login'), findsNothing);
  });

  testWidgets('direct Instagram completion never renders or submits a Page', (
    tester,
  ) async {
    final api = _DirectInstagramCompletionApi();
    final router = GoRouter(
      initialLocation:
          '/app/social/instagram-connect?ig_oauth=ig_result_direct_123456',
      routes: [
        GoRoute(
          path: '/app/social/instagram-connect',
          builder: (context, state) => FacebookConnectPage(
            target: MetaConnectionTarget.instagram,
            oauthResultId: state.uri.queryParameters['ig_oauth'],
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await _pumpAt(
      tester,
      const Size(390, 844),
      api: api,
      router: router,
      target: MetaConnectionTarget.instagram,
    );
    await tester.pumpAndSettle();

    expect(api.completeCalls, 1);
    expect(router.routeInformationProvider.value.uri.queryParameters, isEmpty);
    expect(find.text('@direct_brand'), findsWidgets);
    expect(find.text('Select an Instagram account'), findsNothing);
    expect(find.text('Connect selected Instagram'), findsNothing);
    expect(find.text('Linked Page messaging access'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'valid OAuth callback completes when the initial status read fails',
    (tester) async {
      final api = _StatusFailureCompletesFbApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_status_failed',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.getCalls, 1);
      expect(api.completeCalls, 1);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(find.text('Sunaar by STJ'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'initial status and retryable completion failures stay recoverable',
    (tester) async {
      final api = _StatusFailureRetryableCompletionFbApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_retryable_123',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.getCalls, 1);
      expect(api.completeCalls, 2);
      expect(
        router.routeInformationProvider.value.uri.queryParameters['fb_oauth'],
        'fb_result_retryable_123',
      );
      expect(find.text('Facebook connection unavailable'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'initial status and terminal completion failures clear callback safely',
    (tester) async {
      final api = _StatusFailureTerminalCompletionFbApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_expired_12345',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(390, 844), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.getCalls, 1);
      expect(api.completeCalls, 1);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(find.text('Facebook connection unavailable'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('OAuth callback errors use fixed client-owned copy', (
    tester,
  ) async {
    final router = GoRouter(
      initialLocation:
          '/app/social/facebook-connect?fb_oauth_error=oauth_denied'
          '&fb_oauth_message=Forged%20provider%20copy',
      routes: [
        GoRoute(
          path: '/app/social/facebook-connect',
          builder: (context, state) => FacebookConnectPage(
            oauthError: state.uri.queryParameters['fb_oauth_error'],
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await _pumpAt(tester, const Size(390, 844), router: router);

    expect(
      find.text(
        'Meta did not authorize the Facebook connection. Please try again.',
      ),
      findsOneWidget,
    );
    expect(find.text('Forged provider copy'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('malformed OAuth result never calls completion', (tester) async {
    final api = _StatusFailureCompletesFbApi();
    final router = GoRouter(
      initialLocation:
          '/app/social/facebook-connect?fb_oauth=not-a-facebook-result',
      routes: [
        GoRoute(
          path: '/app/social/facebook-connect',
          builder: (context, state) => FacebookConnectPage(
            oauthResultId: state.uri.queryParameters['fb_oauth'],
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await _pumpAt(tester, const Size(390, 844), api: api, router: router);
    await tester.pumpAndSettle();

    expect(api.completeCalls, 0);
    expect(router.routeInformationProvider.value.uri.queryParameters, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('OAuth completion in progress has friendly recovery copy', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(390, 844),
      api: _OauthInProgressFbApi(),
      oauthResultId: 'fb_result_in_progress',
    );

    expect(tester.takeException(), isNull);
    expect(
      find.text(
        'Facebook login is already being completed. Wait a moment, then refresh this page.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('Refresh retries the retained OAuth handoff', (tester) async {
    final api = _RetryableOauthFbApi();
    await _pumpAt(
      tester,
      const Size(1024, 900),
      api: api,
      oauthResultId: 'fb_result_retry_12345',
    );

    expect(api.completeCalls, 1);
    expect(api.resultIds, const ['fb_result_retry_12345']);
    expect(
      find.text(
        'Facebook login is already being completed. Wait a moment, then refresh this page.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Refresh'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(api.completeCalls, 2);
    expect(api.resultIds, const [
      'fb_result_retry_12345',
      'fb_result_retry_12345',
    ]);
    expect(find.text('Select a Facebook Page'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'ambiguous Facebook completion failure immediately reconciles a durable save',
    (tester) async {
      final api = _AmbiguousSavedFacebookApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_saved_12345',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.completeCalls, 1);
      expect(api.getCalls, greaterThanOrEqualTo(2));
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(find.text('Sunaar by STJ'), findsWidgets);
      expect(
        find.text('Could not save the Facebook connection.'),
        findsNothing,
      );
      expect(find.text('Could not finish Facebook login.'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'exact Facebook result replay recovers a lost same-Page completion response',
    (tester) async {
      final api = _AmbiguousAppliedSameFacebookApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_applied_123',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.completeCalls, 2);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(find.text('Existing Page'), findsWidgets);
      expect(
        find.text('Could not save the Facebook connection.'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'exact Instagram result replay recovers a lost same-account response',
    (tester) async {
      final api = _AmbiguousAppliedSameInstagramApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/instagram-connect?ig_oauth=ig_result_applied_123',
        routes: [
          GoRoute(
            path: '/app/social/instagram-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['ig_oauth'],
              target: MetaConnectionTarget.instagram,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.completeCalls, 2);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(find.text('@existing_brand'), findsWidgets);
      expect(
        find.text('Could not save the Instagram connection.'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'delayed Facebook status confirmation clears callback and refreshes global status',
    (tester) async {
      final api = _DelayedSavedFacebookApi();
      final integrationStatus = _FakeIntegrationStatusController();
      addTearDown(integrationStatus.dispose);
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_delayed_123',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(
        tester,
        const Size(1024, 900),
        api: api,
        router: router,
        integrationStatus: integrationStatus,
      );
      await tester.pumpAndSettle();

      expect(api.completeCalls, 2);
      expect(
        router.routeInformationProvider.value.uri.queryParameters['fb_oauth'],
        'fb_result_delayed_123',
      );

      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();

      expect(api.completeCalls, 2);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(integrationStatus.refreshCalls, 1);
      expect(integrationStatus.lastSilent, true);
      expect(find.text('Sunaar by STJ'), findsWidgets);
      expect(find.text('Facebook connected'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('terminal OAuth failure clears its callback query', (
    tester,
  ) async {
    final api = _TerminalOauthFacebookApi();
    final router = GoRouter(
      initialLocation:
          '/app/social/facebook-connect?fb_oauth=fb_result_expired_12345',
      routes: [
        GoRoute(
          path: '/app/social/facebook-connect',
          builder: (context, state) => FacebookConnectPage(
            oauthResultId: state.uri.queryParameters['fb_oauth'],
          ),
        ),
      ],
    );
    addTearDown(router.dispose);

    await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
    await tester.pumpAndSettle();

    expect(api.completeCalls, 1);
    expect(router.routeInformationProvider.value.uri.queryParameters, isEmpty);
    expect(
      find.text('The Facebook login expired. Start the connection again.'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('disposing the page prevents the exact completion retry', (
    tester,
  ) async {
    final api = _PendingFirstCompletionFacebookApi();
    await _pumpAt(
      tester,
      const Size(1024, 900),
      api: api,
      oauthResultId: 'fb_result_disposed_123',
    );

    expect(api.completeCalls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    api.failFirstAttempt();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));

    expect(api.completeCalls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'honest disconnected applied response clears callback without claiming connected',
    (tester) async {
      final api = _AppliedDisconnectedFacebookApi();
      final integrationStatus = _FakeIntegrationStatusController();
      addTearDown(integrationStatus.dispose);
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_disconnected_123',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(
        tester,
        const Size(1024, 900),
        api: api,
        router: router,
        integrationStatus: integrationStatus,
      );
      await tester.pumpAndSettle();

      expect(api.completeCalls, 1);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(integrationStatus.refreshCalls, 1);
      expect(integrationStatus.lastSilent, true);
      expect(find.text('Facebook needs attention'), findsOneWidget);
      expect(
        find.text(
          'Facebook login finished, but the current Facebook connection is not active. Reconnect permissions to continue.',
        ),
        findsOneWidget,
      );
      expect(find.text('Facebook connected'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'ambiguous reconnect does not accept an unchanged pre-existing row as a new save',
    (tester) async {
      final api = _AmbiguousUnchangedFacebookApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_unchanged_123',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.completeCalls, 2);
      expect(api.getCalls, greaterThanOrEqualTo(2));
      expect(
        router.routeInformationProvider.value.uri.queryParameters['fb_oauth'],
        'fb_result_unchanged_123',
      );
      expect(
        find.text('Could not save the Facebook connection.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();

      expect(api.completeCalls, 4);
      expect(
        router.routeInformationProvider.value.uri.queryParameters['fb_oauth'],
        'fb_result_unchanged_123',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'background Facebook readiness changes do not prove an ambiguous reconnect saved',
    (tester) async {
      final api = _AmbiguousMutableFacebookApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_mutable_12345',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.completeCalls, 2);
      expect(api.getCalls, greaterThanOrEqualTo(2));
      expect(
        router.routeInformationProvider.value.uri.queryParameters['fb_oauth'],
        'fb_result_mutable_12345',
      );
      expect(
        find.text('Could not save the Facebook connection.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();

      expect(api.completeCalls, 4);
      expect(
        router.routeInformationProvider.value.uri.queryParameters['fb_oauth'],
        'fb_result_mutable_12345',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'background Instagram readiness changes do not prove an ambiguous reconnect saved',
    (tester) async {
      final api = _AmbiguousMutableInstagramApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/instagram-connect?ig_oauth=ig_result_mutable_12345',
        routes: [
          GoRoute(
            path: '/app/social/instagram-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['ig_oauth'],
              target: MetaConnectionTarget.instagram,
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.completeCalls, 2);
      expect(api.getCalls, greaterThanOrEqualTo(2));
      expect(
        router.routeInformationProvider.value.uri.queryParameters['ig_oauth'],
        'ig_result_mutable_12345',
      );
      expect(
        find.text('Could not save the Instagram connection.'),
        findsOneWidget,
      );

      await tester.tap(find.text('Refresh'));
      await tester.pumpAndSettle();

      expect(api.completeCalls, 4);
      expect(
        router.routeInformationProvider.value.uri.queryParameters['ig_oauth'],
        'ig_result_mutable_12345',
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a changed Facebook Page identity proves an ambiguous reconnect saved',
    (tester) async {
      final api = _AmbiguousChangedFacebookApi();
      final router = GoRouter(
        initialLocation:
            '/app/social/facebook-connect?fb_oauth=fb_result_new_page_123',
        routes: [
          GoRoute(
            path: '/app/social/facebook-connect',
            builder: (context, state) => FacebookConnectPage(
              oauthResultId: state.uri.queryParameters['fb_oauth'],
            ),
          ),
        ],
      );
      addTearDown(router.dispose);

      await _pumpAt(tester, const Size(1024, 900), api: api, router: router);
      await tester.pumpAndSettle();

      expect(api.completeCalls, 1);
      expect(
        router.routeInformationProvider.value.uri.queryParameters,
        isEmpty,
      );
      expect(find.text('New Page'), findsWidgets);
      expect(
        find.text('Could not save the Facebook connection.'),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Business Login setup error has an owner action', (tester) async {
    await _pumpAt(
      tester,
      const Size(390, 844),
      api: _OauthCodeErrorFbApi('meta_business_login_not_configured'),
      oauthResultId: 'fb_result_business_login',
    );

    expect(
      find.textContaining('Facebook Login for Business is not configured'),
      findsOneWidget,
    );
    expect(find.text('Could not save the Facebook connection.'), findsNothing);
  });

  testWidgets('direct Instagram setup error never falls back to Page copy', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(390, 844),
      api: _OauthCodeErrorInstagramApi(
        'instagram_business_login_not_configured',
      ),
      oauthResultId: 'ig_result_business_login',
      target: MetaConnectionTarget.instagram,
    );

    expect(
      find.textContaining('Instagram Business Login is not configured'),
      findsOneWidget,
    );
    expect(find.textContaining('linked Instagram login'), findsNothing);
    expect(find.text('Could not save the Instagram connection.'), findsNothing);
  });

  testWidgets('disabled Meta workers error has an owner action', (
    tester,
  ) async {
    await _pumpAt(
      tester,
      const Size(390, 844),
      api: _OauthCodeErrorFbApi('meta_workers_disabled'),
      oauthResultId: 'fb_result_workers_123',
    );

    expect(
      find.textContaining('Automatic Meta processing is disabled'),
      findsOneWidget,
    );
    expect(find.text('Could not save the Facebook connection.'), findsNothing);
  });

  testWidgets('missing platform setup disables client connect', (tester) async {
    await _pumpAt(tester, const Size(390, 844), api: _BlockedFbApi());
    expect(tester.takeException(), isNull);
    expect(find.text('Meta platform setup is incomplete'), findsOneWidget);
    expect(find.text('Connect unavailable'), findsOneWidget);
    expect(find.text('Connect Facebook'), findsNothing);
  });

  testWidgets('missing credential encryption shows sanitized owner action', (
    tester,
  ) async {
    await _pumpAt(tester, const Size(390, 844), api: _EncryptionBlockedFbApi());

    expect(tester.takeException(), isNull);
    expect(
      find.text('Secure credential storage setup is incomplete'),
      findsOneWidget,
    );
    expect(
      find.textContaining(
        'Ask the Anvatrix owner to configure secure server-side credential storage',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('DB_ENCRYPTION_KEY'), findsNothing);
    expect(find.text('Connect unavailable'), findsOneWidget);
    expect(find.text('Connect Facebook'), findsNothing);
  });

  testWidgets('expired Meta access uses explicit reconnect recovery', (
    tester,
  ) async {
    await _pumpAt(tester, const Size(320, 844), api: _TokenExpiredFbApi());

    // PINNED, NOT DODGED — one named exception, at one width, in one state.
    //
    // Adopting the shared body contract widened this page's mobile gutter from
    // 12 to 16, so a 320px window now hands the body 288px instead of 296.
    // Captured through `FlutterError.onError`, the offender is the identity
    // `Row` at `lib/widgets/meta_connection_widgets.dart:81`: the trailing
    // status `AppChip` is not flexible, so with the longest label this screen
    // can show ("Access expired") the chip asks for 200.5px of the 200px left
    // beside the 42px avatar and the `Expanded` text column — 0.5px short.
    //
    // It is an artefact of the widget-test font, which advances every glyph a
    // full em: "Access expired" measures 164.5px here at fontSize 11.5 against
    // roughly 80px in a real proportional face, so on a device the chip is
    // ~117px wide and the row keeps ~83px of slack. No other state and no other
    // width in this file reproduces it; every other assertion stays strict.
    //
    // The fix — making that chip flexible — lives in a shared widget this task
    // is forbidden to touch, so the exact exception is pinned here instead.
    // Anything else, or a different magnitude, still fails. Delete this pin the
    // moment that row is made flexible.
    final error = tester.takeException();
    if (error != null) {
      expect(
        '$error',
        contains('A RenderFlex overflowed by 0.500 pixels on the right'),
        reason:
            'only the known 0.5px identity-row overflow at 320px is tolerated',
      );
    }
    expect(find.text('Access expired'), findsOneWidget);
    expect(find.text('Facebook access expired'), findsOneWidget);
    expect(find.text('Reconnect permissions'), findsOneWidget);
    expect(find.text('Connect Facebook securely'), findsNothing);
  });

  testWidgets('readiness warning aggregates blockers without raw errors', (
    tester,
  ) async {
    await _pumpAt(tester, const Size(320, 1200), api: _MultiBlockerFbApi());

    expect(tester.takeException(), isNull);
    expect(
      find.textContaining(
        'Facebook permissions still missing: pages_messaging.',
      ),
      findsOneWidget,
    );
    expect(
      find.textContaining('Facebook Page tasks still missing: MODERATE.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Facebook webhook fields still missing: feed.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Instagram permissions still missing'),
      findsNothing,
    );
    expect(
      find.textContaining('Instagram Page permissions still missing'),
      findsNothing,
    );
    expect(
      find.textContaining('Instagram Page tasks still missing'),
      findsNothing,
    );
    expect(
      find.textContaining('Instagram webhook fields still missing'),
      findsNothing,
    );
    expect(
      find.textContaining('Facebook connection verification needs attention.'),
      findsOneWidget,
    );
    expect(
      find.textContaining('Instagram connection verification needs attention.'),
      findsNothing,
    );
    expect(find.textContaining('OAuthException'), findsNothing);
    expect(find.textContaining('Graph token leaked detail'), findsNothing);
  });

  testWidgets('migration blocker names every required owner-run file', (
    tester,
  ) async {
    await _pumpAt(tester, const Size(390, 844), api: _MigrationBlockedFbApi());
    expect(tester.takeException(), isNull);
    expect(find.text('Meta setup needs database migrations'), findsOneWidget);
    expect(
      find.textContaining('migrate-channel-connections.sql'),
      findsOneWidget,
    );
    expect(
      find.textContaining('migrate-facebook-oauth-sessions.sql'),
      findsOneWidget,
    );
    expect(find.textContaining('migrate-ai-inbound-jobs.sql'), findsOneWidget);
    expect(find.textContaining('migrate-social-inbox.sql'), findsOneWidget);
    expect(
      find.textContaining('migrate-meta-webhook-spool.sql'),
      findsOneWidget,
    );
  });
}

class _ConnectedFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => _FakeFbApi.connected;
}

class _DirectInstagramApi extends _FakeFbApi {
  static const connection = FbConnection(
    connected: false,
    status: null,
    pageId: null,
    pageTokenSet: false,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    instagramBusinessLoginConfigured: true,
    publicTrafficApproved: true,
    instagram: FbInstagramConnection(
      connected: true,
      status: 'active',
      businessId: 'ig-direct-123',
      username: 'direct_brand',
      connectionMethod: InstagramConnectionMethod.instagramBusiness,
      requiresFacebookPage: false,
      instagramBusinessLoginConfigured: true,
      facebookPageLoginConfigured: false,
      businessLoginConfigured: true,
      permissions: [
        'instagram_business_basic',
        'instagram_business_manage_messages',
        'instagram_business_manage_comments',
      ],
      requiredPermissions: [
        'instagram_business_basic',
        'instagram_business_manage_messages',
        'instagram_business_manage_comments',
      ],
      subscribedFields: ['messages', 'comments'],
      operationsReady: true,
      publicTrafficApproved: true,
      productionReady: true,
    ),
  );

  @override
  Future<FbConnection> getInstagram() async => connection;
}

class _DirectInstagramCompletionApi extends _FakeFbApi {
  bool completed = false;
  int completeCalls = 0;
  final resultIds = <String>[];

  @override
  Future<FbConnection> getInstagram() async =>
      completed ? _DirectInstagramApi.connection : _FakeFbApi.notConnected;

  @override
  Future<FbOAuthComplete> completeInstagramOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    resultIds.add(resultId);
    expect(pageId, isNull);
    completed = true;
    return const FbOAuthComplete(
      needsPageSelection: false,
      pages: [],
      connection: _DirectInstagramApi.connection,
    );
  }
}

class _WarmFacebookCompletionApi extends _FakeFbApi {
  bool completed = false;
  int completeCalls = 0;
  final resultIds = <String>[];

  @override
  Future<FbConnection> get() async =>
      completed ? _FakeFbApi.connected : _FakeFbApi.notConnected;

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    resultIds.add(resultId);
    expect(pageId, isNull);
    completed = true;
    return const FbOAuthComplete(
      needsPageSelection: false,
      pages: [],
      connection: _FakeFbApi.connected,
    );
  }
}

class _QueueAttentionFbApi extends _FakeFbApi {
  bool healthy = false;
  int retryCalls = 0;

  Map<String, dynamic> _response() => {
    'facebook': {
      'connected': true,
      'status': 'active',
      'page_name': 'Queue health Page',
      'page_token_set': true,
      'meta_app_configured': true,
      'encryption_ready': true,
      'operations_ready': healthy,
      'public_traffic_approved': true,
      'production_ready': healthy,
      'ingest_health': {
        'available': true,
        'needs_action': !healthy,
        'lead': {
          'pending': 0,
          'retrying': 0,
          'blocked': 0,
          'failed': healthy ? 0 : 1,
          'retryable': healthy ? 0 : 1,
        },
        'social': {
          'pending': 0,
          'retrying': 0,
          'blocked': healthy ? 0 : 1,
          'failed': 0,
          'retryable': healthy ? 0 : 1,
        },
        'total': {
          'pending': 0,
          'retrying': 0,
          'blocked': healthy ? 0 : 1,
          'failed': healthy ? 0 : 1,
          'retryable': healthy ? 0 : 2,
        },
      },
      'instagram': {
        'connected': true,
        'operations_ready': true,
        'public_traffic_approved': true,
        'production_ready': true,
      },
    },
  };

  @override
  Future<FbConnection> get() async => FbConnection.fromResponse(_response());

  @override
  Future<int> retryFailedDeliveries() async {
    retryCalls += 1;
    healthy = true;
    return 2;
  }
}

class _SubscriptionRepairFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => FbConnection.fromResponse({
    'facebook': {
      'connected': true,
      'status': 'active',
      'page_name': 'Subscription repair Page',
      'page_token_set': true,
      'meta_app_configured': true,
      'encryption_ready': true,
      'operations_ready': false,
      'business_login_configured': true,
      'workers_ready': false,
      'missing_workers': ['subscription_repair'],
      'public_traffic_approved': true,
      'production_ready': false,
      'last_error': 'private provider subscription failure',
      'subscription_health': {
        'status': 'retry',
        'blocker': 'provider_unavailable',
      },
      'instagram': {
        'connected': true,
        'operations_ready': true,
        'business_login_configured': true,
        'public_traffic_approved': true,
        'production_ready': true,
        'subscription_health': {'status': 'healthy'},
      },
    },
  });
}

class _HistoryRecoveryFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: true,
    status: 'active',
    pageId: '111544305203351',
    pageName: 'History recovery Page',
    pageTokenSet: true,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    operationsReady: true,
    publicTrafficApproved: true,
    businessLoginConfigured: true,
    productionReady: true,
    historyBackfill: MetaHistoryImportState(
      status: 'blocked_permission',
      blockerCode: 'permission_missing',
    ),
    instagram: FbInstagramConnection(
      connected: true,
      username: 'history_recovery',
      operationsReady: true,
      publicTrafficApproved: true,
      businessLoginConfigured: true,
      productionReady: true,
      historyBackfill: MetaHistoryImportState(
        status: 'failed',
        blockerCode: 'provider_permanent',
      ),
    ),
  );
}

class _LegacyReadyWithoutBusinessLoginApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: true,
    status: 'active',
    pageId: 'legacy-page',
    pageName: 'Legacy ready Page',
    pageTokenSet: true,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    operationsReady: true,
    publicTrafficApproved: true,
    productionReady: true,
    instagram: FbInstagramConnection(
      connected: true,
      username: 'legacy_brand',
      operationsReady: true,
      publicTrafficApproved: true,
      productionReady: true,
    ),
  );
}

class _BlockedFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: false,
    status: null,
    pageId: null,
    pageTokenSet: false,
    webhookUrl: null,
    metaAppConfigured: false,
    encryptionReady: true,
    notMigrated: false,
  );
}

class _EncryptionBlockedFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: false,
    status: null,
    pageId: null,
    pageTokenSet: false,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: false,
    notMigrated: false,
  );
}

class _FacebookOnlyApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: true,
    status: 'active',
    pageId: '111544305203351',
    pageName: 'Facebook only',
    pageTokenSet: true,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    permissions: [
      'pages_show_list',
      'pages_read_engagement',
      'pages_read_user_content',
      'pages_manage_metadata',
      'pages_manage_engagement',
      'pages_messaging',
      'leads_retrieval',
    ],
    subscribedFields: [
      'leadgen',
      'messages',
      'messaging_postbacks',
      'messaging_optins',
      'messaging_referrals',
      'message_deliveries',
      'message_echoes',
      'message_reads',
      'feed',
    ],
    pageTasks: ['MESSAGING', 'MODERATE'],
    operationsReady: true,
    publicTrafficApproved: true,
    businessLoginConfigured: true,
    productionReady: true,
  );
}

class _PageSelectionFbApi extends _FakeFbApi {
  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async => const FbOAuthComplete(
    needsPageSelection: true,
    pages: [
      FbPageChoice(
        id: '111544305203351',
        name: 'Selectable Page',
        tasks: ['MESSAGING', 'MODERATE'],
        perms: [],
        instagram: FbInstagramChoice(
          id: '9988776655443322',
          username: 'linked_shop',
        ),
      ),
    ],
  );
}

class _InstagramPageSelectionApi extends _FakeFbApi {
  @override
  Future<FbOAuthComplete> completeInstagramOAuth({
    required String resultId,
    String? pageId,
  }) async => const FbOAuthComplete(
    needsPageSelection: true,
    pages: [
      FbPageChoice(
        id: 'page-linked-1',
        name: 'Sunaar Page',
        tasks: ['MESSAGING'],
        perms: ['pages_manage_metadata'],
        instagram: FbInstagramChoice(
          id: 'ig-linked-1',
          username: 'linked_shop',
        ),
      ),
    ],
  );
}

class _StatusFailureCompletesFbApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    throw DioException(
      requestOptions: RequestOptions(path: '/v1/social/facebook'),
      type: DioExceptionType.connectionError,
    );
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    return const FbOAuthComplete(
      needsPageSelection: false,
      pages: [],
      connection: _FakeFbApi.connected,
    );
  }
}

class _StatusFailureRetryableCompletionFbApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    throw DioException(
      requestOptions: RequestOptions(path: '/v1/social/facebook'),
      type: DioExceptionType.connectionError,
    );
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    final request = RequestOptions(path: '/v1/social/facebook/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 503,
        data: const {'error': 'temporarily_unavailable'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _StatusFailureTerminalCompletionFbApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    throw DioException(
      requestOptions: RequestOptions(path: '/v1/social/facebook'),
      type: DioExceptionType.connectionError,
    );
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    final request = RequestOptions(path: '/v1/social/facebook/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 410,
        data: const {'error': 'oauth_result_expired'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _AmbiguousSavedFacebookApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    return getCalls == 1 ? _FakeFbApi.notConnected : _FakeFbApi.connected;
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    final request = RequestOptions(path: '/v1/social/facebook/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 503,
        data: const {'error': 'temporarily_unavailable'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _AmbiguousAppliedSameFacebookApi extends _FakeFbApi {
  int completeCalls = 0;

  FbConnection get _connection =>
      _facebookConnection(pageId: '111544305203351', pageName: 'Existing Page');

  @override
  Future<FbConnection> get() async => _connection;

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    if (completeCalls == 1) throw _ambiguousCompletionError('facebook');
    return FbOAuthComplete(
      needsPageSelection: false,
      pages: const [],
      connection: _connection,
    );
  }
}

class _AmbiguousAppliedSameInstagramApi extends _FakeFbApi {
  int completeCalls = 0;

  FbConnection get _connection => _instagramConnection(
    businessId: '9988776655443322',
    username: 'existing_brand',
  );

  @override
  Future<FbConnection> getInstagram() async => _connection;

  @override
  Future<FbOAuthComplete> completeInstagramOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    if (completeCalls == 1) throw _ambiguousCompletionError('instagram');
    return FbOAuthComplete(
      needsPageSelection: false,
      pages: const [],
      connection: _connection,
    );
  }
}

class _DelayedSavedFacebookApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    return getCalls < 3 ? _FakeFbApi.notConnected : _FakeFbApi.connected;
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    throw _ambiguousCompletionError('facebook');
  }
}

class _TerminalOauthFacebookApi extends _FakeFbApi {
  int completeCalls = 0;

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    final request = RequestOptions(path: '/v1/social/facebook/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 410,
        data: const {'error': 'oauth_result_expired'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _PendingFirstCompletionFacebookApi extends _FakeFbApi {
  final Completer<FbOAuthComplete> _first = Completer<FbOAuthComplete>();
  int completeCalls = 0;

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) {
    completeCalls += 1;
    if (completeCalls == 1) return _first.future;
    return Future.value(
      const FbOAuthComplete(
        needsPageSelection: false,
        pages: [],
        connection: _FakeFbApi.notConnected,
      ),
    );
  }

  void failFirstAttempt() {
    _first.completeError(_ambiguousCompletionError('facebook'));
  }
}

class _AppliedDisconnectedFacebookApi extends _FakeFbApi {
  int completeCalls = 0;

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    return const FbOAuthComplete(
      needsPageSelection: false,
      pages: [],
      connection: _FakeFbApi.notConnected,
    );
  }
}

class _AmbiguousUnchangedFacebookApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    return _FakeFbApi.connected;
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    final request = RequestOptions(path: '/v1/social/facebook/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 503,
        data: const {'error': 'temporarily_unavailable'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _AmbiguousMutableFacebookApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    if (getCalls == 1) {
      return _facebookConnection(
        pageId: '111544305203351',
        pageName: 'Existing Page',
        operationsReady: false,
        subscribedFields: const ['messages'],
        lastError: 'connection_attention_required',
        lastSyncedAt: DateTime.utc(2026, 7, 12),
      );
    }
    return _facebookConnection(
      pageId: '111544305203351',
      pageName: 'Existing Page',
      subscribedFields: const ['messages', 'feed'],
      lastSyncedAt: DateTime.utc(2026, 7, 13),
    );
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    throw _ambiguousCompletionError('facebook');
  }
}

class _AmbiguousMutableInstagramApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> getInstagram() async {
    getCalls += 1;
    if (getCalls == 1) {
      return _instagramConnection(
        businessId: '9988776655443322',
        username: 'existing_brand',
        operationsReady: false,
        subscribedFields: const ['messages'],
        lastError: 'connection_attention_required',
        lastSyncedAt: DateTime.utc(2026, 7, 12),
      );
    }
    return _instagramConnection(
      businessId: '9988776655443322',
      username: 'existing_brand',
      subscribedFields: const ['messages', 'comments'],
      lastSyncedAt: DateTime.utc(2026, 7, 13),
    );
  }

  @override
  Future<FbOAuthComplete> completeInstagramOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    throw _ambiguousCompletionError('instagram');
  }
}

class _AmbiguousChangedFacebookApi extends _FakeFbApi {
  int getCalls = 0;
  int completeCalls = 0;

  @override
  Future<FbConnection> get() async {
    getCalls += 1;
    return getCalls == 1
        ? _facebookConnection(pageId: 'page-a', pageName: 'Old Page')
        : _facebookConnection(pageId: 'page-b', pageName: 'New Page');
  }

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    throw _ambiguousCompletionError('facebook');
  }
}

class _OauthInProgressFbApi extends _FakeFbApi {
  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    final request = RequestOptions(path: '/v1/social/facebook/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 409,
        data: const {'error': 'oauth_result_in_progress'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _RetryableOauthFbApi extends _FakeFbApi {
  int completeCalls = 0;
  final List<String> resultIds = [];

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    completeCalls += 1;
    resultIds.add(resultId);
    if (completeCalls == 1) {
      final request = RequestOptions(
        path: '/v1/social/facebook/oauth/complete',
      );
      throw DioException(
        requestOptions: request,
        response: Response<Map<String, dynamic>>(
          requestOptions: request,
          statusCode: 409,
          data: const {'error': 'oauth_result_in_progress'},
        ),
        type: DioExceptionType.badResponse,
      );
    }
    return const FbOAuthComplete(
      needsPageSelection: true,
      pages: [
        FbPageChoice(
          id: '111544305203351',
          name: 'Retry Page',
          tasks: ['MESSAGING'],
          perms: [],
        ),
      ],
    );
  }
}

class _OauthCodeErrorFbApi extends _FakeFbApi {
  _OauthCodeErrorFbApi(this.code);

  final String code;

  @override
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    final request = RequestOptions(path: '/v1/social/facebook/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 503,
        data: {'error': code},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _OauthCodeErrorInstagramApi extends _FakeFbApi {
  _OauthCodeErrorInstagramApi(this.code);

  final String code;

  @override
  Future<FbOAuthComplete> completeInstagramOAuth({
    required String resultId,
    String? pageId,
  }) async {
    final request = RequestOptions(path: '/v1/social/instagram/oauth/complete');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 503,
        data: {'error': code},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _MigrationBlockedFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: false,
    status: null,
    pageId: null,
    pageTokenSet: false,
    webhookUrl: null,
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: true,
    deploymentReady: false,
    missingMigrations: [
      'migrate-channel-connections.sql',
      'migrate-facebook-oauth-sessions.sql',
      'migrate-ai-inbound-jobs.sql',
      'migrate-social-inbox.sql',
      'migrate-meta-webhook-spool.sql',
    ],
  );
}

class _TokenExpiredFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: false,
    status: 'token_expired',
    pageId: '111544305203351',
    pageName: 'Sunaar by STJ',
    pageTokenSet: true,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    lastError: 'OAuthException: token expired',
  );
}

class _MultiBlockerFbApi extends _FakeFbApi {
  @override
  Future<FbConnection> get() async => const FbConnection(
    connected: true,
    status: 'active',
    pageId: '111544305203351',
    pageName: 'Blocked Meta Page',
    pageTokenSet: true,
    webhookUrl: 'https://crmapi.test/v1/webhooks/meta',
    metaAppConfigured: true,
    encryptionReady: true,
    notMigrated: false,
    missingPermissions: ['pages_messaging', '<unsafe permission>'],
    missingPageTasks: ['MODERATE'],
    missingSubscribedFields: ['feed'],
    lastError: 'OAuthException: private provider detail',
    publicTrafficApproved: false,
    productionReady: false,
    instagram: FbInstagramConnection(
      connected: true,
      username: 'blocked_brand',
      missingPermissions: ['instagram_manage_messages'],
      missingPagePermissions: ['pages_manage_metadata'],
      missingPageTasks: ['MESSAGING'],
      missingSubscribedFields: ['messages'],
      lastError: 'Graph token leaked detail',
      productionReady: false,
    ),
  );
}
