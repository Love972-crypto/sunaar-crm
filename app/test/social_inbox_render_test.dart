import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:anvatrix_crm/core/hrms_clay.dart';
import 'package:anvatrix_crm/core/theme.dart';
import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/widgets/paged_list_view.dart';
import 'package:anvatrix_crm/pages/app/social_inbox_page.dart';
import 'package:anvatrix_crm/services/api_client.dart';
import 'package:anvatrix_crm/services/notification_api.dart';
import 'package:anvatrix_crm/services/social_inbox_api.dart';
import 'package:anvatrix_crm/state/app_state.dart';
import 'package:anvatrix_crm/state/loading_controller.dart';
import 'package:anvatrix_crm/state/notifications_controller.dart';
import 'package:anvatrix_crm/state/theme_controller.dart';
import 'package:anvatrix_crm/widgets/app_searchable_select.dart';
import 'package:anvatrix_crm/widgets/brand_loading_view.dart';
import 'package:anvatrix_crm/widgets/filter_bar.dart';
import 'package:anvatrix_crm/widgets/social_inbox_widgets.dart';

import 'support/g7_harness.dart';

class _Client extends ApiClient {
  _Client() : super(AppState());
}

class _Notifications extends NotificationsController {
  _Notifications(super.api, super.state);
  @override
  void start() {}
  @override
  Future<void> refreshUnread() async {}
}

class _SocialApi extends SocialInboxApi {
  _SocialApi({this.replyFailures = 0, this.blocked = false}) : super(_Client());

  final int replyFailures;
  final bool blocked;
  final List<String> replyKeys = <String>[];
  final List<String?> replyTargets = <String?>[];
  final List<String> reactionKeys = <String>[];
  final List<String?> reactionTargets = <String?>[];
  final List<String> readThroughMessageIds = <String>[];
  final List<String> readVersions = <String>[];
  @override
  Future<SocialThreadPage> list({
    int page = 1,
    int limit = 50,
    String? cursor,
    String? platform,
    String? kind,
    bool? unread,
    String? query,
  }) async => SocialThreadPage(
    page: page,
    limit: limit,
    total: 1,
    threads: [
      SocialThread(
        id: 't1',
        platform: 'instagram',
        channelKind: 'dm',
        status: 'open',
        unreadCount: 1,
        lastMessageAt: DateTime(2026, 7, 11),
        lastMessagePreview: 'Price please',
        username: 'buyer',
        customerId: 'c1',
        customerName: 'Instagram buyer',
        canReply: !blocked,
        canReact: !blocked,
        replyBlocker: blocked ? 'connection_not_ready' : null,
      ),
    ],
  );
  @override
  Future<SocialMessagePage> messages(String threadId, {String? before}) async =>
      SocialMessagePage(
        messages: [
          SocialMessage(
            id: 'm1',
            platform: 'instagram',
            externalMessageId: 'ig-m1',
            direction: 'inbound',
            messageType: 'text',
            deliveryStatus: 'received',
            occurredAt: DateTime(2026, 7, 11),
            body: 'Full conversation message',
          ),
          SocialMessage(
            id: 'm2',
            platform: 'instagram',
            externalMessageId: 'ig-m2',
            direction: 'inbound',
            messageType: 'media',
            deliveryStatus: 'received',
            occurredAt: DateTime(2026, 7, 11, 0, 1),
            media: const [
              {'type': 'video'},
            ],
          ),
          SocialMessage(
            id: 'm3',
            platform: 'instagram',
            externalMessageId: 'ig-m3',
            direction: 'outbound',
            messageType: 'text',
            deliveryStatus: 'sent',
            occurredAt: DateTime(2026, 7, 11, 0, 2),
            body: 'We can help',
          ),
          SocialMessage(
            id: 'm4',
            platform: 'instagram',
            externalMessageId: 'ig-m4',
            direction: 'inbound',
            messageType: 'text',
            deliveryStatus: 'received',
            occurredAt: DateTime(2026, 7, 11, 0, 3),
            body: 'Corrected details',
            isEdited: true,
          ),
          SocialMessage(
            id: 'm5',
            platform: 'instagram',
            externalMessageId: 'ig-m5',
            direction: 'inbound',
            messageType: 'text',
            deliveryStatus: 'received',
            occurredAt: DateTime(2026, 7, 11, 0, 4),
            isDeleted: true,
          ),
        ],
        readThroughMessageId: 'm5',
        readVersion: '7',
      );
  @override
  Future<void> markRead(
    String threadId, {
    required String throughMessageId,
    required String readVersion,
  }) async {
    readThroughMessageIds.add(throughMessageId);
    readVersions.add(readVersion);
    throw StateError('soft failure');
  }

  @override
  Future<bool> reply(
    String threadId,
    String text, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    replyKeys.add(idempotencyKey);
    replyTargets.add(targetMessageId);
    if (replyKeys.length <= replyFailures) {
      final request = RequestOptions(path: '/v1/social/inbox/$threadId/reply');
      throw DioException(
        requestOptions: request,
        response: Response<Map<String, dynamic>>(
          requestOptions: request,
          statusCode: 409,
          data: const {'error': 'request_in_progress'},
        ),
        type: DioExceptionType.badResponse,
      );
    }
    return false;
  }

  @override
  Future<void> like(
    String threadId, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    reactionKeys.add(idempotencyKey);
    reactionTargets.add(targetMessageId);
  }
}

class _EmptySocialApi extends _SocialApi {
  final List<String?> requestedPlatforms = <String?>[];

  @override
  Future<SocialThreadPage> list({
    int page = 1,
    int limit = 50,
    String? cursor,
    String? platform,
    String? kind,
    bool? unread,
    String? query,
  }) async {
    requestedPlatforms.add(platform);
    return SocialThreadPage(
      threads: const [],
      page: page,
      limit: limit,
      total: 0,
    );
  }
}

class _ErrorSocialApi extends _SocialApi {
  _ErrorSocialApi(this.code);

  final String code;

  @override
  Future<SocialThreadPage> list({
    int page = 1,
    int limit = 50,
    String? cursor,
    String? platform,
    String? kind,
    bool? unread,
    String? query,
  }) {
    final request = RequestOptions(path: '/v1/social/inbox');
    return Future.error(
      DioException(
        requestOptions: request,
        response: Response<Map<String, dynamic>>(
          requestOptions: request,
          statusCode: 503,
          data: {'error': code},
        ),
        type: DioExceptionType.badResponse,
      ),
    );
  }
}

class _LoadingSocialApi extends _SocialApi {
  final Completer<SocialThreadPage> pending = Completer<SocialThreadPage>();

  @override
  Future<SocialThreadPage> list({
    int page = 1,
    int limit = 50,
    String? cursor,
    String? platform,
    String? kind,
    bool? unread,
    String? query,
  }) => pending.future;
}

class _ReopenedSocialApi extends _SocialApi {
  _ReopenedSocialApi() : super(blocked: true);

  @override
  Future<SocialMessagePage> messages(String threadId, {String? before}) async {
    final page = await super.messages(threadId, before: before);
    return SocialMessagePage(
      messages: page.messages,
      nextBefore: page.nextBefore,
      readThroughMessageId: page.readThroughMessageId,
      readVersion: page.readVersion,
      canReply: true,
      canReact: true,
    );
  }
}

class _EarlierSocialApi extends _SocialApi {
  @override
  Future<SocialMessagePage> messages(String threadId, {String? before}) async {
    if (before != null) {
      return SocialMessagePage(
        messages: [
          SocialMessage(
            id: 'm-old',
            platform: 'instagram',
            externalMessageId: 'ig-old',
            direction: 'inbound',
            messageType: 'text',
            deliveryStatus: 'received',
            occurredAt: DateTime(2026, 7, 10, 23, 30),
            body: 'Earlier pricing question',
          ),
        ],
        readThroughMessageId: 'm-old',
        readVersion: '7',
      );
    }
    final page = await super.messages(threadId);
    return SocialMessagePage(
      messages: page.messages,
      nextBefore: 'older-cursor',
      readThroughMessageId: page.readThroughMessageId,
      readVersion: page.readVersion,
      canReply: page.canReply,
      canReact: page.canReact,
      replyBlocker: page.replyBlocker,
      reactionBlocker: page.reactionBlocker,
    );
  }
}

class _StaleReadSocialApi extends _SocialApi {
  int messageFetches = 0;
  int markAttempts = 0;

  @override
  Future<SocialMessagePage> messages(String threadId, {String? before}) async {
    messageFetches += 1;
    final page = await super.messages(threadId, before: before);
    return SocialMessagePage(
      messages: page.messages,
      nextBefore: page.nextBefore,
      readThroughMessageId: page.readThroughMessageId,
      readVersion: '$messageFetches',
      canReply: page.canReply,
      canReact: page.canReact,
      replyBlocker: page.replyBlocker,
      reactionBlocker: page.reactionBlocker,
    );
  }

  @override
  Future<void> markRead(
    String threadId, {
    required String throughMessageId,
    required String readVersion,
  }) async {
    markAttempts += 1;
    readThroughMessageIds.add(throughMessageId);
    readVersions.add(readVersion);
    if (markAttempts == 1) {
      final request = RequestOptions(path: '/v1/social/inbox/$threadId/read');
      throw DioException(
        requestOptions: request,
        response: Response<Map<String, dynamic>>(
          requestOptions: request,
          statusCode: 409,
          data: const {'error': 'read_snapshot_stale'},
        ),
        type: DioExceptionType.badResponse,
      );
    }
  }
}

class _AmbiguousSocialApi extends _SocialApi {
  int replyAttempts = 0;
  int reactionAttempts = 0;

  DioException _timeout(String path) => DioException(
    requestOptions: RequestOptions(path: path),
    type: DioExceptionType.connectionTimeout,
  );

  @override
  Future<bool> reply(
    String threadId,
    String text, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    replyKeys.add(idempotencyKey);
    replyTargets.add(targetMessageId);
    replyAttempts += 1;
    if (replyAttempts == 1) {
      throw _timeout('/v1/social/inbox/$threadId/reply');
    }
    return false;
  }

  @override
  Future<void> like(
    String threadId, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    reactionKeys.add(idempotencyKey);
    reactionTargets.add(targetMessageId);
    reactionAttempts += 1;
    if (reactionAttempts == 1) {
      throw _timeout('/v1/social/inbox/$threadId/like');
    }
  }
}

class _PurgedThreadSocialApi extends _SocialApi {
  int listCalls = 0;

  @override
  Future<SocialThreadPage> list({
    int page = 1,
    int limit = 50,
    String? cursor,
    String? platform,
    String? kind,
    bool? unread,
    String? query,
  }) {
    listCalls += 1;
    return super.list(
      page: page,
      limit: limit,
      cursor: cursor,
      platform: platform,
      kind: kind,
      unread: unread,
      query: query,
    );
  }

  @override
  Future<bool> reply(
    String threadId,
    String text, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    replyKeys.add(idempotencyKey);
    final request = RequestOptions(path: '/v1/social/inbox/$threadId/reply');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 404,
        data: const {'error': 'thread_not_found'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _PurgedOnOpenSocialApi extends _PurgedThreadSocialApi {
  @override
  Future<SocialMessagePage> messages(String threadId, {String? before}) async {
    final request = RequestOptions(path: '/v1/social/inbox/$threadId/messages');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 404,
        data: const {'error': 'thread_not_found'},
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _RejectedWithDetailsSocialApi extends _SocialApi {
  @override
  Future<bool> reply(
    String threadId,
    String text, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    replyKeys.add(idempotencyKey);
    final request = RequestOptions(path: '/v1/social/inbox/$threadId/reply');
    throw DioException(
      requestOptions: request,
      response: Response<Map<String, dynamic>>(
        requestOptions: request,
        statusCode: 409,
        data: const {
          'error': 'social_provider_rejected',
          'details': {
            'provider_code': 100,
            'provider_subcode': 2534014,
            'provider_message': 'No matching user found',
          },
        },
      ),
      type: DioExceptionType.badResponse,
    );
  }
}

class _ConnectionChangedSocialApi extends _SocialApi {
  int replyAttempts = 0;

  @override
  Future<bool> reply(
    String threadId,
    String text, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    replyKeys.add(idempotencyKey);
    replyTargets.add(targetMessageId);
    replyAttempts += 1;
    if (replyAttempts == 1) {
      final request = RequestOptions(path: '/v1/social/inbox/$threadId/reply');
      throw DioException(
        requestOptions: request,
        response: Response<Map<String, dynamic>>(
          requestOptions: request,
          statusCode: 409,
          data: const {'error': 'social_connection_changed_retry'},
        ),
        type: DioExceptionType.badResponse,
      );
    }
    return false;
  }
}

Widget _host(ThemeMode mode, {SocialInboxApi? socialApi}) {
  final state = AppState()
    ..setSession(
      user: const AppUser(
        id: 'u1',
        tenantId: 't1',
        role: 'admin',
        name: 'Admin',
        isCrmUser: true,
      ),
      accessToken: 'a',
      refreshToken: 'r',
    );
  final notificationsApi = NotificationApi(_Client());
  final notifications = _Notifications(notificationsApi, state);
  addTearDown(notifications.dispose);
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<AppState>.value(value: state),
      ChangeNotifierProvider(create: (_) => LoadingController()),
      Provider<NotificationApi>.value(value: notificationsApi),
      ChangeNotifierProvider<NotificationsController>.value(
        value: notifications,
      ),
      ChangeNotifierProvider(create: (_) => ThemeController.initial()),
      Provider<SocialInboxApi>.value(value: socialApi ?? _SocialApi()),
    ],
    child: MaterialApp(
      theme: buildLightTheme(),
      darkTheme: buildDarkTheme(),
      themeMode: mode,
      home: const SocialInboxPage(initialPlatform: 'instagram'),
    ),
  );
}

void main() {
  testWidgets('message timestamps distinguish today from older dates', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 500);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final reference = DateTime(2026, 7, 11, 18);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildLightTheme(),
        home: HrmsClayScope(
          child: Scaffold(
            body: Column(
              children: [
                SocialMessageBubble(
                  referenceTime: reference,
                  message: SocialMessage(
                    id: 'today',
                    platform: 'instagram',
                    externalMessageId: 'ig-today',
                    direction: 'inbound',
                    messageType: 'text',
                    deliveryStatus: 'received',
                    occurredAt: DateTime(2026, 7, 11, 15, 4),
                    body: 'Today message',
                  ),
                ),
                SocialMessageBubble(
                  referenceTime: reference,
                  message: SocialMessage(
                    id: 'older',
                    platform: 'facebook',
                    externalMessageId: 'fb-older',
                    direction: 'inbound',
                    messageType: 'text',
                    deliveryStatus: 'received',
                    occurredAt: DateTime(2026, 7, 10, 15, 5),
                    body: 'Older message',
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    expect(find.text('03:04 PM'), findsOneWidget);
    expect(find.text('10-Jul-2026, 03:05 PM'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        'Received message: Older message, 10-Jul-2026, 03:05 PM',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  for (final width in [320.0, 360.0, 390.0, 768.0, 1024.0, 1440.0]) {
    for (final mode in [ThemeMode.light, ThemeMode.dark]) {
      testWidgets('Social inbox ${width.toInt()} ${mode.name} no overflow', (
        tester,
      ) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(width, width < 600 ? 844 : 900);
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });
        await tester.pumpWidget(_host(mode));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        expect(find.text('Social Inbox'), findsOneWidget);
        expect(find.text('Price please'), findsOneWidget);
        // A username-only thread renders exactly ONE identity line (the bold
        // @handle title) — never a duplicated bare-username subtitle.
        expect(find.text('@buyer'), findsOneWidget);
        expect(find.text('buyer'), findsNothing);
        // The activity kind is a readable labeled chip, not a bare glyph.
        expect(find.text('Message'), findsOneWidget);
        if (width <= 900) {
          expect(find.byType(FilterFab), findsOneWidget);
          expect(find.byType(FloatingActionButton), findsOneWidget);
          expect(find.byType(AppSearchableSelect<String?>), findsNothing);
        } else {
          expect(find.byType(FilterFab), findsNothing);
          expect(find.byType(FloatingActionButton), findsNothing);
          expect(find.byType(AppSearchableSelect<String?>), findsNWidgets(3));
        }
        await tester.tap(find.text('@buyer'));
        await tester.pumpAndSettle();
        expect(find.byType(SocialThreadSheet), findsOneWidget);
        expect(
          find.bySemanticsLabel(
            RegExp(
              r'Use as reply target\. Selected\. Message: Corrected details',
            ),
          ),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('mark-read failure does not hide fetched conversation', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _SocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Full conversation message'), findsOneWidget);
    expect(find.text('Video attachment'), findsOneWidget);
    expect(find.text('We can help'), findsOneWidget);
    expect(find.text('Corrected details'), findsOneWidget);
    expect(find.textContaining('Edited'), findsOneWidget);
    expect(find.text('Message deleted'), findsOneWidget);
    expect(
      find.bySemanticsLabel(
        RegExp('Received message: Full conversation message'),
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp('Sent message: We can help')),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(
        RegExp('Received message: Corrected details, edited'),
      ),
      findsOneWidget,
    );
    expect(api.readThroughMessageIds, contains('m5'));
    expect(api.readVersions, contains('7'));
    expect(
      find.bySemanticsLabel(
        RegExp(r'Use as reply target\. Selected\. Message: Corrected details'),
      ),
      findsOneWidget,
    );
    expect(
      find.bySemanticsLabel(RegExp(r'Use as reply target.*We can help')),
      findsNothing,
    );
    expect(
      find.bySemanticsLabel(RegExp(r'Use as reply target.*Message deleted')),
      findsNothing,
    );
    // The composer identifies its current reply target inline (the standalone
    // "Reply" field label was removed in the 15-Jul-2026 visual refresh).
    expect(find.text('Replying to: Corrected details'), findsOneWidget);
  });

  testWidgets('stale read snapshot refetches before acknowledging again', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _StaleReadSocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();

    expect(api.messageFetches, 2);
    expect(api.readThroughMessageIds, ['m5', 'm5']);
    expect(api.readVersions, ['1', '2']);
    expect(find.text('Full conversation message'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading keeps the page controls visible', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _host(ThemeMode.light, socialApi: _LoadingSocialApi()),
    );
    await tester.pump();
    expect(find.text('Social Inbox'), findsOneWidget);
    expect(find.byType(BrandLoadingView), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets(
    'older inbound messages can be selected for reply and reaction targets',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _EarlierSocialApi();
      await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('@buyer'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('Load earlier'));
      await tester.tap(find.text('Load earlier'));
      await tester.pumpAndSettle();
      expect(find.text('Earlier pricing question'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(find.text('Load earlier'), findsNothing);
      expect(find.text('Earlier pricing question'), findsOneWidget);

      final replyTarget = find.bySemanticsLabel(
        RegExp(r'Use as reply target\. Message: Earlier pricing question'),
      );
      final replyTargetSize = tester.getSize(replyTarget);
      expect(replyTargetSize.width, greaterThanOrEqualTo(44));
      expect(replyTargetSize.height, greaterThanOrEqualTo(44));
      await tester.tap(replyTarget);
      await tester.pump();
      expect(
        find.bySemanticsLabel(
          RegExp(
            r'Use as reply target\. Selected\. Message: Earlier pricing question',
          ),
        ),
        findsOneWidget,
      );

      final reactionTarget = find.bySemanticsLabel(
        RegExp(r'Use as reaction target\. Message: Earlier pricing question'),
      );
      await tester.tap(reactionTarget);
      await tester.pump();

      await tester.enterText(find.byType(TextField).last, 'The price is 499');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(api.replyTargets.last, 'm-old');

      await tester.tap(find.byTooltip('React to selected message'));
      await tester.pumpAndSettle();
      expect(api.reactionTargets.last, 'm-old');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('empty state is explicit', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final api = _EmptySocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    expect(find.text('No matching social activity'), findsOneWidget);
    expect(find.text('Show all activity'), findsOneWidget);
    expect(api.requestedPlatforms, contains('instagram'));

    await tester.tap(find.text('Show all activity'));
    await tester.pumpAndSettle();

    expect(api.requestedPlatforms.last, isNull);
    expect(find.text('No social activity yet'), findsOneWidget);
    expect(find.text('Show all activity'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('migration error is actionable', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _host(
        ThemeMode.light,
        socialApi: _ErrorSocialApi('social_inbox_not_migrated'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Social Inbox setup required'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reply retry reuses one provider operation key', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _SocialApi(replyFailures: 1);
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Thanks for writing');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(api.replyKeys, hasLength(2));
    expect(api.replyKeys[1], api.replyKeys[0]);
    expect(api.replyTargets, everyElement('m4'));
  });

  testWidgets(
    'transport-ambiguous reply keeps its operation key and honest copy',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 844);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final api = _AmbiguousSocialApi();
      await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
      await tester.pumpAndSettle();
      await tester.tap(find.text('@buyer'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, 'Please confirm');
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('connection ended before delivery was confirmed'),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byIcon(Icons.send_rounded));
      await tester.tap(find.byIcon(Icons.send_rounded));
      await tester.pumpAndSettle();
      expect(api.replyKeys, hasLength(2));
      expect(api.replyKeys[1], api.replyKeys[0]);
      expect(api.replyTargets, everyElement('m4'));
    },
  );

  testWidgets('purged-thread reply pops the sheet and refreshes the inbox', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _PurgedThreadSocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    final listCallsBeforeSend = api.listCalls;
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Hello after purge');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.send_rounded), findsNothing);
    expect(find.textContaining('no longer available'), findsOneWidget);
    expect(api.listCalls, greaterThan(listCallsBeforeSend));
    expect(tester.takeException(), isNull);
  });

  testWidgets('opening an already-purged thread closes with the honest snack', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _PurgedOnOpenSocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    final listCallsBeforeOpen = api.listCalls;
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();

    expect(find.byIcon(Icons.send_rounded), findsNothing);
    expect(find.textContaining('no longer available'), findsOneWidget);
    expect(api.listCalls, greaterThan(listCallsBeforeOpen));
    expect(tester.takeException(), isNull);
  });

  testWidgets('provider rejection renders the sanitized Meta reason', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _RejectedWithDetailsSocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byType(TextField).last,
      'Reply that Meta rejects',
    );
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Meta rejected the reply: No matching user found'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('connection-changed retry keeps the same operation key', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _ConnectionChangedSocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Retry-safe reply');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();
    expect(find.textContaining('Meta connection changed'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byIcon(Icons.send_rounded));
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(api.replyKeys, hasLength(2));
    expect(api.replyKeys[1], api.replyKeys[0]);
    expect(api.replyTargets, everyElement('m4'));
  });

  testWidgets('changing the reply target starts a new operation key', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _SocialApi(replyFailures: 1);
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Same reply body');
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    final olderTarget = find.bySemanticsLabel(
      RegExp(r'Use as reply target\. Message: Full conversation message'),
    );
    await tester.ensureVisible(olderTarget);
    await tester.tap(olderTarget);
    await tester.pump();
    await tester.tap(find.byIcon(Icons.send_rounded));
    await tester.pumpAndSettle();

    expect(api.replyKeys, hasLength(2));
    expect(api.replyKeys[1], isNot(api.replyKeys[0]));
    expect(api.replyTargets, ['m4', 'm1']);
  });

  testWidgets('server capability flags hide unsupported actions', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _host(ThemeMode.light, socialApi: _SocialApi(blocked: true)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();

    expect(
      find.text(
        'Reply is unavailable because this Meta account is disconnected. Ask an admin to reconnect it in Integration.',
      ),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.send_rounded), findsNothing);
  });

  testWidgets('320px keyboard keeps the social reply action visible', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 720);
    addTearDown(() {
      tester.view.viewInsets = const FakeViewPadding();
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_host(ThemeMode.dark));
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(EditableText).last);
    tester.view.viewInsets = const FakeViewPadding(bottom: 260);
    await tester.pump(const Duration(milliseconds: 300));

    final media = MediaQuery.of(tester.element(find.byType(SocialThreadSheet)));
    expect(
      tester.getRect(find.byIcon(Icons.send_rounded)).bottom,
      lessThanOrEqualTo(media.size.height - media.viewInsets.bottom),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('a new inbound capability snapshot reopens the composer', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(
      _host(ThemeMode.light, socialApi: _ReopenedSocialApi()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('@buyer'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.send_rounded), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('card reaction opens target selection before mutating', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _SocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Choose message to react'));
    await tester.pumpAndSettle();
    expect(find.byType(SocialThreadSheet), findsOneWidget);
    expect(api.reactionKeys, isEmpty);
    await tester.tap(find.byTooltip('React to selected message'));
    await tester.pumpAndSettle();
    expect(api.reactionKeys, hasLength(1));
    expect(api.reactionKeys.single, startsWith('social-reaction-t1-'));
    expect(api.reactionTargets.single, 'm4');
  });

  testWidgets('transport-ambiguous reaction retry reuses one operation key', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = _AmbiguousSocialApi();
    await tester.pumpWidget(_host(ThemeMode.light, socialApi: api));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Choose message to react'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('React to selected message'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('connection ended before delivery was confirmed'),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('React to selected message'));
    await tester.pumpAndSettle();
    expect(api.reactionKeys, hasLength(2));
    expect(api.reactionKeys[1], api.reactionKeys[0]);
    expect(api.reactionTargets, everyElement('m4'));
  });

  // ── the list gutter, one per band (`D-395`) ────────────────────────────────
  for (final band in const <({double width, double gutter, String name})>[
    (width: 1280, gutter: 28, name: 'desktop'),
    (width: 834, gutter: 20, name: 'tablet'),
    (width: 390, gutter: 16, name: 'mobile'),
  ]) {
    testWidgets(
      'the social inbox list is full bleed except the tablet split, on '
      '${band.name}',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = Size(band.width, 1000);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(_host(ThemeMode.light));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // THE LIST IS FULL BLEED on desktop and mobile — `58:452` and
        // `600:19315` both pad 0 — and only the tablet split `66:1442` insets by
        // the gutter. The first version of this test pinned the house 28/20/16
        // on all three bands, which is what let the divergence ship defended by
        // the suite rather than caught by it (`D-397`).
        final EdgeInsets pad =
            tester
                    .widget<PagedListView<SocialThread>>(
                      find.byKey(socialInboxBodyKey),
                    )
                    .padding!
                as EdgeInsets;
        expect(pad.left, band.name == 'tablet' ? 20 : 0);
        expect(pad.right, band.name == 'tablet' ? 20 : 0);
        expect(pad.top, band.name == 'mobile' ? 14 : 24);
        // The FAB reserve is on BOTH compact bands, not just mobile: `66:1407`
        // draws a Filters FAB too, and the screen's own `compact` is
        // `useCompactDataFilters` — everything below 1024.
        expect(pad.bottom, band.name == 'desktop' ? 24 : 104);

        // The 20 the list gave up is on the page header, where `300:13471`
        // draws it. Asserted on the Padding itself rather than on the title's
        // x: `PageHeaderRow` adds insets of its own, so a measured x would pin
        // that widget's internals instead of this screen's gutter.
        expect(find.text('Social Inbox'), findsOneWidget);
        final Iterable<EdgeInsets> headerPads = tester
            .widgetList<Padding>(
              find.ancestor(
                of: find.text('Social Inbox'),
                matching: find.byType(Padding),
              ),
            )
            .map((Padding w) => w.padding)
            .whereType<EdgeInsets>();
        expect(
          headerPads.where((EdgeInsets e) => e.left == 20 && e.right == 20),
          isNotEmpty,
          reason: 'the page header carries the 20 the list no longer does',
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  // ── G7 reflow sweep (SC 1.4.10 / SC 1.4.4) ────────────────────────────────
  //
  // The band-edge widths above (320/360/390/768/1024/1440) are a hand-picked
  // set that misses the pixel on either side of a breakpoint. `G7.widths`
  // straddles them deliberately — 599/600 and 1023/1024 — so a layout that
  // switches one pixel early is caught rather than assumed correct.
  //
  // SCOPE, stated so the omission is visible rather than silent: this pass
  // drives textScale 1.0 and 1.3 ONLY. `G7.textScales` also carries 2.0
  // (WCAG SC 1.4.4 asks for 200%); 2.0 is deliberately OUT OF SCOPE here and
  // is NOT evidence this screen reflows at 200% text. It stays unverified
  // until a later pass adds it.
  //
  // This is the inbox LIST only. The conversation sheet (`SocialThreadSheet`)
  // installs a 10-second `Timer.periodic` poll in `initState`, so sweeping it
  // inside one test body would leave pending timers at teardown; the sheet
  // needs its own sweep with its own disposal, not a widened loop here.
  const List<double> g7Scales = <double>[1.0, 1.3];

  testWidgets('G7: social inbox reflows at every supported width', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final report = G7Report();

    for (final double width in G7.widths) {
      for (final double scale in g7Scales) {
        // Drop the previous tree first: pumping a fresh `_host` over the old
        // one reconciles onto the SAME `SocialInboxPage` element and would
        // measure a screen that never re-ran `initState` at the new width.
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        tester.view.physicalSize = Size(width, width < 600 ? 844 : 900);

        // Derive from the view, then override only the scale. A bare
        // `MediaQueryData(textScaler: ...)` does NOT work here: `MaterialApp`
        // honours an ancestor MediaQuery wholesale, so the page would read
        // `size: 0` and take the compact branch at all eleven widths while
        // still laying out at the real width — a sweep that looks green and
        // measures one layout.
        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData.fromView(
              tester.view,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            child: _host(ThemeMode.light),
          ),
        );
        // One frame to mount, one to land the resolved list fetch, one more
        // past the 220ms scroll/entrance window so nothing is mid-animation.
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));

        final String label = '${width.toInt()}px @ ${scale}x';

        // Prove the scale actually reached the screen. `MaterialApp` rebuilds
        // MediaQuery from the view; it only inherits `textScaler` from an
        // ancestor as platform data, so without this the 1.3 rows could be
        // silently re-running the 1.0 case and passing for free.
        final MediaQueryData applied = MediaQuery.of(
          tester.element(find.byType(SocialInboxPage)),
        );
        report.check(
          (applied.textScaler.scale(14) - 14 * scale).abs() < 0.01,
          '$label: textScaler did not reach the page — 14sp resolved to '
          '${applied.textScaler.scale(14)}',
        );
        report.check(
          applied.size.width == width,
          '$label: width did not reach the page — got ${applied.size.width}',
        );
        // A screen that rendered nothing cannot overflow. Assert it is really
        // up before reading the absence of an exception as a pass.
        report.check(
          find.text('Social Inbox').evaluate().length == 1,
          '$label: the page did not render its header',
        );
        report.check(
          find.text('Price please').evaluate().length == 1,
          '$label: the seeded thread did not render',
        );

        // `takeException` clears the pending error each pass, so a non-null
        // here belongs to THIS width/scale. Caveat worth knowing when this
        // does go red: if more than one error fires in a single pass the
        // binding collapses them into a "Multiple exceptions (N)" summary and
        // the pixel counts move to the console dump above, not into `$boom`.
        final Object? boom = tester.takeException();
        report.check(boom == null, '$label: overflow — $boom');
      }
    }

    expect(report.passed, isTrue, reason: report.toString());
  });
}
