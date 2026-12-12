import 'dart:math';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../models/movement_request.dart';
import '../widgets/paged_list_view.dart';
import 'api_client.dart';
import 'movement_tracker.dart';

/// Narrow data source consumed by the live-map controller. Keeping the
/// controller behind this interface makes cursor/race behavior unit-testable
/// without constructing Dio or widget providers.
abstract class MovementLiveDataSource {
  Future<MovementLiveBoard> live({String? branchId});

  Future<MovementPointPage> livePoints(
    String requestId, {
    String? afterId,
    int limit = 500,
  });
}

/// App-wide lifecycle reconciliation is deliberately narrower than the full
/// movement API so it can be tested without Dio or page widgets.
abstract class MovementReconcileDataSource {
  Future<MovementReconcileResult> reconcileActiveSession({
    String? pendingSessionId,
  });

  Future<void> completePendingLogoutStop(String requestId);

  Future<void> completePendingRecoveryStop(String requestId);

  Future<void> completeActiveMovement(String requestId);

  Future<void> reportCollectorStartFailed(
    String sessionId, {
    required String code,
  });
}

class MovementReconcileResult {
  const MovementReconcileResult.inactive({
    this.sessionId,
    this.drainExpired = false,
  }) : active = false,
       finalDrain = false,
       requestId = null,
       movementToken = null,
       intervalMs = 5000,
       batchMax = 100,
       purpose = 'Field movement',
       collectorState = null;

  const MovementReconcileResult.finalDrain({
    required this.requestId,
    required this.sessionId,
    required this.movementToken,
    this.collectorState = 'stopped',
  }) : active = false,
       finalDrain = true,
       drainExpired = false,
       intervalMs = 5000,
       batchMax = 100,
       purpose = 'Field movement';

  const MovementReconcileResult.active({
    required this.requestId,
    required this.sessionId,
    required this.movementToken,
    required this.intervalMs,
    required this.batchMax,
    required this.purpose,
    required this.collectorState,
  }) : active = true,
       finalDrain = false,
       drainExpired = false;

  final bool active;
  final bool finalDrain;
  final bool drainExpired;
  final String? requestId;
  final String? sessionId;
  final String? movementToken;
  final int intervalMs;
  final int batchMax;
  final String purpose;
  final String? collectorState;
}

/// Movement endpoints (GPStacking Phase 1) on /v1/movement — the request→approval half.
///
///  • [submitRequest] carries a FRESH `Idempotency-Key` per tap (network-retry dedup — NOT the
///    double-tap guard, which is the dialog's `_submitting` button gate).
///  • [decide] / [cancel] send NO key — the server's CAS (`WHERE status='pending'`) is the gate;
///    a replay correctly returns 409 invalid_state.
class MovementApi
    implements MovementLiveDataSource, MovementReconcileDataSource {
  MovementApi(
    this._client, {
    this.deviceInstallIdProvider,
    this.deviceEnrollmentProvider,
    this.deviceEnrollmentInvalidator,
    this.sessionScopeProvider,
    this.pendingMovementStopProvider,
    this.pendingMovementStopLookupProvider,
  });
  final ApiClient _client;
  final Future<String> Function()? deviceInstallIdProvider;
  final Future<bool?> Function()? deviceEnrollmentProvider;

  /// Forgets the locally cached movement enrollment so the next
  /// [_boundDeviceInstallId] mints a fresh server credential. Wired to
  /// CallSyncApi.invalidateMovementDeviceEnrollment.
  final Future<void> Function()? deviceEnrollmentInvalidator;
  final String? Function()? sessionScopeProvider;
  final Future<bool> Function(String scope)? pendingMovementStopProvider;
  final Future<MovementPendingStopLookup> Function(String scope)?
  pendingMovementStopLookupProvider;

  String? _captureSessionScope() {
    final scope = sessionScopeProvider?.call()?.trim();
    return scope == null || scope.isEmpty ? null : scope;
  }

  void _verifySessionScope(String? expectedScope) {
    if (sessionScopeProvider == null) return;
    if (expectedScope == null || _captureSessionScope() != expectedScope) {
      throw StateError(
        'The signed-in account changed while movement setup was running. '
        'Open the movement again before starting phone tracking.',
      );
    }
  }

  Future<MovementPendingStopLookup?> _pendingStopLookup(
    String? expectedScope,
  ) async {
    final provider = pendingMovementStopLookupProvider;
    if (expectedScope == null || provider == null) return null;
    final lookup = await provider(expectedScope);
    _verifySessionScope(expectedScope);
    return lookup;
  }

  Never _throwUnsafePendingStopStorage() {
    throw StateError(
      'The phone could not safely read its previous movement recovery data. '
      'Tracking remains blocked; reopen the app or contact support.',
    );
  }

  Future<String?> _deviceInstallId() async {
    try {
      final value = (await deviceInstallIdProvider?.call())?.trim();
      return value == null || value.length < 8 ? null : value;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> completePendingLogoutStop(String requestId) async {
    await completion(requestId, note: 'Ended during logout');
  }

  @override
  Future<void> completePendingRecoveryStop(String requestId) async {
    await completion(requestId, note: 'Completed from phone recovery');
  }

  @override
  Future<void> completeActiveMovement(String requestId) async {
    await completion(requestId);
  }

  Future<String?> _boundDeviceInstallId() async {
    final deviceInstallId = await _deviceInstallId();
    if (deviceInstallIdProvider != null && deviceInstallId == null) {
      throw StateError(
        'This phone could not verify its installation identity. '
        'Restart the app and try again.',
      );
    }
    if (deviceInstallId == null || deviceEnrollmentProvider == null) {
      return deviceInstallId;
    }
    final enrolled = await deviceEnrollmentProvider!.call();
    if (enrolled == false) {
      throw StateError(
        'This phone could not establish its encrypted movement credential. '
        'Check the network and try again.',
      );
    }
    // A null result identifies an older backend during the expand-only
    // rollout. It must receive an unbound legacy token; sending an install id
    // would create a bound token with no matching credential row.
    return enrolled == null ? null : deviceInstallId;
  }

  static String _freshKey(String prefix) {
    final nonce = Random().nextInt(0x7fffffff).toRadixString(16);
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}-$nonce';
  }

  /// POST /requests → the authoritative {id, status}.
  Future<MovementSubmitResult> submitRequest({
    required String purpose,
    String? plannedDestination,
    String? plannedStartAt,
    String? plannedEndAt,
  }) async {
    final res = await _client.dio.post(
      '/v1/movement/requests',
      data: {
        'purpose': purpose.trim(),
        if (plannedDestination != null && plannedDestination.trim().isNotEmpty)
          'planned_destination': plannedDestination.trim(),
        'planned_start_at': ?plannedStartAt,
        'planned_end_at': ?plannedEndAt,
      },
      options: Options(headers: {'Idempotency-Key': _freshKey('mv')}),
    );
    final d = res.data as Map<String, dynamic>;
    return MovementSubmitResult(
      id: d['id'].toString(),
      status: (d['status'] ?? 'pending').toString(),
    );
  }

  /// GET /requests → the caller's own request history (role-scoped server-side).
  Future<PagedResult<MovementRequest>> myRequestsPage({
    required int page,
    required int limit,
    String? status,
  }) async {
    final res = await _client.dio.get(
      '/v1/movement/requests',
      queryParameters: {
        'own_only': true,
        'page': page,
        'limit': limit,
        'status': ?status,
      },
    );
    final d = res.data as Map<String, dynamic>;
    final items = (d['requests'] as List? ?? const [])
        .map((e) => MovementRequest.fromJson(e as Map<String, dynamic>))
        .toList();
    final total = d['total'] is num
        ? (d['total'] as num).toInt()
        : int.tryParse('${d['total'] ?? ''}') ?? items.length;
    return PagedResult<MovementRequest>(items, total);
  }

  /// Back-compatible bounded snapshot. Growing UI lists should use
  /// [myRequestsPage] so more than the first server page remains reachable.
  Future<List<MovementRequest>> myRequests({String? status}) async {
    final page = await myRequestsPage(page: 1, limit: 200, status: status);
    return page.items;
  }

  /// GET /requests — the SERVER-paginated approval queue (page/limit + `exclude_self`, so a page of
  /// 50 is 50 actionable rows). Returns a [PagedResult] for [PagedListView].
  Future<PagedResult<MovementRequest>> queue({
    required int page,
    required int limit,
    String? status,
    String? branchId,
    String? search,
  }) async {
    final res = await _client.dio.get(
      '/v1/movement/requests',
      queryParameters: {
        'page': page,
        'limit': limit,
        'exclude_self': true,
        'status': ?status,
        'branch_id': ?branchId,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    final d = res.data as Map<String, dynamic>;
    final items = (d['requests'] as List? ?? const [])
        .map((e) => MovementRequest.fromJson(e as Map<String, dynamic>))
        .toList();
    final total = d['total'] is num
        ? (d['total'] as num).toInt()
        : int.tryParse('${d['total'] ?? ''}') ?? items.length;
    return PagedResult<MovementRequest>(items, total);
  }

  /// GET /requests/:id → a single request (the detail / deep-link target). 404 if not visible.
  Future<MovementRequest> requestById(String id) async {
    final res = await _client.dio.get('/v1/movement/requests/$id');
    return MovementRequest.fromJson(res.data as Map<String, dynamic>);
  }

  /// POST /requests/:id/decide → the new status. `note` is REQUIRED on reject (server 400s without).
  Future<String> decide(
    String id, {
    required bool approve,
    String? note,
  }) async {
    final res = await _client.dio.post(
      '/v1/movement/requests/$id/decide',
      data: {
        'decision': approve ? 'approve' : 'reject',
        if (note != null && note.trim().isNotEmpty) 'note': note.trim(),
      },
    );
    return ((res.data as Map<String, dynamic>)['status'] ?? '').toString();
  }

  /// POST /requests/:id/cancel (own pending request) → the new status.
  Future<String> cancel(String id) async {
    final res = await _client.dio.post('/v1/movement/requests/$id/cancel');
    return ((res.data as Map<String, dynamic>)['status'] ?? '').toString();
  }

  // ── Phase 2 — trip execution ───────────────────────────────────────────────────────────────────

  /// GET /requests/:id/trail → the session + breadcrumb points (branch-scoped; a third-party view is
  /// DPDP-logged server-side).
  Future<MovementTrail> trail(String id) async {
    final res = await _client.dio.get('/v1/movement/requests/$id/trail');
    return MovementTrail.fromJson(res.data as Map<String, dynamic>);
  }

  /// POST /requests/:id/start → begins the trip. Returns the session-scoped upload token + collector
  /// config (interval / batch cap) so the Android foreground collector (MovementTracker) can start.
  Future<
    ({String sessionId, String movementToken, int intervalMs, int batchMax})
  >
  start(String id) async {
    final expectedScope = _captureSessionScope();
    _verifySessionScope(expectedScope);
    final pendingLookup = await _pendingStopLookup(expectedScope);
    if (pendingLookup?.storageIsUnsafe ?? false) {
      _throwUnsafePendingStopStorage();
    }
    if (pendingLookup?.blocksTracking ?? false) {
      throw StateError(
        'Saved points from the previous movement are still finishing their '
        'final upload. Wait for recovery before starting another movement.',
      );
    }
    final pendingStopProvider = pendingMovementStopProvider;
    if (expectedScope != null &&
        pendingStopProvider != null &&
        await pendingStopProvider(expectedScope)) {
      _verifySessionScope(expectedScope);
      throw StateError(
        'Saved points from the previous movement are still finishing their '
        'final upload. Wait for recovery before starting another movement.',
      );
    }
    _verifySessionScope(expectedScope);
    var deviceInstallId = await _boundDeviceInstallId();
    _verifySessionScope(expectedScope);
    Response<dynamic> res;
    try {
      res = await _client.dio.post(
        '/v1/movement/requests/$id/start',
        data: {'device_install_id': ?deviceInstallId},
      );
    } on DioException catch (e) {
      // Self-heal: the server no longer accepts this installation's movement
      // credential (token rotated on re-login/password change, credential
      // expired, or revoked) while the local enrollment cache still says
      // "enrolled". Drop the cache, enroll fresh, and retry ONCE.
      if (!_isDeviceNotEnrolled(e) ||
          deviceInstallId == null ||
          deviceEnrollmentInvalidator == null) {
        rethrow;
      }
      await deviceEnrollmentInvalidator!.call();
      _verifySessionScope(expectedScope);
      deviceInstallId = await _boundDeviceInstallId();
      _verifySessionScope(expectedScope);
      res = await _client.dio.post(
        '/v1/movement/requests/$id/start',
        data: {'device_install_id': ?deviceInstallId},
      );
    }
    _verifySessionScope(expectedScope);
    final d = res.data as Map<String, dynamic>;
    int asInt(dynamic v, int dft) =>
        v is num ? v.toInt() : int.tryParse('${v ?? ''}') ?? dft;
    return (
      sessionId: (d['session_id'] ?? '').toString(),
      movementToken: (d['movement_token'] ?? '').toString(),
      intervalMs: asInt(d['tracking_interval_s'], 5) * 1000,
      batchMax: asInt(d['batch_max_points'], 100),
    );
  }

  /// True when the server rejected the start/reconcile because this
  /// installation has no CURRENT movement credential (409
  /// `movement_device_not_enrolled`) — the one failure the client can repair
  /// itself by re-enrolling.
  static bool _isDeviceNotEnrolled(DioException e) =>
      e.response?.statusCode == 409 &&
      e.response?.data is Map &&
      (e.response!.data as Map)['error']?.toString() ==
          'movement_device_not_enrolled';

  /// POST /requests/:id/completion (own active trip) → the new status.
  Future<String> completion(String id, {String? note}) async {
    final res = await _client.dio.post(
      '/v1/movement/requests/$id/completion',
      data: {if (note != null && note.trim().isNotEmpty) 'note': note.trim()},
    );
    return ((res.data as Map<String, dynamic>)['status'] ?? '').toString();
  }

  /// POST /requests/:id/force-stop (admin / own-branch manager) → the new status.
  Future<String> forceStop(String id) async {
    final res = await _client.dio.post('/v1/movement/requests/$id/force-stop');
    return ((res.data as Map<String, dynamic>)['status'] ?? '').toString();
  }

  /// Reconciles only an already-active, own-user movement. It never creates a
  /// trip; the server returns a fresh exact-session token/config when recovery
  /// is allowed.
  @override
  Future<MovementReconcileResult> reconcileActiveSession({
    String? pendingSessionId,
  }) async {
    final expectedScope = _captureSessionScope();
    _verifySessionScope(expectedScope);
    final pendingLookup = await _pendingStopLookup(expectedScope);
    if (pendingLookup?.storageIsUnsafe ?? false) {
      _throwUnsafePendingStopStorage();
    }
    var deviceInstallId = await _boundDeviceInstallId();
    final normalizedPendingSessionId = pendingSessionId?.trim();
    if (normalizedPendingSessionId != null &&
        normalizedPendingSessionId.isNotEmpty &&
        deviceInstallId == null) {
      throw StateError(
        'This phone could not bind the saved movement drain to its installation. '
        'Reconnect and try again.',
      );
    }
    _verifySessionScope(expectedScope);
    Response<dynamic> res;
    Future<Response<dynamic>> post(String? installId) => _client.dio.post(
      '/v1/movement/sessions/reconcile',
      data: {
        'device_install_id': ?installId,
        if (normalizedPendingSessionId?.isNotEmpty == true)
          'pending_session_id': normalizedPendingSessionId,
      },
    );
    try {
      res = await post(deviceInstallId);
    } on DioException catch (e) {
      // Same self-heal as start(): a stale local enrollment cache must not
      // permanently break startup/resume recovery. Re-enroll once and retry.
      if (!_isDeviceNotEnrolled(e) ||
          deviceInstallId == null ||
          deviceEnrollmentInvalidator == null) {
        rethrow;
      }
      await deviceEnrollmentInvalidator!.call();
      _verifySessionScope(expectedScope);
      deviceInstallId = await _boundDeviceInstallId();
      if (normalizedPendingSessionId != null &&
          normalizedPendingSessionId.isNotEmpty &&
          deviceInstallId == null) {
        throw StateError(
          'This phone could not bind the saved movement drain to its installation. '
          'Reconnect and try again.',
        );
      }
      _verifySessionScope(expectedScope);
      res = await post(deviceInstallId);
    }
    _verifySessionScope(expectedScope);
    final d = Map<String, dynamic>.from(res.data as Map);
    if (d['active'] != true) {
      final sessionId = (d['session_id'] ?? '').toString().trim();
      if (d['final_drain'] == true) {
        final requestId = (d['request_id'] ?? '').toString().trim();
        final token = (d['movement_token'] ?? '').toString().trim();
        if (requestId.isEmpty || sessionId.isEmpty || token.isEmpty) {
          throw const FormatException(
            'Incomplete terminal movement drain reconciliation',
          );
        }
        return MovementReconcileResult.finalDrain(
          requestId: requestId,
          sessionId: sessionId,
          movementToken: token,
          collectorState: d['collector_state']?.toString(),
        );
      }
      return MovementReconcileResult.inactive(
        sessionId: sessionId.isEmpty ? null : sessionId,
        drainExpired: d['drain_expired'] == true,
      );
    }

    int asInt(dynamic value, int fallback) => value is num
        ? value.toInt()
        : int.tryParse('${value ?? ''}') ?? fallback;
    final requestId = (d['request_id'] ?? '').toString().trim();
    final sessionId = (d['session_id'] ?? '').toString().trim();
    final token = (d['movement_token'] ?? '').toString().trim();
    if (requestId.isEmpty || sessionId.isEmpty || token.isEmpty) {
      throw const FormatException('Incomplete active movement reconciliation');
    }
    return MovementReconcileResult.active(
      requestId: requestId,
      sessionId: sessionId,
      movementToken: token,
      intervalMs:
          asInt(d['tracking_interval_s'], 5).clamp(5, 600).toInt() * 1000,
      batchMax: asInt(d['batch_max_points'], 100).clamp(1, 100).toInt(),
      purpose: (d['purpose'] ?? 'Field movement').toString(),
      collectorState: d['collector_state']?.toString(),
    );
  }

  /// Marks a server-created session as a truthful start failure. The backend
  /// accepts this only while no collector heartbeat or point has ever landed.
  @override
  Future<void> reportCollectorStartFailed(
    String sessionId, {
    required String code,
  }) async {
    await _client.dio.post(
      '/v1/movement/sessions/$sessionId/start-failed',
      data: {'code': code},
    );
  }

  /// POST /requests/:id/complete-review (manager) → marks a completed trip reviewed.
  Future<void> review(String id, {String? note}) async {
    await _client.dio.post(
      '/v1/movement/requests/$id/complete-review',
      data: {if (note != null && note.trim().isNotEmpty) 'note': note.trim()},
    );
  }

  // ── Phase 3 — live board + history/reports (manager/admin, branch-scoped server-side) ────────────

  /// GET /live → the ACTIVE trips board (poll target for the live map; SSE carries no coords).
  @override
  Future<MovementLiveBoard> live({String? branchId}) async {
    final res = await _client.dio.get(
      '/v1/movement/live',
      queryParameters: {'branch_id': ?branchId},
    );
    final d = res.data as Map<String, dynamic>;
    return MovementLiveBoard.fromJson(d);
  }

  /// GET /requests/:id/points -> an initial display snapshot or an exact
  /// insertion-cursor page. Coordinates remain behind the normal request scope;
  /// SSE only tells this client that `movement_points` changed.
  @override
  Future<MovementPointPage> livePoints(
    String requestId, {
    String? afterId,
    int limit = 500,
  }) async {
    final safeLimit = limit.clamp(1, 500);
    final res = await _client.dio.get(
      '/v1/movement/requests/$requestId/points',
      queryParameters: {
        if (afterId != null && afterId.isNotEmpty) 'after_id': afterId,
        'limit': safeLimit,
      },
    );
    return MovementPointPage.fromJson(res.data as Map<String, dynamic>);
  }

  /// GET /reports → the paginated history (request × its latest trip session) + a separate total.
  Future<({List<MovementReportRow> rows, int total})> reports({
    required int page,
    required int limit,
    String? requestStatus,
    String? tripStatus,
    String? branchId,
    String? from,
    String? to,
    String? search,
  }) async {
    final res = await _client.dio.get(
      '/v1/movement/reports',
      queryParameters: {
        'page': page,
        'limit': limit,
        'request_status': ?requestStatus,
        'trip_status': ?tripStatus,
        'branch_id': ?branchId,
        'from': ?from,
        'to': ?to,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
    );
    final d = res.data as Map<String, dynamic>;
    final rows = (d['rows'] as List? ?? const [])
        .map((e) => MovementReportRow.fromJson(e as Map<String, dynamic>))
        .toList();
    final total = d['total'] is num
        ? (d['total'] as num).toInt()
        : int.tryParse('${d['total'] ?? ''}') ?? rows.length;
    return (rows: rows, total: total);
  }

  /// GET /reports/export → the SAME filter as a CSV (all matching rows).
  Future<Uint8List> exportReportsCsv({
    String? requestStatus,
    String? tripStatus,
    String? branchId,
    String? from,
    String? to,
    String? search,
  }) async {
    final res = await _client.dio.get<List<int>>(
      '/v1/movement/reports/export',
      queryParameters: {
        'request_status': ?requestStatus,
        'trip_status': ?tripStatus,
        'branch_id': ?branchId,
        'from': ?from,
        'to': ?to,
        if (search != null && search.trim().isNotEmpty) 'search': search.trim(),
      },
      options: Options(responseType: ResponseType.bytes),
    );
    return Uint8List.fromList(res.data ?? const []);
  }

  // ── Phase 4 — per-tenant settings (admin-only) ───────────────────────────────────────────────────

  /// GET /settings → the tenant's movement config (lazily seeded with defaults server-side).
  Future<MovementSettings> getSettings() async {
    final res = await _client.dio.get('/v1/movement/settings');
    return MovementSettings.fromJson(res.data as Map<String, dynamic>);
  }

  /// PATCH /settings → the updated config. Pass only the changed keys (snake_case).
  Future<MovementSettings> patchSettings(Map<String, dynamic> changes) async {
    final res = await _client.dio.patch('/v1/movement/settings', data: changes);
    return MovementSettings.fromJson(res.data as Map<String, dynamic>);
  }

  // ── Phase 5 — DPDP consent (per employee) ────────────────────────────────────────────────────────

  /// GET /consent → the caller's movement-tracking consent state (`available` false pre-migration).
  Future<({bool consented, bool available})> getConsent() async {
    final res = await _client.dio.get('/v1/movement/consent');
    final d = res.data as Map<String, dynamic>;
    return (
      consented: d['consented'] == true,
      available: d['available'] != false,
    );
  }

  /// POST /consent → give (true) or revoke (false). Revoking also stops any live trip server-side.
  Future<bool> setConsent(bool consent) async {
    final res = await _client.dio.post(
      '/v1/movement/consent',
      data: {'consent': consent},
    );
    return (res.data as Map<String, dynamic>)['consented'] == true;
  }

  /// Revokes consent and returns the server session that was stopped, if any,
  /// so the same Android phone can stop its matching collector immediately.
  Future<String?> revokeConsent() async {
    final res = await _client.dio.post(
      '/v1/movement/consent',
      data: const {'consent': false},
    );
    final data = res.data as Map<String, dynamic>;
    return data['stopped_session_id']?.toString();
  }
}

class MovementSubmitResult {
  const MovementSubmitResult({required this.id, required this.status});
  final String id;
  final String status;
}
