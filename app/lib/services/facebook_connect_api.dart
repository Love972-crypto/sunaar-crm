import 'package:dio/dio.dart';

import 'api_client.dart';

enum MetaConnectionTarget { facebook, instagram }

enum InstagramConnectionMethod {
  instagramBusiness('instagram_business'),
  facebookPage('facebook_page');

  const InstagramConnectionMethod(this.wireValue);

  final String wireValue;

  bool get requiresFacebookPage =>
      this == InstagramConnectionMethod.facebookPage;

  static InstagramConnectionMethod? tryParse(Object? value) {
    final normalized = value?.toString().trim().toLowerCase();
    for (final method in values) {
      if (method.wireValue == normalized) return method;
    }
    return null;
  }
}

/// The tenant's Facebook Page connection state, as returned by `/v1/social/facebook`.
/// The page access token is NEVER returned — only [pageTokenSet] (whether one is stored).
class FbConnection {
  const FbConnection({
    required this.connected,
    required this.status,
    required this.pageId,
    required this.pageTokenSet,
    required this.webhookUrl,
    required this.metaAppConfigured,
    required this.notMigrated,
    this.encryptionReady = false,
    this.missingMigrations = const [],
    this.pageName,
    this.permissions = const [],
    this.requiredPermissions = const [],
    this.missingPermissions = const [],
    this.pageTasks = const [],
    this.requiredPageTasks = const [],
    this.missingPageTasks = const [],
    this.subscribedFields = const [],
    this.requiredSubscribedFields = const [],
    this.missingSubscribedFields = const [],
    this.capabilities = const {},
    this.lastError,
    this.lastSyncedAt,
    this.operationsReady = false,
    this.publicTrafficApproved = false,
    this.businessLoginConfigured = false,
    this.instagramBusinessLoginConfigured = false,
    this.productionReady = false,
    this.deploymentReady = true,
    this.workersReady = true,
    this.missingWorkers = const [],
    this.ingestHealth = const MetaIngestHealth.unavailable(),
    this.subscriptionHealth,
    this.historyBackfill,
    this.instagram,
    this.subscribed = false,
    this.subscribeError,
  });

  /// True once a Page id + token are stored and the connection is active.
  final bool connected;
  final String? status;
  final String? pageId;
  final String? pageName;
  final bool pageTokenSet;

  /// The shared-app webhook URL (platform-level; same for every tenant).
  final String? webhookUrl;

  /// Whether the server has the shared Meta App secret + verify token set (owner env). When false,
  /// the page shows an honest "connect available after Meta setup" hint.
  final bool metaAppConfigured;

  /// Whether secure server-side credential encryption is configured. This
  /// fails closed when an older response omits the readiness flag.
  final bool encryptionReady;

  /// One or more durable Meta tables are not migrated yet. [missingMigrations]
  /// contains the exact owner-run SQL files; Connect remains unavailable.
  final bool notMigrated;
  final List<String> missingMigrations;

  final List<String> permissions;
  final List<String> requiredPermissions;
  final List<String> missingPermissions;
  final List<String> pageTasks;
  final List<String> requiredPageTasks;
  final List<String> missingPageTasks;
  final List<String> subscribedFields;
  final List<String> requiredSubscribedFields;
  final List<String> missingSubscribedFields;
  final Map<String, dynamic> capabilities;
  final String? lastError;
  final DateTime? lastSyncedAt;
  final bool operationsReady;
  final bool publicTrafficApproved;
  final bool businessLoginConfigured;
  final bool instagramBusinessLoginConfigured;
  final bool productionReady;
  bool get publicClientReady => businessLoginConfigured && productionReady;
  final bool deploymentReady;
  final bool workersReady;
  final List<String> missingWorkers;
  final MetaIngestHealth ingestHealth;
  final MetaSubscriptionHealth? subscriptionHealth;
  final MetaHistoryImportState? historyBackfill;
  final FbInstagramConnection? instagram;

  /// Whether the shared Anvatrix app got subscribed during OAuth completion. False on a plain GET;
  /// [subscribeError] explains an immediate subscription failure.
  final bool subscribed;
  final String? subscribeError;

  factory FbConnection.fromResponse(Map<String, dynamic> data) {
    final f = (data['facebook'] as Map?)?.cast<String, dynamic>() ?? const {};
    final rawStatus = f['status']?.toString();
    final normalizedStatus = rawStatus?.trim().toLowerCase();
    final connectionVisible =
        f['connected'] == true ||
        normalizedStatus == 'active' ||
        normalizedStatus == 'token_expired';
    return FbConnection(
      connected: connectionVisible && f['connected'] == true,
      status: connectionVisible ? rawStatus : null,
      pageId: connectionVisible ? f['page_id'] as String? : null,
      pageName: connectionVisible ? f['page_name'] as String? : null,
      pageTokenSet: connectionVisible && f['page_token_set'] == true,
      webhookUrl: f['webhook_url'] as String?,
      metaAppConfigured: f['meta_app_configured'] == true,
      encryptionReady: f['encryption_ready'] == true,
      notMigrated: data['not_migrated'] == true,
      missingMigrations: _stringList(data['missing_migrations']),
      permissions: connectionVisible ? _stringList(f['permissions']) : const [],
      requiredPermissions: _stringList(f['required_permissions']),
      missingPermissions: _stringList(f['missing_permissions']),
      pageTasks: connectionVisible ? _stringList(f['page_tasks']) : const [],
      requiredPageTasks: _stringList(f['required_page_tasks']),
      missingPageTasks: _stringList(f['missing_page_tasks']),
      subscribedFields: connectionVisible
          ? _stringList(f['subscribed_fields'])
          : const [],
      requiredSubscribedFields: _stringList(f['required_subscribed_fields']),
      missingSubscribedFields: _stringList(f['missing_subscribed_fields']),
      capabilities: connectionVisible && f['capabilities'] is Map
          ? (f['capabilities'] as Map).cast<String, dynamic>()
          : const {},
      lastError: connectionVisible ? f['last_error']?.toString() : null,
      lastSyncedAt: connectionVisible
          ? DateTime.tryParse(f['last_synced_at']?.toString() ?? '')
          : null,
      operationsReady: connectionVisible && f['operations_ready'] == true,
      publicTrafficApproved: f['public_traffic_approved'] == true,
      businessLoginConfigured: f['business_login_configured'] == true,
      instagramBusinessLoginConfigured:
          f['instagram_business_login_configured'] == true,
      productionReady: connectionVisible && f['production_ready'] == true,
      deploymentReady: f['deployment_ready'] != false,
      workersReady: f['workers_ready'] != false,
      missingWorkers: _workerList(f['missing_workers']),
      ingestHealth: MetaIngestHealth.fromJson(f['ingest_health']),
      subscriptionHealth: connectionVisible
          ? MetaSubscriptionHealth.tryParse(f['subscription_health'])
          : null,
      historyBackfill: connectionVisible
          ? MetaHistoryImportState.tryParse(f['history_backfill'])
          : null,
      instagram: f['instagram'] is Map
          ? FbInstagramConnection.fromJson(
              (f['instagram'] as Map).cast<String, dynamic>(),
            )
          : null,
      subscribed: data['subscribed'] == true,
      subscribeError: data['subscribe_error'] as String?,
    );
  }

  /// Parses the standalone `/v1/social/instagram` contract into the existing
  /// page-state wrapper without inventing or reading Facebook connection data.
  factory FbConnection.fromInstagramResponse(Map<String, dynamic> data) {
    final i = (data['instagram'] as Map?)?.cast<String, dynamic>() ?? const {};
    final instagram = FbInstagramConnection.fromJson(i);
    return FbConnection(
      connected: false,
      status: null,
      pageId: null,
      pageTokenSet: false,
      webhookUrl: i['webhook_url'] as String?,
      metaAppConfigured: i['meta_app_configured'] == true,
      encryptionReady: i['encryption_ready'] == true,
      notMigrated: data['not_migrated'] == true,
      missingMigrations: _stringList(data['missing_migrations']),
      publicTrafficApproved: i['public_traffic_approved'] == true,
      instagramBusinessLoginConfigured: i['business_login_configured'] == true,
      deploymentReady: i['deployment_ready'] != false,
      workersReady: i['workers_ready'] != false,
      missingWorkers: _workerList(i['missing_workers']),
      instagram: instagram,
      subscribed: data['subscribed'] == true,
      subscribeError: data['subscribe_error'] as String?,
    );
  }
}

/// Safe projection of the background provider subscription read-back/repair.
/// Lease owners, retry cursors, account IDs, and provider text remain server-only.
class MetaSubscriptionHealth {
  const MetaSubscriptionHealth({
    required this.status,
    this.lastCheckedAt,
    this.blockerCode,
  });

  final String status;
  final DateTime? lastCheckedAt;
  final String? blockerCode;

  bool get healthy => status == 'healthy';
  bool get checking => status == 'running';
  bool get retrying => status == 'retry';

  static const _safeStatuses = {'healthy', 'running', 'retry', 'blocked_token'};
  static const _safeBlockers = {
    'permission_missing',
    'provider_unavailable',
    'subscriptions_incomplete',
    'token_expired',
  };

  static MetaSubscriptionHealth? tryParse(Object? value) {
    if (value is! Map) return null;
    final data = value.cast<Object?, Object?>();
    final status = data['status']?.toString().trim().toLowerCase() ?? '';
    if (!_safeStatuses.contains(status)) return null;
    final blocker = data['blocker']?.toString().trim().toLowerCase();
    return MetaSubscriptionHealth(
      status: status,
      lastCheckedAt: DateTime.tryParse(
        data['last_checked_at']?.toString().trim() ?? '',
      ),
      blockerCode: _safeBlockers.contains(blocker) ? blocker : null,
    );
  }
}

/// Sanitized health for the durable Lead Ads and Social Inbox ingest queues.
///
/// The server deliberately exposes counts only. Provider errors, external IDs,
/// Page IDs, tokens, and retry timestamps never enter this model or the UI.
class MetaIngestHealth {
  const MetaIngestHealth({
    required this.available,
    required this.needsAction,
    required this.lead,
    required this.social,
    required this.total,
  });

  const MetaIngestHealth.unavailable()
    : available = false,
      needsAction = false,
      lead = const MetaIngestQueueCounts(),
      social = const MetaIngestQueueCounts(),
      total = const MetaIngestQueueCounts();

  final bool available;
  final bool needsAction;
  final MetaIngestQueueCounts lead;
  final MetaIngestQueueCounts social;
  final MetaIngestQueueCounts total;

  int get retryable => total.retryable;

  factory MetaIngestHealth.fromJson(Object? value) {
    if (value is! Map) return const MetaIngestHealth.unavailable();
    final data = value.cast<Object?, Object?>();
    return MetaIngestHealth(
      available: data['available'] == true,
      needsAction: data['needs_action'] == true,
      lead: MetaIngestQueueCounts.fromJson(data['lead']),
      social: MetaIngestQueueCounts.fromJson(data['social']),
      total: MetaIngestQueueCounts.fromJson(data['total']),
    );
  }
}

class MetaIngestQueueCounts {
  const MetaIngestQueueCounts({
    this.pending = 0,
    this.retrying = 0,
    this.blocked = 0,
    this.failed = 0,
    this.retryable = 0,
  });

  final int pending;
  final int retrying;
  final int blocked;
  final int failed;
  final int retryable;

  factory MetaIngestQueueCounts.fromJson(Object? value) {
    if (value is! Map) return const MetaIngestQueueCounts();
    final data = value.cast<Object?, Object?>();
    return MetaIngestQueueCounts(
      pending: _nonNegativeInt(data['pending']),
      retrying: _nonNegativeInt(data['retrying']),
      blocked: _nonNegativeInt(data['blocked']),
      failed: _nonNegativeInt(data['failed']),
      retryable: _nonNegativeInt(data['retryable']),
    );
  }
}

/// Safe, customer-facing summary of the bounded conversation-history import.
///
/// The API deliberately omits provider cursors, message identifiers, leases,
/// and raw errors. Keep this model equally narrow so an unexpected response
/// cannot accidentally reach the Meta setup UI.
class MetaHistoryImportState {
  const MetaHistoryImportState({
    required this.status,
    this.messagesEnqueued = 0,
    this.messagesSkipped = 0,
    this.completedAt,
    this.blockerCode,
  });

  final String status;
  final int messagesEnqueued;
  final int messagesSkipped;
  final DateTime? completedAt;
  final String? blockerCode;

  static const _safeBlockerCodes = {
    'connection_inactive',
    'cursor_stalled',
    'permission_missing',
    'provider_permanent',
    'provider_transient',
    'retry_exhausted',
    'token_expired',
  };

  /// Returns null for older deployments that do not expose history status.
  static MetaHistoryImportState? tryParse(Object? value) {
    if (value is! Map) return null;
    final data = value.cast<Object?, Object?>();
    final status = data['status']?.toString().trim().toLowerCase() ?? '';
    if (status.isEmpty) return null;
    final blocker = data['blocker']?.toString().trim().toLowerCase();
    return MetaHistoryImportState(
      status: status,
      messagesEnqueued: _nonNegativeInt(data['messages_enqueued']),
      messagesSkipped: _nonNegativeInt(data['messages_skipped']),
      completedAt: DateTime.tryParse(
        data['completed_at']?.toString().trim() ?? '',
      ),
      blockerCode: _safeBlockerCodes.contains(blocker) ? blocker : null,
    );
  }
}

int _nonNegativeInt(Object? value) {
  final parsed = value is num
      ? value.toInt()
      : int.tryParse(value?.toString() ?? '') ?? 0;
  return parsed < 0 ? 0 : parsed;
}

List<String> _stringList(Object? value) => (value as List? ?? const [])
    .map((item) => item.toString())
    .where((item) => item.isNotEmpty)
    .toList(growable: false);

List<String> _workerList(Object? value) {
  const safe = {
    'leadgen',
    'social_inbox',
    'webhook_spool',
    'subscription_repair',
  };
  return _stringList(value)
      .map((item) => item.trim().toLowerCase())
      .where(safe.contains)
      .toSet()
      .toList(growable: false);
}

class FbInstagramConnection {
  const FbInstagramConnection({
    required this.connected,
    this.status,
    this.businessId,
    this.username,
    this.permissions = const [],
    this.requiredPermissions = const [],
    this.missingPermissions = const [],
    this.requiredPagePermissions = const [],
    this.missingPagePermissions = const [],
    this.pageTasks = const [],
    this.requiredPageTasks = const [],
    this.missingPageTasks = const [],
    this.subscribedFields = const [],
    this.requiredSubscribedFields = const [],
    this.missingSubscribedFields = const [],
    this.lastError,
    this.lastSyncedAt,
    this.operationsReady = false,
    this.publicTrafficApproved = false,
    this.businessLoginConfigured = false,
    this.productionReady = false,
    this.deploymentReady = true,
    this.workersReady = true,
    this.missingWorkers = const [],
    this.ingestHealth = const MetaIngestHealth.unavailable(),
    this.subscriptionHealth,
    this.historyBackfill,
    this.connectionMethod,
    this.requiresFacebookPage = true,
    this.instagramBusinessLoginConfigured,
    this.facebookPageLoginConfigured,
  });

  final bool connected;
  final String? status;
  final String? businessId;
  final String? username;
  final List<String> permissions;
  final List<String> requiredPermissions;
  final List<String> missingPermissions;
  final List<String> requiredPagePermissions;
  final List<String> missingPagePermissions;
  final List<String> pageTasks;
  final List<String> requiredPageTasks;
  final List<String> missingPageTasks;
  final List<String> subscribedFields;
  final List<String> requiredSubscribedFields;
  final List<String> missingSubscribedFields;
  final String? lastError;
  final DateTime? lastSyncedAt;
  final bool operationsReady;
  final bool publicTrafficApproved;
  final bool businessLoginConfigured;
  final bool productionReady;
  bool get publicClientReady => activeLoginMethodConfigured && productionReady;
  final bool deploymentReady;
  final bool workersReady;
  final List<String> missingWorkers;
  final MetaIngestHealth ingestHealth;
  final MetaSubscriptionHealth? subscriptionHealth;
  final MetaHistoryImportState? historyBackfill;
  final InstagramConnectionMethod? connectionMethod;
  final bool requiresFacebookPage;

  /// Null means an older server omitted the per-method readiness contract.
  /// Such responses may keep the existing Facebook-Page flow available, but
  /// must never invent support for page-less Instagram Business Login.
  final bool? instagramBusinessLoginConfigured;
  final bool? facebookPageLoginConfigured;

  InstagramConnectionMethod? get effectiveConnectionMethod =>
      connectionMethod ??
      (connected ? InstagramConnectionMethod.facebookPage : null);

  bool isLoginMethodConfigured(InstagramConnectionMethod method) =>
      switch (method) {
        InstagramConnectionMethod.instagramBusiness =>
          instagramBusinessLoginConfigured ?? false,
        InstagramConnectionMethod.facebookPage =>
          facebookPageLoginConfigured ?? businessLoginConfigured,
      };

  bool get anyLoginMethodConfigured =>
      isLoginMethodConfigured(InstagramConnectionMethod.instagramBusiness) ||
      isLoginMethodConfigured(InstagramConnectionMethod.facebookPage);

  bool get activeLoginMethodConfigured {
    final method = effectiveConnectionMethod;
    return method != null && isLoginMethodConfigured(method);
  }

  factory FbInstagramConnection.fromJson(Map<String, dynamic> data) {
    final rawStatus = data['status']?.toString();
    final normalizedStatus = rawStatus?.trim().toLowerCase();
    final connectionVisible =
        data['connected'] == true ||
        normalizedStatus == 'active' ||
        normalizedStatus == 'token_expired';
    final parsedMethod = InstagramConnectionMethod.tryParse(
      data['connection_method'],
    );
    // Every historical Instagram connection used the Page-linked flow. Keep
    // those tenants working when an older payload omits the new discriminator.
    final connectionMethod =
        parsedMethod ??
        (connectionVisible ? InstagramConnectionMethod.facebookPage : null);
    final requiresFacebookPage = data['requires_facebook_page'] is bool
        ? data['requires_facebook_page'] == true
        : connectionMethod?.requiresFacebookPage ?? true;
    return FbInstagramConnection(
      connected: connectionVisible && data['connected'] == true,
      status: connectionVisible ? rawStatus : null,
      businessId: connectionVisible ? data['business_id']?.toString() : null,
      username: connectionVisible ? data['username']?.toString() : null,
      permissions: connectionVisible
          ? _stringList(data['permissions'])
          : const [],
      requiredPermissions: _stringList(data['required_permissions']),
      missingPermissions: _stringList(data['missing_permissions']),
      requiredPagePermissions: _stringList(data['required_page_permissions']),
      missingPagePermissions: _stringList(data['missing_page_permissions']),
      pageTasks: connectionVisible ? _stringList(data['page_tasks']) : const [],
      requiredPageTasks: _stringList(data['required_page_tasks']),
      missingPageTasks: _stringList(data['missing_page_tasks']),
      subscribedFields: connectionVisible
          ? _stringList(data['subscribed_fields'])
          : const [],
      requiredSubscribedFields: _stringList(data['required_subscribed_fields']),
      missingSubscribedFields: _stringList(data['missing_subscribed_fields']),
      lastError: connectionVisible ? data['last_error']?.toString() : null,
      lastSyncedAt: connectionVisible
          ? DateTime.tryParse(data['last_synced_at']?.toString() ?? '')
          : null,
      operationsReady: connectionVisible && data['operations_ready'] == true,
      publicTrafficApproved: data['public_traffic_approved'] == true,
      businessLoginConfigured: data['business_login_configured'] == true,
      productionReady: connectionVisible && data['production_ready'] == true,
      deploymentReady: data['deployment_ready'] != false,
      workersReady: data['workers_ready'] != false,
      missingWorkers: _workerList(data['missing_workers']),
      ingestHealth: MetaIngestHealth.fromJson(data['ingest_health']),
      subscriptionHealth: connectionVisible
          ? MetaSubscriptionHealth.tryParse(data['subscription_health'])
          : null,
      historyBackfill: connectionVisible
          ? MetaHistoryImportState.tryParse(data['history_backfill'])
          : null,
      connectionMethod: connectionMethod,
      requiresFacebookPage: requiresFacebookPage,
      instagramBusinessLoginConfigured:
          data.containsKey('instagram_business_login_configured')
          ? data['instagram_business_login_configured'] == true
          : null,
      facebookPageLoginConfigured:
          data.containsKey('facebook_page_login_configured')
          ? data['facebook_page_login_configured'] == true
          : null,
    );
  }
}

class FbOAuthStart {
  const FbOAuthStart({
    required this.authUrl,
    required this.redirectUri,
    required this.expiresIn,
    required this.usingBusinessLogin,
  });

  final String authUrl;
  final String redirectUri;
  final int expiresIn;
  final bool usingBusinessLogin;

  factory FbOAuthStart.fromJson(Map<String, dynamic> data) => FbOAuthStart(
    authUrl: data['auth_url'] as String? ?? '',
    redirectUri: data['redirect_uri'] as String? ?? '',
    expiresIn: (data['expires_in'] as num?)?.toInt() ?? 0,
    usingBusinessLogin: data['using_business_login'] == true,
  );
}

class FbPageChoice {
  const FbPageChoice({
    required this.id,
    required this.name,
    required this.tasks,
    required this.perms,
    this.instagram,
  });

  final String id;
  final String name;
  final List<String> tasks;
  final List<String> perms;
  final FbInstagramChoice? instagram;

  factory FbPageChoice.fromJson(Map<String, dynamic> data) => FbPageChoice(
    id: data['id']?.toString() ?? '',
    name: data['name']?.toString() ?? '',
    tasks: (data['tasks'] as List? ?? const [])
        .map((x) => x.toString())
        .toList(),
    perms: (data['perms'] as List? ?? const [])
        .map((x) => x.toString())
        .toList(),
    instagram: data['instagram'] is Map
        ? FbInstagramChoice.fromJson(
            (data['instagram'] as Map).cast<String, dynamic>(),
          )
        : null,
  );
}

class FbInstagramChoice {
  const FbInstagramChoice({required this.id, this.username});

  final String id;
  final String? username;

  factory FbInstagramChoice.fromJson(Map<String, dynamic> data) =>
      FbInstagramChoice(
        id: data['id']?.toString() ?? '',
        username: data['username']?.toString(),
      );
}

class FbOAuthComplete {
  const FbOAuthComplete({
    required this.needsPageSelection,
    required this.pages,
    this.connection,
  });

  final bool needsPageSelection;
  final List<FbPageChoice> pages;
  final FbConnection? connection;

  factory FbOAuthComplete.fromJson(Map<String, dynamic> data) =>
      FbOAuthComplete(
        needsPageSelection: data['needs_page_selection'] == true,
        pages: (data['pages'] as List? ?? const [])
            .whereType<Map>()
            .map((x) => FbPageChoice.fromJson(x.cast<String, dynamic>()))
            .where((x) => x.id.isNotEmpty)
            .toList(),
        connection: data['facebook'] is Map
            ? FbConnection.fromResponse(data)
            : data['instagram'] is Map
            ? FbConnection.fromInstagramResponse(data)
            : null,
      );
}

/// Admin API for connecting the tenant's Facebook Page to the shared Anvatrix Meta App. The only
/// tenant-facing setup path is Meta OAuth; credentials are exchanged and encrypted server-side.
class FacebookConnectApi {
  FacebookConnectApi(this._client);

  final ApiClient _client;

  /// `GET /v1/social/facebook` — the current connection state (masked).
  Future<FbConnection> get() async {
    final res = await _client.dio.get('/v1/social/facebook');
    return FbConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  /// `GET /v1/social/instagram` — independent Instagram connection state.
  Future<FbConnection> getInstagram() async {
    final res = await _client.dio.get('/v1/social/instagram');
    return FbConnection.fromInstagramResponse(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  /// `DELETE /v1/social/facebook` — disconnect (clears the stored connection + token).
  /// `POST /v1/social/facebook/oauth/start` - returns the Meta Login URL.
  Future<FbOAuthStart> startOAuth({String? pageId}) async {
    return _startOAuth('facebook', pageId: pageId);
  }

  Future<FbOAuthStart> startInstagramOAuth({
    required InstagramConnectionMethod loginMethod,
    String? pageId,
  }) async {
    return _startOAuth(
      'instagram',
      pageId: pageId,
      instagramLoginMethod: loginMethod,
    );
  }

  Future<FbOAuthStart> _startOAuth(
    String platform, {
    String? pageId,
    InstagramConnectionMethod? instagramLoginMethod,
  }) async {
    final body = <String, dynamic>{};
    if (platform == 'instagram' && instagramLoginMethod != null) {
      body['login_method'] = instagramLoginMethod.wireValue;
    }
    if (pageId != null && pageId.trim().isNotEmpty) {
      body['page_id'] = pageId.trim();
    }
    final res = await _client.dio.post(
      '/v1/social/$platform/oauth/start',
      data: body,
    );
    return FbOAuthStart.fromJson((res.data as Map).cast<String, dynamic>());
  }

  /// `POST /v1/social/facebook/oauth/complete` - finalizes the OAuth result.
  Future<FbOAuthComplete> completeOAuth({
    required String resultId,
    String? pageId,
  }) async {
    return _completeOAuth('facebook', resultId: resultId, pageId: pageId);
  }

  Future<FbOAuthComplete> completeInstagramOAuth({
    required String resultId,
    String? pageId,
  }) async {
    return _completeOAuth('instagram', resultId: resultId, pageId: pageId);
  }

  Future<FbOAuthComplete> _completeOAuth(
    String platform, {
    required String resultId,
    String? pageId,
  }) async {
    final body = <String, dynamic>{'result_id': resultId};
    if (pageId != null && pageId.trim().isNotEmpty) {
      body['page_id'] = pageId.trim();
    }
    final res = await _client.dio.post(
      '/v1/social/$platform/oauth/complete',
      data: body,
      // Completion runs Meta token exchange + Page discovery + webhook
      // subscription server-side, and an exact retry deliberately waits on the
      // in-flight first attempt's tenant lock before replaying its saved
      // outcome. The client-wide 20s receive timeout aborts that wait and
      // shows a false "could not finish" error even though the server commits
      // moments later (the page shows connected after a hard refresh).
      options: Options(receiveTimeout: const Duration(seconds: 75)),
    );
    return FbOAuthComplete.fromJson((res.data as Map).cast<String, dynamic>());
  }

  Future<FbConnection> disconnect() async {
    final res = await _client.dio.delete('/v1/social/facebook');
    return FbConnection.fromResponse((res.data as Map).cast<String, dynamic>());
  }

  Future<FbConnection> disconnectInstagram() async {
    final res = await _client.dio.delete('/v1/social/instagram');
    return FbConnection.fromInstagramResponse(
      (res.data as Map).cast<String, dynamic>(),
    );
  }

  /// Requeues only server-approved, current-connection failed deliveries.
  /// The endpoint accepts no IDs or selectors, so a tenant admin cannot replay
  /// another connection generation or inspect provider errors.
  Future<int> retryFailedDeliveries() async {
    return _retryFailedDeliveries('facebook');
  }

  Future<int> retryFailedInstagramDeliveries() async {
    return _retryFailedDeliveries('instagram');
  }

  Future<int> _retryFailedDeliveries(String platform) async {
    final res = await _client.dio.post(
      '/v1/social/$platform/retry-failed',
      data: <String, dynamic>{},
    );
    final data = (res.data as Map?)?.cast<String, dynamic>() ?? const {};
    final requeued = (data['requeued'] as Map?)?.cast<String, dynamic>();
    return _nonNegativeInt(requeued?['total']);
  }
}
