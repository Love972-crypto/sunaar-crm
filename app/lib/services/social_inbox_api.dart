import 'package:dio/dio.dart';

import 'api_client.dart';

class SocialThreadPage {
  const SocialThreadPage({
    required this.threads,
    required this.page,
    required this.limit,
    required this.total,
  });

  final List<SocialThread> threads;
  final int page;
  final int limit;
  final int total;
}

class SocialThread {
  const SocialThread({
    required this.id,
    required this.platform,
    required this.channelKind,
    required this.status,
    required this.unreadCount,
    required this.lastMessageAt,
    this.lastMessagePreview,
    this.externalUserId,
    this.displayName,
    this.username,
    this.avatarUrl,
    this.customerId,
    this.customerName,
    this.lastActivityType,
    this.messagingSurface,
    this.canReply,
    this.canReact,
    this.replyBlocker,
    this.reactionBlocker,
  });

  final String id;
  final String platform;
  final String channelKind;
  final String status;
  final int unreadCount;
  final String? lastMessagePreview;
  final DateTime lastMessageAt;
  final String? externalUserId;
  final String? displayName;
  final String? username;
  final String? avatarUrl;
  final String? customerId;
  final String? customerName;
  final String? lastActivityType;
  final bool? messagingSurface;
  final bool? canReply;
  final bool? canReact;
  final String? replyBlocker;
  final String? reactionBlocker;

  String get visibleActivityType {
    final activity = lastActivityType?.trim().toLowerCase();
    if (activity == null || activity.isEmpty) return channelKind;
    // `text` is a storage type; the thread kind carries the useful activity
    // label (message, comment or mention) for operators.
    return activity == 'text' ? channelKind : activity;
  }

  bool get replySupported => canReply == true;
  bool get reactionSupported => canReact == true;

  String get externalIdentityLabel {
    if (displayName?.trim().isNotEmpty == true) return displayName!.trim();
    if (username?.trim().isNotEmpty == true) return '@${username!.trim()}';
    return platform == 'instagram' ? 'Instagram contact' : 'Facebook contact';
  }

  String get identityLabel => externalIdentityLabel;

  String? get linkedLeadLabel => customerName?.trim().isNotEmpty == true
      ? customerName!.trim()
      : customerId == null
      ? null
      : 'Linked CRM lead';

  factory SocialThread.fromJson(Map<String, dynamic> json) => SocialThread(
    id: json['id']?.toString() ?? '',
    platform: json['platform']?.toString() ?? 'facebook',
    channelKind: json['channel_kind']?.toString() ?? 'dm',
    status: json['status']?.toString() ?? 'open',
    unreadCount: (json['unread_count'] as num?)?.toInt() ?? 0,
    lastMessagePreview: json['last_message_preview']?.toString(),
    lastMessageAt:
        DateTime.tryParse(json['last_message_at']?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
    externalUserId: json['external_user_id']?.toString(),
    displayName: json['display_name']?.toString(),
    username: json['username']?.toString(),
    avatarUrl: json['avatar_url']?.toString(),
    customerId: json['customer_id']?.toString(),
    customerName: json['customer_name']?.toString(),
    lastActivityType: json['last_activity_type']?.toString(),
    messagingSurface: json['messaging_surface'] as bool?,
    canReply: json['can_reply'] as bool?,
    canReact: json['can_react'] as bool?,
    replyBlocker: json['reply_blocker']?.toString(),
    reactionBlocker: json['reaction_blocker']?.toString(),
  );
}

class SocialMessage {
  const SocialMessage({
    required this.id,
    required this.platform,
    required this.externalMessageId,
    required this.direction,
    required this.messageType,
    required this.deliveryStatus,
    required this.occurredAt,
    this.body,
    this.parentExternalId,
    this.media = const [],
    this.isDeleted = false,
    this.isEdited = false,
    this.sentBy,
  });

  final String id;
  final String platform;
  final String externalMessageId;
  final String direction;
  final String messageType;
  final String deliveryStatus;
  final String? body;
  final String? parentExternalId;
  final List<Map<String, dynamic>> media;
  final bool isDeleted;
  final bool isEdited;
  final DateTime occurredAt;

  /// 'ai_agent' when an AI agent sent this reply (22-Aug-2026).
  final String? sentBy;

  bool get outbound => direction == 'outbound';
  bool get isAiReply => sentBy == 'ai_agent';

  /// Only a concrete, undeleted provider event can be used as a reply or
  /// reaction target. Capability/window checks remain server-authoritative;
  /// this guard prevents the UI from offering receipts, echoes, and tombstones.
  bool get eligibleInboundTarget {
    if (outbound || isDeleted || id.trim().isEmpty) return false;
    if (externalMessageId.trim().isEmpty &&
        parentExternalId?.trim().isNotEmpty != true) {
      return false;
    }
    return !const {
      'reaction',
      'delivery',
      'read',
      'message_edit',
      'message_delete',
    }.contains(messageType.trim().toLowerCase());
  }

  factory SocialMessage.fromJson(Map<String, dynamic> json) => SocialMessage(
    id: json['id']?.toString() ?? '',
    platform: json['platform']?.toString() ?? 'facebook',
    externalMessageId: json['external_message_id']?.toString() ?? '',
    direction: json['direction']?.toString() ?? 'inbound',
    messageType: json['message_type']?.toString() ?? 'text',
    deliveryStatus: json['delivery_status']?.toString() ?? 'received',
    body: json['body']?.toString(),
    parentExternalId: json['parent_external_id']?.toString(),
    media: (json['media'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => item.cast<String, dynamic>())
        .toList(growable: false),
    isDeleted: json['is_deleted'] == true,
    isEdited: json['is_edited'] == true,
    sentBy: json['sent_by']?.toString(),
    occurredAt:
        DateTime.tryParse(json['occurred_at']?.toString() ?? '') ??
        DateTime.fromMillisecondsSinceEpoch(0),
  );
}

class SocialMessagePage {
  const SocialMessagePage({
    required this.messages,
    this.nextBefore,
    this.readThroughMessageId,
    this.readVersion,
    this.canReply,
    this.canReact,
    this.replyBlocker,
    this.reactionBlocker,
  });
  final List<SocialMessage> messages;
  final String? nextBefore;
  final String? readThroughMessageId;
  final String? readVersion;
  final bool? canReply;
  final bool? canReact;
  final String? replyBlocker;
  final String? reactionBlocker;
}

class SocialCustomerLinkResult {
  const SocialCustomerLinkResult({
    required this.threadId,
    required this.customerId,
    required this.customerName,
    required this.linkedThreads,
  });

  final String threadId;
  final String customerId;
  final String customerName;
  final int linkedThreads;
}

class SocialInboxApi {
  SocialInboxApi(this._client);

  final ApiClient _client;

  Future<SocialThreadPage> list({
    int page = 1,
    int limit = 50,
    String? cursor,
    String? platform,
    String? kind,
    bool? unread,
    String? query,
  }) async {
    final response = await _client.dio.get(
      '/v1/social/inbox',
      queryParameters: {
        'page': page,
        'limit': limit,
        'cursor': ?cursor,
        'platform': ?platform,
        'kind': ?kind,
        if (unread != null) 'unread': '$unread',
        if (query?.trim().isNotEmpty == true) 'q': query!.trim(),
      },
    );
    final data = (response.data as Map).cast<String, dynamic>();
    return SocialThreadPage(
      threads: (data['threads'] as List? ?? const [])
          .whereType<Map>()
          .map((item) => SocialThread.fromJson(item.cast<String, dynamic>()))
          .toList(growable: false),
      page: (data['page'] as num?)?.toInt() ?? page,
      limit: (data['limit'] as num?)?.toInt() ?? limit,
      total: (data['total'] as num?)?.toInt() ?? 0,
    );
  }

  Future<SocialMessagePage> messages(String threadId, {String? before}) async {
    final response = await _client.dio.get(
      '/v1/social/inbox/$threadId/messages',
      queryParameters: {'limit': 50, 'before': ?before},
    );
    final data = (response.data as Map).cast<String, dynamic>();
    final messages = (data['messages'] as List? ?? const [])
        .whereType<Map>()
        .map((item) => SocialMessage.fromJson(item.cast<String, dynamic>()))
        .toList(growable: false);
    final capabilities = data['capabilities'] is Map
        ? (data['capabilities'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final readSnapshot = data['read_snapshot'] is Map
        ? (data['read_snapshot'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    return SocialMessagePage(
      messages: messages,
      nextBefore: data['next_before']?.toString(),
      readThroughMessageId: readSnapshot['through_message_id']?.toString(),
      readVersion: switch (readSnapshot['read_version']) {
        String value when value.trim().isNotEmpty => value.trim(),
        num value => value.toInt().toString(),
        _ => null,
      },
      canReply: capabilities['can_reply'] as bool?,
      canReact: capabilities['can_react'] as bool?,
      replyBlocker: capabilities['reply_blocker']?.toString(),
      reactionBlocker: capabilities['reaction_blocker']?.toString(),
    );
  }

  Future<void> markRead(
    String threadId, {
    required String throughMessageId,
    required String readVersion,
  }) async {
    await _client.dio.post(
      '/v1/social/inbox/$threadId/read',
      data: {
        'through_message_id': throughMessageId,
        'read_version': readVersion,
      },
    );
  }

  /// Links this provider identity to one already-visible CRM customer. The
  /// server applies the caller's CRM row scope and updates every thread for the
  /// identity atomically, so the client never creates a second lead here.
  Future<SocialCustomerLinkResult> linkCustomer(
    String threadId, {
    required String customerId,
  }) async {
    final response = await _client.dio.post(
      '/v1/social/inbox/$threadId/link-customer',
      data: {'customer_id': customerId},
    );
    final data = (response.data as Map).cast<String, dynamic>();
    final customer = data['customer'] is Map
        ? (data['customer'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    return SocialCustomerLinkResult(
      threadId: data['thread_id']?.toString() ?? threadId,
      customerId: customer['id']?.toString() ?? customerId,
      customerName: customer['name']?.toString() ?? 'CRM lead',
      linkedThreads: (data['linked_threads'] as num?)?.toInt() ?? 1,
    );
  }

  /// Best-effort read-after-write reconciliation for a transport-ambiguous
  /// link mutation. The list endpoint is the canonical visible-scope read API;
  /// a narrow query keeps this bounded while paging through same-name matches.
  Future<SocialThread?> findThreadById(
    String threadId, {
    required String platform,
    String? query,
    int maxPages = 4,
  }) async {
    var page = 1;
    while (page <= maxPages) {
      final result = await list(
        page: page,
        limit: 50,
        platform: platform,
        query: query,
      );
      for (final thread in result.threads) {
        if (thread.id == threadId) return thread;
      }
      if (page * result.limit >= result.total || result.threads.isEmpty) break;
      page += 1;
    }
    return null;
  }

  Future<bool> reply(
    String threadId,
    String text, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    final response = await _client.dio.post(
      '/v1/social/inbox/$threadId/reply',
      data: {
        'text': text.trim(),
        if (targetMessageId?.trim().isNotEmpty == true)
          'target_message_id': targetMessageId!.trim(),
      },
      options: Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
    final data = response.data;
    return data is Map && data['sync_pending'] == true;
  }

  Future<void> like(
    String threadId, {
    required String idempotencyKey,
    String? targetMessageId,
  }) async {
    await _client.dio.post(
      '/v1/social/inbox/$threadId/like',
      data: {
        if (targetMessageId?.trim().isNotEmpty == true)
          'target_message_id': targetMessageId!.trim(),
      },
      options: Options(headers: {'Idempotency-Key': idempotencyKey}),
    );
  }
}
