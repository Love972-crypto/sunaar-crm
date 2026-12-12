import 'package:dio/dio.dart';

import '../core/env.dart';
import '../core/snackbars.dart';
import '../models/user.dart';
import '../state/app_state.dart';
import 'offline_queue.dart';

/// Centralised HTTP client (Finalblueprint §4.2 — `dio`). One [ApiClient] is
/// created at startup and shared via `provider`. It:
///   • points at [Env.apiBaseUrl]                                    (Day-11 T1)
///   • injects `Authorization: Bearer <accessToken>` from [AppState]  (Day-11 T1)
///   • on a 401, transparently calls `/auth/refresh` ONCE, stores the rotated
///     tokens, and replays the original request                      (Day-11 T3)
///
/// Note: the backend mounts auth UNVERSIONED (`/auth/...`, not `/v1/auth/...`),
/// while the CRM resource API is versioned (`/v1/...`) — src/server.js. Callers
/// therefore pass full paths (e.g. `/auth/login`, `/v1/customers`).
class ApiClient {
  // A private field can't be a public named formal, so it is assigned in the initializer.
  ApiClient(this._appState, {OfflineQueue? offlineQueue})
    // ignore: prefer_initializing_formals
    : _offlineQueue = offlineQueue {
    final options = BaseOptions(
      baseUrl: Env.apiBaseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      headers: const {'content-type': 'application/json'},
    );

    _dio = Dio(options);

    // A SEPARATE, interceptor-free client used ONLY to call `/auth/refresh`, so a
    // 401 returned by the refresh call itself can never recurse into this logic.
    _refreshDio = Dio(options);

    _dio.interceptors.add(
      InterceptorsWrapper(onRequest: _onRequest, onError: _onError),
    );
  }

  final AppState _appState;
  final OfflineQueue? _offlineQueue;
  late final Dio _dio;
  late final Dio _refreshDio;

  /// Set by main.dart once the ConnectivityController exists — fired after a write
  /// is queued offline so the shell's "N pending" indicator updates instantly.
  void Function()? onQueued;

  /// Single-flight guard: N concurrent 401s trigger exactly ONE refresh.
  Future<bool>? _refreshing;

  /// The configured Dio instance for making requests (auth + refresh applied).
  Dio get dio => _dio;

  void _onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    // Long-running call/recording operations pin the access token that belonged to the
    // tenant:user session at operation start. Never overwrite it with a newly logged-in user's
    // token if the shared device changes session while an upload is still in flight.
    if (options.extra['__pinned_auth'] != true) {
      final token = _appState.accessToken;
      if (token != null && token.isNotEmpty) {
        options.headers['authorization'] = 'Bearer $token';
      }
    }
    handler.next(options);
  }

  Future<void> _onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    final isRefreshCall = err.requestOptions.path.contains('/auth/refresh');
    final isPinnedAuth = err.requestOptions.extra['__pinned_auth'] == true;

    // ── D192 offline queue ─────────────────────────────────────────────────────
    // A network failure on a request the caller marked `queueable` (which by
    // contract carries an Idempotency-Key) is not a real error — persist it and
    // ACK it as "queued" so the UI treats it as saved; it replays on reconnect
    // (the server dedups the Idempotency-Key, so a lost-ack replay is a no-op).
    if (_offlineQueue != null &&
        _isNetworkError(err) &&
        _isQueueable(err.requestOptions)) {
      final queued = await _tryEnqueue(err.requestOptions);
      if (queued) {
        onQueued?.call();
        return handler.resolve(
          Response(
            requestOptions: err.requestOptions,
            statusCode: 202,
            data: {'queued': true},
          ),
        );
      }
    }

    // ── 429 rate-limit ─────────────────────────────────────────────────────────
    // Handled BEFORE the 401/connectionError logic: the backend now emits per-tenant
    // 429s with a `Retry-After`. We surface ONE root-overlay toast and stash the
    // parsed cooldown so a caller (e.g. the punch screen) can drive a live countdown.
    if (err.response?.statusCode == 429) {
      final ra =
          int.tryParse(err.response?.headers.value('retry-after') ?? '') ?? 60;
      // Clamp client-side so a misconfigured backend can't lock the user out.
      final secs = ra.clamp(1, 120);

      // A rate window on the refresh path is NOT an auth failure — never clear the
      // session / log the user out here. Just let the original error propagate.
      if (isRefreshCall) return handler.next(err);

      // Flag so a page with its own 429 catch doesn't ALSO toast (double-toast),
      // and expose the cooldown so it can show a precise countdown.
      err.requestOptions.extra['__429_toasted'] = true;
      err.requestOptions.extra['__429_retry_after'] = secs;
      AppSnack.globalWarning('Too many requests — try again in ${secs}s');
      return handler.next(err);
    }

    final isUnauthorized = err.response?.statusCode == 401;
    final alreadyRetried = err.requestOptions.extra['__retried'] == true;
    final haveRefreshToken = _appState.refreshToken?.isNotEmpty ?? false;

    // A pinned request belongs to the session that started it. If that credential expires, fail
    // and let call sync retry; refreshing with the *current* user's refresh token would cross the
    // tenant/user boundary on a shared phone.
    if (!isUnauthorized ||
        isRefreshCall ||
        isPinnedAuth ||
        alreadyRetried ||
        !haveRefreshToken) {
      return handler.next(err);
    }

    bool refreshed;
    try {
      refreshed = await _refreshTokenSingleFlight();
    } on _TransientRefreshError {
      // A TRANSIENT refresh failure (rate-limit / connection reset — e.g. the web
      // ERR_CONNECTION_RESET artifact / timeout) is NOT a dead session. Keep the user logged in
      // and just surface the original error so they can retry — never force a logout on a network
      // blip. (Was: ANY refresh error cleared the session → an expired-token action like "add lead"
      // both failed AND logged the user out.)
      return handler.next(err);
    }
    if (!refreshed) {
      await _appState.clearSafely(); // fence movement before dead-session clear
      return handler.next(err);
    }

    // Replay the original request once, with the rotated access token.
    try {
      final opts = err.requestOptions;
      opts.extra['__retried'] = true;
      opts.headers['authorization'] = 'Bearer ${_appState.accessToken}';
      final response = await _dio.fetch(opts);
      return handler.resolve(response);
    } on DioException catch (retryErr) {
      return handler.next(retryErr);
    }
  }

  // A transport-class failure (device offline, DNS, reset, timeout) — NOT an HTTP
  // status. These are the only errors safe to queue-and-replay.
  static bool _isNetworkError(DioException err) =>
      err.type == DioExceptionType.connectionError ||
      err.type == DioExceptionType.connectionTimeout ||
      err.type == DioExceptionType.sendTimeout ||
      err.type == DioExceptionType.receiveTimeout;

  // Queueable = caller opted in AND it's a mutation AND it carries an Idempotency-Key
  // (the replay-safety contract). A GET or a keyless write is never queued.
  static bool _isQueueable(RequestOptions o) {
    if (o.extra['queueable'] != true) return false;
    final m = o.method.toUpperCase();
    if (m != 'POST' && m != 'PATCH' && m != 'PUT') return false;
    return _idemKeyOf(o) != null;
  }

  static String? _idemKeyOf(RequestOptions o) {
    for (final e in o.headers.entries) {
      if (e.key.toLowerCase() == 'idempotency-key') {
        final v = e.value?.toString();
        if (v != null && v.isNotEmpty) return v;
      }
    }
    return null;
  }

  Future<bool> _tryEnqueue(RequestOptions o) async {
    final key = _idemKeyOf(o);
    if (key == null) return false;
    try {
      await _offlineQueue!.enqueue(
        QueuedRequest(
          id: key, // the Idempotency-Key doubles as the queue-dedupe id
          method: o.method.toUpperCase(),
          path: o.path,
          headers: Map<String, dynamic>.from(o.headers),
          data: o.data,
          createdAtMs: DateTime.now().millisecondsSinceEpoch,
          label: (o.extra['queueLabel'] ?? 'Change').toString(),
        ),
      );
      return true;
    } catch (_) {
      return false; // a storage hiccup must never swallow the original error silently as "queued"
    }
  }

  Future<bool> _refreshTokenSingleFlight() {
    final inFlight = _refreshing;
    if (inFlight != null) return inFlight;
    final future = _doRefresh().whenComplete(() => _refreshing = null);
    _refreshing = future;
    return future;
  }

  Future<bool> _doRefresh() async {
    final refreshToken = _appState.refreshToken;
    if (refreshToken == null || refreshToken.isEmpty) return false;
    try {
      final res = await _refreshDio.post(
        '/auth/refresh',
        data: {'refresh_token': refreshToken},
      );
      final data = res.data;
      if (data is! Map) return false;
      final newAccess = data['access_token'] as String?;
      final newRefresh = data['refresh_token'] as String?;
      if (newAccess == null || newRefresh == null) return false;
      _appState.updateTokens(accessToken: newAccess, refreshToken: newRefresh);
      // F6: the refresh response carries the CURRENT user row — hydrate it so a role / is_crm_user /
      // branch change an admin made mid-session reaches the frontend gates without a full re-login.
      final user = data['user'];
      if (user is Map<String, dynamic>) {
        _appState.updateCurrentUser(AppUser.fromJson(user));
      }
      return true;
    } on DioException catch (e) {
      // Only a real auth rejection from the refresh endpoint (a rotated / expired / invalid
      // refresh token → 400/401/403) means the session is truly dead → return false so the caller
      // clears it. A 429, a connection reset (ERR_CONNECTION_RESET on web), or a timeout is
      // transient → signal it so the caller keeps the session and the user can retry.
      final status = e.response?.statusCode;
      if (status == 400 || status == 401 || status == 403) return false;
      throw _TransientRefreshError();
    }
  }

  /// Liveness probe — `GET /health`. Returns true on HTTP 200 (Day-11 EOD check).
  Future<bool> ping() async {
    try {
      final res = await _dio.get('/health');
      return res.statusCode == 200;
    } on DioException {
      return false;
    }
  }
}

/// Internal signal: token refresh failed for a TRANSIENT reason (rate-limit, connection reset,
/// timeout) rather than a rejected refresh token. Tells the 401 interceptor to keep the session
/// alive instead of logging the user out on a network blip.
class _TransientRefreshError implements Exception {}
