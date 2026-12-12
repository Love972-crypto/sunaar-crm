import 'dart:async';

import 'package:flutter/widgets.dart';

import '../core/env.dart';
import '../state/app_state.dart';
import 'movement_api.dart';
import 'movement_tracker.dart';

enum MovementLifecycleState {
  signedOut,
  checking,
  idle,
  healthy,
  degraded,
  failed,
}

class MovementLogoutInspection {
  const MovementLogoutInspection({
    required this.accountScope,
    required this.scope,
    required this.serverKnown,
    required this.server,
    required this.native,
    required this.sessionId,
    required this.hasActiveMovement,
    this.blockedMessage,
  });

  /// Authenticated account snapshot, including accounts excluded from movement.
  final String? accountScope;

  /// Movement-owner scope. Empty when this account is not movement-tracked.
  final String scope;
  final bool serverKnown;
  final MovementReconcileResult? server;
  final MovementCollectorStatusResult native;
  final String? sessionId;
  final bool hasActiveMovement;
  final String? blockedMessage;

  bool get canContinue => blockedMessage == null;
}

class MovementLogoutResult {
  const MovementLogoutResult({
    required this.allowed,
    required this.serverRecorded,
    this.drainPending = false,
    this.message,
  });

  final bool allowed;
  final bool serverRecorded;
  final bool drainPending;
  final String? message;
}

class MovementCompletionBoundaryResult {
  const MovementCompletionBoundaryResult({
    required this.allowed,
    required this.serverRecorded,
    this.drainPending = false,
    this.message,
  });

  final bool allowed;
  final bool serverRecorded;
  final bool drainPending;
  final String? message;
}

/// Narrow native boundary so lifecycle reconciliation can be unit-tested
/// without a MethodChannel or an Android device.
abstract class MovementTrackingDriver {
  bool get isSupported;

  Future<MovementCollectorStatusResult> status(String sessionId);

  Future<MovementCollectorStatusResult> activeStatus();

  Future<MovementTrackingPreflightResult> preflight();

  Future<MovementTrackingStartResult> start(MovementReconcileResult session);

  Future<MovementTrackingStopResult> stop(String sessionId);

  Future<MovementTrackingStopResult> stopActive();

  Future<bool> waitUntilStopped(String sessionId);

  Future<MovementPendingDrainResult> preparePendingDrain({
    required String scope,
    required String sessionId,
    required String movementToken,
    required int eligibleThroughPointId,
  });

  Future<MovementPendingDrainStatusResult> pendingDrainStatus({
    required String scope,
    required String sessionId,
  });

  Future<MovementPendingDrainStatusResult> expirePendingDrain({
    required String scope,
    required String sessionId,
    required int eligibleThroughPointId,
  });

  Future<MovementPendingStopLookup> pendingStopLookup(String scope);

  Future<bool> rememberPendingStop({
    required String scope,
    required String sessionId,
    String? requestId,
  });

  Future<bool> clearPendingStop(String scope, String sessionId);
}

class MethodChannelMovementTrackingDriver implements MovementTrackingDriver {
  const MethodChannelMovementTrackingDriver();

  @override
  bool get isSupported => MovementTracker.isAndroidSupported;

  @override
  Future<MovementCollectorStatusResult> status(String sessionId) =>
      MovementTracker.status(sessionId: sessionId);

  @override
  Future<MovementCollectorStatusResult> activeStatus() =>
      MovementTracker.activeStatus();

  @override
  Future<MovementTrackingPreflightResult> preflight() =>
      MovementTracker.preflight();

  @override
  Future<MovementTrackingStartResult> start(MovementReconcileResult session) =>
      MovementTracker.start(
        sessionId: session.sessionId,
        baseUrl: Env.apiBaseUrl,
        token: session.movementToken ?? '',
        intervalMs: session.intervalMs,
        batchMax: session.batchMax,
        purpose: session.purpose,
      );

  @override
  Future<MovementTrackingStopResult> stop(String sessionId) =>
      MovementTracker.stop(sessionId: sessionId);

  @override
  Future<MovementTrackingStopResult> stopActive() =>
      MovementTracker.stopActive();

  @override
  Future<bool> waitUntilStopped(String sessionId) =>
      MovementTracker.waitUntilStopped(sessionId: sessionId);

  @override
  Future<MovementPendingDrainResult> preparePendingDrain({
    required String scope,
    required String sessionId,
    required String movementToken,
    required int eligibleThroughPointId,
  }) => MovementTracker.preparePendingDrain(
    scope: scope,
    sessionId: sessionId,
    movementToken: movementToken,
    eligibleThroughPointId: eligibleThroughPointId,
  );

  @override
  Future<MovementPendingDrainStatusResult> pendingDrainStatus({
    required String scope,
    required String sessionId,
  }) => MovementTracker.pendingDrainStatus(scope: scope, sessionId: sessionId);

  @override
  Future<MovementPendingDrainStatusResult> expirePendingDrain({
    required String scope,
    required String sessionId,
    required int eligibleThroughPointId,
  }) => MovementTracker.expirePendingDrain(
    scope: scope,
    sessionId: sessionId,
    eligibleThroughPointId: eligibleThroughPointId,
  );

  @override
  Future<MovementPendingStopLookup> pendingStopLookup(String scope) =>
      MovementTracker.pendingStopLookup(scope);

  @override
  Future<bool> rememberPendingStop({
    required String scope,
    required String sessionId,
    String? requestId,
  }) => MovementTracker.rememberPendingStop(
    scope: scope,
    sessionId: sessionId,
    requestId: requestId,
  );

  @override
  Future<bool> clearPendingStop(String scope, String sessionId) =>
      MovementTracker.clearPendingStop(scope: scope, sessionId: sessionId);
}

/// Serializes auth transitions and server/native reconciliation behind one
/// generation barrier. No stale account operation can start or stop a newer
/// account's collector, and reconciliation never creates a movement.
class MovementLifecycleCoordinator extends ChangeNotifier
    with WidgetsBindingObserver {
  MovementLifecycleCoordinator(
    this._api,
    this._appState, {
    this.driver = const MethodChannelMovementTrackingDriver(),
  });

  final MovementReconcileDataSource _api;
  final AppState _appState;
  final MovementTrackingDriver driver;

  MovementLifecycleState _state = MovementLifecycleState.signedOut;
  String? _activeSessionId;
  String? _activeRequestId;
  String? _message;
  bool _attached = false;
  bool _disposed = false;
  bool _sessionObserved = false;
  String? _sessionKey;
  int _epoch = 0;
  Future<void> _transitionTail = Future<void>.value();
  Future<void>? _sessionClearInFlight;
  String? _preparedClearScope;

  MovementLifecycleState get state => _state;
  String? get activeSessionId => _activeSessionId;
  String? get message => _message;
  bool get isHealthy => _state == MovementLifecycleState.healthy;

  void attach() {
    if (_attached || !driver.isSupported) return;
    _attached = true;
    WidgetsBinding.instance.addObserver(this);
    _appState.addListener(_onSessionChanged);
    _appState.beforeSessionClear = prepareForSessionClear;
    _onSessionChanged();
  }

  @override
  void dispose() {
    if (_attached) {
      WidgetsBinding.instance.removeObserver(this);
      _appState.removeListener(_onSessionChanged);
      if (_appState.beforeSessionClear == prepareForSessionClear) {
        _appState.beforeSessionClear = null;
      }
    }
    _attached = false;
    _disposed = true;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) requestReconcile();
  }

  Future<void> reconcileNow() async {
    requestReconcile();
    await _transitionTail;
  }

  void requestReconcile() {
    if (_disposed || !_attached || !_appState.isAuthenticated) return;
    final epoch = _epoch;
    final scope = _sessionKey;
    if (scope == null) return;
    _append(() async {
      if (_isCurrent(epoch, scope)) await _reconcile(epoch, scope);
    });
  }

  Future<MovementLogoutInspection> inspectExplicitLogout() async {
    final accountScope = _currentAccountKey();
    final scope = _currentSessionKey();
    if (scope == null) {
      return MovementLogoutInspection(
        accountScope: accountScope,
        scope: '',
        serverKnown: true,
        server: null,
        native: const MovementCollectorStatusResult(
          status: MovementCollectorStatus.inactive,
        ),
        sessionId: null,
        hasActiveMovement: false,
      );
    }
    MovementReconcileResult? server;
    var serverKnown = false;
    try {
      server = await _api.reconcileActiveSession();
      serverKnown = true;
    } catch (_) {
      // Offline logout still freezes/stops the exact native collector and
      // leaves its encrypted marker for the next same-account login.
    }
    MovementCollectorStatusResult native;
    try {
      native = await driver.activeStatus();
    } catch (_) {
      native = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.unknown,
      );
    }
    if (_currentAccountKey() != accountScope || _currentSessionKey() != scope) {
      return MovementLogoutInspection(
        accountScope: accountScope,
        scope: scope,
        serverKnown: serverKnown,
        server: server,
        native: native,
        sessionId: null,
        hasActiveMovement: true,
        blockedMessage: 'The signed-in account changed during logout.',
      );
    }
    String? exact(String? value) {
      final normalized = value?.trim();
      return normalized == null || normalized.isEmpty ? null : normalized;
    }

    final serverSessionId = exact(server?.sessionId);
    final nativeSessionId = exact(native.sessionId);
    final unresolvedOwner =
        driver.isSupported &&
        serverSessionId == null &&
        nativeSessionId == null &&
        native.status != MovementCollectorStatus.inactive;
    final mismatch =
        serverSessionId != null &&
        nativeSessionId != null &&
        serverSessionId != nativeSessionId;
    final hasActive = (server?.active ?? false) || nativeSessionId != null;
    return MovementLogoutInspection(
      accountScope: accountScope,
      scope: scope,
      serverKnown: serverKnown,
      server: server,
      native: native,
      sessionId: serverSessionId ?? nativeSessionId,
      hasActiveMovement: hasActive,
      blockedMessage: unresolvedOwner || mismatch
          ? 'The active movement owner could not be verified. Reconnect tracking before logging out.'
          : null,
    );
  }

  Future<MovementLogoutResult> endExplicitLogout(
    MovementLogoutInspection inspection,
  ) async {
    if (!inspection.canContinue || !_matchesLogoutInspection(inspection)) {
      return MovementLogoutResult(
        allowed: false,
        serverRecorded: false,
        message:
            inspection.blockedMessage ??
            'The signed-in account changed during logout.',
      );
    }
    if (!inspection.hasActiveMovement) {
      _preparedClearScope = inspection.scope;
      return const MovementLogoutResult(allowed: true, serverRecorded: true);
    }
    final sessionId = inspection.sessionId;
    if (sessionId == null || inspection.scope.isEmpty) {
      return const MovementLogoutResult(
        allowed: false,
        serverRecorded: false,
        message:
            'The active movement owner could not be verified. Reconnect tracking before logging out.',
      );
    }

    final remembered = await driver.rememberPendingStop(
      scope: inspection.scope,
      sessionId: sessionId,
      requestId: inspection.server?.requestId,
    );
    if (!remembered) {
      return const MovementLogoutResult(
        allowed: false,
        serverRecorded: false,
        message:
            'The phone could not securely save this movement end. Try again before logging out.',
      );
    }
    final markerLookup = await driver.pendingStopLookup(inspection.scope);
    final marker = markerLookup.marker;
    if (markerLookup.storageIsUnsafe ||
        marker == null ||
        marker.scope != inspection.scope ||
        marker.sessionId != sessionId) {
      return const MovementLogoutResult(
        allowed: false,
        serverRecorded: false,
        message:
            'The phone could not securely verify this movement end. Try again before logging out.',
      );
    }

    if (driver.isSupported) {
      final stopped = await driver.stop(sessionId);
      if (!stopped.accepted || !await driver.waitUntilStopped(sessionId)) {
        return const MovementLogoutResult(
          allowed: false,
          serverRecorded: false,
          message:
              'The active movement owner could not be verified. Reconnect tracking before logging out.',
        );
      }
    }
    _activeSessionId = null;
    _activeRequestId = null;

    var drainPending = false;
    final server = inspection.server;
    final serverRequestId = server?.requestId;
    if (driver.isSupported && (server?.active ?? false)) {
      final token = server?.movementToken?.trim();
      if (serverRequestId == null || token == null || token.isEmpty) {
        return const MovementLogoutResult(
          allowed: false,
          serverRecorded: false,
          message:
              'The phone could not securely save this movement end. Try again before logging out.',
        );
      }
      final prepared = await driver.preparePendingDrain(
        scope: inspection.scope,
        sessionId: sessionId,
        movementToken: token,
        eligibleThroughPointId: marker.eligibleThroughPointId,
      );
      if (!prepared.accepted) {
        return MovementLogoutResult(
          allowed: false,
          serverRecorded: false,
          message:
              prepared.message ??
              'The phone could not securely save this movement end. Try again before logging out.',
        );
      }
      drainPending = (prepared.remainingPointCount ?? 1) > 0;
    }

    var serverRecorded = inspection.serverKnown;
    if (server?.active ?? false) {
      try {
        if (serverRequestId == null) throw StateError('missing request');
        await _api.completePendingLogoutStop(serverRequestId);
      } catch (_) {
        serverRecorded = false;
      }
    }

    if (driver.isSupported && serverRecorded) {
      final drain = await driver.pendingDrainStatus(
        scope: inspection.scope,
        sessionId: sessionId,
      );
      if (drain.canClearMarker) {
        final cleared = await driver.clearPendingStop(
          inspection.scope,
          sessionId,
        );
        drainPending = !cleared;
      } else {
        drainPending = true;
      }
    }
    if (!_matchesLogoutInspection(inspection)) {
      return const MovementLogoutResult(
        allowed: false,
        serverRecorded: false,
        message: 'The signed-in account changed during logout.',
      );
    }
    _preparedClearScope = inspection.scope;
    return MovementLogoutResult(
      allowed: true,
      serverRecorded: serverRecorded,
      drainPending: drainPending,
    );
  }

  /// Completes an employee movement through the same durable exact-session
  /// boundary used by logout recovery. The encrypted marker freezes the queue
  /// before either the native stop or server completion can race process death.
  Future<MovementCompletionBoundaryResult> completeActiveMovement({
    required String requestId,
    required String sessionId,
  }) {
    final scope = _currentSessionKey();
    final cleanRequestId = requestId.trim();
    final cleanSessionId = sessionId.trim();
    if (!_attached ||
        scope == null ||
        cleanRequestId.isEmpty ||
        cleanSessionId.isEmpty) {
      return Future.value(
        const MovementCompletionBoundaryResult(
          allowed: false,
          serverRecorded: false,
          message:
              'Phone tracking recovery is not ready. Reopen this movement and try again.',
        ),
      );
    }

    final epoch = _epoch;
    final completer = Completer<MovementCompletionBoundaryResult>();
    _append(() async {
      MovementCompletionBoundaryResult result;
      try {
        result = await _completeActiveMovementExact(
          epoch: epoch,
          scope: scope,
          requestId: cleanRequestId,
          sessionId: cleanSessionId,
        );
      } catch (_) {
        result = const MovementCompletionBoundaryResult(
          allowed: false,
          serverRecorded: false,
          message:
              'The movement could not be ended safely. Check the connection and try again.',
        );
      }
      if (!completer.isCompleted) completer.complete(result);
    });
    return completer.future;
  }

  Future<MovementCompletionBoundaryResult> _completeActiveMovementExact({
    required int epoch,
    required String scope,
    required String requestId,
    required String sessionId,
  }) async {
    const unsafeMessage =
        'The movement could not be ended safely. Phone tracking remains blocked; try again.';
    if (!_isCurrent(epoch, scope)) {
      return const MovementCompletionBoundaryResult(
        allowed: false,
        serverRecorded: false,
        message:
            'The signed-in account changed. Reopen the movement and try again.',
      );
    }

    var markerLookup = await driver.pendingStopLookup(scope);
    if (!_isCurrent(epoch, scope)) {
      return const MovementCompletionBoundaryResult(
        allowed: false,
        serverRecorded: false,
        message:
            'The signed-in account changed. Reopen the movement and try again.',
      );
    }
    if (markerLookup.storageIsUnsafe) {
      _setState(MovementLifecycleState.failed, unsafeMessage);
      return const MovementCompletionBoundaryResult(
        allowed: false,
        serverRecorded: false,
        message: unsafeMessage,
      );
    }
    var marker = markerLookup.marker;
    if (marker != null &&
        (marker.sessionId != sessionId ||
            (marker.requestId != null && marker.requestId != requestId))) {
      _setState(
        MovementLifecycleState.failed,
        'Another saved movement owns the phone recovery queue.',
      );
      return const MovementCompletionBoundaryResult(
        allowed: false,
        serverRecorded: false,
        message:
            'Another saved movement is still finishing. Wait for recovery before ending this one.',
      );
    }

    var server = await _api.reconcileActiveSession();
    if (!_isCurrent(epoch, scope)) {
      return const MovementCompletionBoundaryResult(
        allowed: false,
        serverRecorded: false,
        message:
            'The signed-in account changed. Reopen the movement and try again.',
      );
    }
    if (!server.active && marker != null) {
      server = await _api.reconcileActiveSession(pendingSessionId: sessionId);
      if (!_isCurrent(epoch, scope)) {
        return const MovementCompletionBoundaryResult(
          allowed: false,
          serverRecorded: false,
          message:
              'The signed-in account changed. Reopen the movement and try again.',
        );
      }
    }

    final exactServerOwner =
        server.sessionId == sessionId &&
        server.requestId == requestId &&
        (server.active || server.finalDrain);
    final expiredExact =
        server.drainExpired && server.sessionId == sessionId && marker != null;
    if (!exactServerOwner && !expiredExact) {
      return const MovementCompletionBoundaryResult(
        allowed: false,
        serverRecorded: false,
        message:
            'This movement is no longer the active phone session. Refresh and try again.',
      );
    }

    if (marker == null) {
      final remembered = await driver.rememberPendingStop(
        scope: scope,
        sessionId: sessionId,
        requestId: requestId,
      );
      if (!remembered || !_isCurrent(epoch, scope)) {
        _setState(MovementLifecycleState.failed, unsafeMessage);
        return const MovementCompletionBoundaryResult(
          allowed: false,
          serverRecorded: false,
          message: unsafeMessage,
        );
      }
      markerLookup = await driver.pendingStopLookup(scope);
      marker = markerLookup.marker;
      if (markerLookup.storageIsUnsafe ||
          marker == null ||
          marker.scope != scope ||
          marker.sessionId != sessionId ||
          marker.requestId != requestId) {
        _setState(MovementLifecycleState.failed, unsafeMessage);
        return const MovementCompletionBoundaryResult(
          allowed: false,
          serverRecorded: false,
          message: unsafeMessage,
        );
      }
    }

    final stopped = await driver.stop(sessionId);
    if (!_isCurrent(epoch, scope) ||
        !stopped.accepted ||
        !await driver.waitUntilStopped(sessionId)) {
      _setState(MovementLifecycleState.failed, unsafeMessage);
      return const MovementCompletionBoundaryResult(
        allowed: false,
        serverRecorded: false,
        drainPending: true,
        message: unsafeMessage,
      );
    }

    if (expiredExact) {
      final expired = await driver.expirePendingDrain(
        scope: scope,
        sessionId: sessionId,
        eligibleThroughPointId: marker.eligibleThroughPointId,
      );
      final cleared =
          expired.canClearMarker &&
          await driver.clearPendingStop(scope, sessionId);
      _activeSessionId = null;
      _activeRequestId = null;
      _setState(
        cleared ? MovementLifecycleState.idle : MovementLifecycleState.degraded,
        cleared ? null : 'Expired movement data is waiting for safe cleanup.',
      );
      return MovementCompletionBoundaryResult(
        allowed: cleared,
        serverRecorded: true,
        drainPending: !cleared,
        message: cleared ? null : unsafeMessage,
      );
    }

    Future<bool> prepare(MovementReconcileResult tokenSource) async {
      final token = tokenSource.movementToken?.trim();
      if (token == null || token.isEmpty) return false;
      final prepared = await driver.preparePendingDrain(
        scope: scope,
        sessionId: sessionId,
        movementToken: token,
        eligibleThroughPointId: marker!.eligibleThroughPointId,
      );
      return prepared.accepted;
    }

    if (!await prepare(server)) {
      _setState(MovementLifecycleState.degraded, unsafeMessage);
      return const MovementCompletionBoundaryResult(
        allowed: true,
        serverRecorded: false,
        drainPending: true,
        message:
            'Phone tracking stopped safely, but saved points are waiting for recovery. Try again while online.',
      );
    }

    var serverRecorded = !server.active;
    if (server.active) {
      try {
        await _api.completeActiveMovement(requestId);
        serverRecorded = true;
      } catch (_) {
        _setState(
          MovementLifecycleState.degraded,
          'Phone tracking stopped safely. The server will finish this movement after reconnection.',
        );
        return const MovementCompletionBoundaryResult(
          allowed: true,
          serverRecorded: false,
          drainPending: true,
          message:
              'Phone tracking stopped safely. The movement will finish when the phone reconnects.',
        );
      }
      if (!_isCurrent(epoch, scope)) {
        return const MovementCompletionBoundaryResult(
          allowed: true,
          serverRecorded: true,
          drainPending: true,
        );
      }

      try {
        final terminal = await _api.reconcileActiveSession(
          pendingSessionId: sessionId,
        );
        if (_isCurrent(epoch, scope) &&
            terminal.finalDrain &&
            terminal.sessionId == sessionId &&
            terminal.requestId == requestId) {
          await prepare(terminal);
        } else if (_isCurrent(epoch, scope) &&
            terminal.drainExpired &&
            terminal.sessionId == sessionId) {
          final expired = await driver.expirePendingDrain(
            scope: scope,
            sessionId: sessionId,
            eligibleThroughPointId: marker.eligibleThroughPointId,
          );
          if (expired.canClearMarker &&
              await driver.clearPendingStop(scope, sessionId)) {
            _activeSessionId = null;
            _activeRequestId = null;
            _setState(MovementLifecycleState.idle);
            return const MovementCompletionBoundaryResult(
              allowed: true,
              serverRecorded: true,
            );
          }
        }
      } catch (_) {
        // Server completion is durable; the encrypted exact marker lets the
        // next reconciliation obtain a fresh terminal token without data loss.
      }
    }

    final drain = await driver.pendingDrainStatus(
      scope: scope,
      sessionId: sessionId,
    );
    if (!_isCurrent(epoch, scope)) {
      return MovementCompletionBoundaryResult(
        allowed: true,
        serverRecorded: serverRecorded,
        drainPending: true,
      );
    }
    var drainPending = true;
    if (drain.canClearMarker) {
      drainPending = !await driver.clearPendingStop(scope, sessionId);
    }
    _activeSessionId = null;
    _activeRequestId = null;
    _setState(
      drainPending
          ? MovementLifecycleState.degraded
          : MovementLifecycleState.idle,
      drainPending
          ? 'Movement completed. Saved points are finishing their final upload.'
          : null,
    );
    return MovementCompletionBoundaryResult(
      allowed: true,
      serverRecorded: serverRecorded,
      drainPending: drainPending,
    );
  }

  String? _currentAccountKey() {
    final user = _appState.currentUser;
    if (!_appState.isAuthenticated || user == null) return null;
    return '${user.tenantId}:${user.id}';
  }

  String? _currentSessionKey() {
    final user = _appState.currentUser;
    final accountKey = _currentAccountKey();
    if (user == null || accountKey == null) return null;
    // The super_admin is the OWNER — never movement-tracked (mirrors call_sync_scheduler,
    // 2026-06-11 owner rule). A null key gates every reconcile/enroll path, so the owner's
    // resume never burns a /sessions/reconcile round-trip the server would 403 anyway.
    if (user.role == 'super_admin') return null;
    return accountKey;
  }

  bool _matchesLogoutInspection(MovementLogoutInspection inspection) {
    final accountScope = inspection.accountScope;
    if (accountScope == null) return false;
    final expectedMovementScope = inspection.scope.isEmpty
        ? null
        : inspection.scope;
    return _currentAccountKey() == accountScope &&
        _currentSessionKey() == expectedMovementScope;
  }

  void _onSessionChanged() {
    final next = _currentSessionKey();
    if (_sessionObserved && next == _sessionKey) return;

    final wasObserved = _sessionObserved;
    final previousScope = _sessionKey;
    final previousSessionId = _activeSessionId;
    final previousRequestId = _activeRequestId;
    final alreadyPreparedForClear =
        previousScope != null && previousScope == _preparedClearScope;
    if (alreadyPreparedForClear) _preparedClearScope = null;
    _sessionObserved = true;
    _sessionKey = next;
    final epoch = ++_epoch;
    _activeSessionId = null;
    _activeRequestId = null;

    if (next == null) _setState(MovementLifecycleState.signedOut);

    _append(() async {
      // Initial attach must reconcile a same-user collector left by process
      // death. Every later auth-owner change first stops the previous exact
      // owner; the queue prevents a newer start from racing this operation.
      if (wasObserved &&
          previousScope != null &&
          previousScope != next &&
          !alreadyPreparedForClear) {
        final safelyStopped = await _preserveAndStopPrevious(
          previousScope,
          previousSessionId,
          previousRequestId,
        );
        if (!safelyStopped) {
          if (next != null && epoch == _epoch && next == _sessionKey) {
            _setState(
              MovementLifecycleState.failed,
              'The previous account\'s phone collector could not be stopped '
              'safely. Tracking remains blocked.',
            );
          }
          return;
        }
      }
      if (_disposed || epoch != _epoch || next != _sessionKey) return;
      if (next == null) {
        _setState(MovementLifecycleState.signedOut);
        return;
      }
      await _reconcile(epoch, next);
    });
  }

  void _append(Future<void> Function() operation) {
    _transitionTail = _transitionTail.then((_) async {
      if (_disposed) return;
      try {
        await operation();
      } catch (_) {
        // Operations own their user-facing failure state. Keeping the tail
        // alive is essential so a later logout/account switch is never lost.
      }
    });
  }

  bool _isCurrent(int epoch, String scope) =>
      !_disposed &&
      epoch == _epoch &&
      _sessionKey == scope &&
      _appState.isAuthenticated;

  /// Synchronous auth owners call this before clearing AppState. It invalidates
  /// stale reconciliation immediately, then waits for the serialized exact
  /// native freeze/marker/stop boundary before credentials are removed.
  Future<void> prepareForSessionClear() {
    final existing = _sessionClearInFlight;
    if (existing != null) return existing;
    final scope = _sessionKey ?? _currentSessionKey();
    if (!_attached || scope == null) return Future<void>.value();
    if (_preparedClearScope == scope) return Future<void>.value();
    final sessionId = _activeSessionId;
    final requestId = _activeRequestId;
    _epoch++;
    final completer = Completer<void>();
    late final Future<void> future;
    future = completer.future.whenComplete(() {
      if (identical(_sessionClearInFlight, future)) {
        _sessionClearInFlight = null;
      }
    });
    _sessionClearInFlight = future;
    _append(() async {
      try {
        final safelyPrepared = await _preserveAndStopPrevious(
          scope,
          sessionId,
          requestId,
        );
        if (safelyPrepared) {
          _preparedClearScope = scope;
        } else if (!_disposed) {
          _setState(
            MovementLifecycleState.failed,
            'The phone could not securely preserve and stop this movement. '
            'Tracking remains blocked.',
          );
        }
      } finally {
        if (!completer.isCompleted) completer.complete();
      }
    });
    return future;
  }

  Future<bool> _preserveAndStopPrevious(
    String scope,
    String? knownSessionId,
    String? requestId,
  ) async {
    final existingLookup = await driver.pendingStopLookup(scope);
    if (existingLookup.storageIsUnsafe) return false;
    var marker = existingLookup.marker;
    final active = await driver.activeStatus();
    final nativeSessionId = active.sessionId?.trim();
    final known = knownSessionId?.trim();
    final sessionId = known != null && known.isNotEmpty
        ? known
        : nativeSessionId;

    if (marker == null) {
      if (sessionId == null || sessionId.isEmpty) {
        // With no known owner, only a verified inactive collector is safe.
        // `stopActive` cannot prove which account/session was torn down.
        return active.status == MovementCollectorStatus.inactive;
      }

      final remembered = await driver.rememberPendingStop(
        scope: scope,
        sessionId: sessionId,
        requestId: requestId,
      );
      if (!remembered) return false;

      // A true write acknowledgement is necessary but not sufficient. Read
      // the encrypted marker back and verify its exact account/session before
      // allowing credential removal to claim a safe boundary.
      final verified = await driver.pendingStopLookup(scope);
      marker = verified.marker;
      if (verified.storageIsUnsafe ||
          marker == null ||
          marker.scope != scope ||
          marker.sessionId != sessionId) {
        return false;
      }
    }

    // Never replace session A's unresolved marker with session B. Stop any
    // unexpected collector, but do not claim the marker/collector boundary is
    // prepared until the exact marked owner has also been verified detached.
    final stopSessionId = nativeSessionId != null && nativeSessionId.isNotEmpty
        ? nativeSessionId
        : marker.sessionId;
    final ownerMatchesMarker = stopSessionId == marker.sessionId;
    final stopped = await driver.stop(stopSessionId);
    if (!stopped.accepted) return false;
    final detached = await driver.waitUntilStopped(stopSessionId);
    return ownerMatchesMarker && detached;
  }

  Future<MovementTrackingStopResult> _stopExact(String? knownSessionId) async {
    var sessionId = knownSessionId?.trim();
    if (sessionId == null || sessionId.isEmpty) {
      final active = await driver.activeStatus();
      sessionId = active.sessionId?.trim();
      if (sessionId == null || sessionId.isEmpty) {
        if (active.status == MovementCollectorStatus.inactive) {
          return const MovementTrackingStopResult(
            status: MovementTrackingStopStatus.alreadyStopped,
          );
        }
        return driver.stopActive();
      }
    }
    return driver.stop(sessionId);
  }

  Future<bool> _finishPendingLogoutStop(int epoch, String scope) async {
    final pendingLookup = await driver.pendingStopLookup(scope);
    if (!_isCurrent(epoch, scope)) return false;
    if (pendingLookup.storageIsUnsafe) {
      _setState(
        MovementLifecycleState.failed,
        'The phone could not safely read its previous movement recovery data. '
        'Tracking remains blocked.',
      );
      return false;
    }
    final pending = pendingLookup.marker;
    if (pending == null) return true;

    final stopped = await driver.stop(pending.sessionId);
    if (!_isCurrent(epoch, scope)) return false;
    if (!stopped.accepted) {
      _setState(
        MovementLifecycleState.failed,
        stopped.message ??
            'The previous phone collector could not be stopped safely. Tracking remains blocked.',
      );
      return false;
    }
    if (!await driver.waitUntilStopped(pending.sessionId)) {
      if (_isCurrent(epoch, scope)) {
        _setState(
          MovementLifecycleState.degraded,
          'The previous phone collector is still stopping. Tracking remains blocked.',
        );
      }
      return false;
    }
    if (!_isCurrent(epoch, scope)) return false;

    // First perform an ordinary active-session reconcile. Passing the pending
    // id while the session is still active would incorrectly ask only for the
    // terminal-drain path; offline logout must complete that exact live session
    // before terminal reconciliation is meaningful.
    var server = await _api.reconcileActiveSession();
    if (!_isCurrent(epoch, scope)) return false;

    if (!server.active) {
      // The session may already be employee-completed while its exact queue is
      // still pending. Ask for a fresh terminal token bound to this install.
      server = await _api.reconcileActiveSession(
        pendingSessionId: pending.sessionId,
      );
      if (!_isCurrent(epoch, scope)) return false;
      if (server.drainExpired && server.sessionId == pending.sessionId) {
        final expired = await driver.expirePendingDrain(
          scope: scope,
          sessionId: pending.sessionId,
          eligibleThroughPointId: pending.eligibleThroughPointId,
        );
        if (!_isCurrent(epoch, scope)) return false;
        if (!expired.canClearMarker) {
          _setState(
            MovementLifecycleState.degraded,
            'Expired saved movement data could not be cleared safely. Tracking remains blocked.',
          );
          return false;
        }
        return _clearPendingMarker(epoch, scope, pending.sessionId);
      }
      if (!server.finalDrain) {
        _setState(
          MovementLifecycleState.degraded,
          'Saved movement points are waiting for the server drain window. Tracking remains blocked.',
        );
        return false;
      }
    }

    final exactRequestId = server.requestId;
    final freshToken = server.movementToken?.trim();
    if (server.sessionId != pending.sessionId ||
        exactRequestId == null ||
        (pending.requestId != null && pending.requestId != exactRequestId) ||
        freshToken == null ||
        freshToken.isEmpty) {
      _setState(
        MovementLifecycleState.failed,
        'A movement from another session is still active. Contact your manager before tracking again.',
      );
      return false;
    }

    final prepared = await driver.preparePendingDrain(
      scope: scope,
      sessionId: pending.sessionId,
      movementToken: freshToken,
      eligibleThroughPointId: pending.eligibleThroughPointId,
    );
    if (!_isCurrent(epoch, scope)) return false;
    if (!prepared.accepted) {
      _setState(
        MovementLifecycleState.degraded,
        prepared.message ??
            'Saved movement points could not be prepared for their final upload. Tracking remains blocked.',
      );
      return false;
    }

    if (server.active) {
      try {
        await _api.completePendingRecoveryStop(exactRequestId);
      } catch (_) {
        if (_isCurrent(epoch, scope)) {
          _setState(
            MovementLifecycleState.degraded,
            'Your previous movement is waiting to end on the server. Tracking will not restart until the phone reconnects.',
          );
        }
        return false;
      }
      if (!_isCurrent(epoch, scope)) return false;
    }

    final drain = await driver.pendingDrainStatus(
      scope: scope,
      sessionId: pending.sessionId,
    );
    if (!_isCurrent(epoch, scope)) return false;
    if (!drain.canClearMarker) {
      _setState(
        MovementLifecycleState.degraded,
        'Saved movement points are finishing their final upload. Tracking remains blocked until they are safe.',
      );
      return false;
    }
    return _clearPendingMarker(epoch, scope, pending.sessionId);
  }

  Future<bool> _clearPendingMarker(
    int epoch,
    String scope,
    String sessionId,
  ) async {
    final cleared = await driver.clearPendingStop(scope, sessionId);
    if (!_isCurrent(epoch, scope)) return false;
    if (!cleared) {
      _setState(
        MovementLifecycleState.degraded,
        'The previous movement ended, but its secure phone marker could not be cleared.',
      );
    }
    return cleared;
  }

  Future<void> _reconcile(int epoch, String scope) async {
    if (!_isCurrent(epoch, scope)) return;
    _setState(MovementLifecycleState.checking);
    try {
      if (!await _finishPendingLogoutStop(epoch, scope)) return;
      if (!_isCurrent(epoch, scope)) return;

      final server = await _api.reconcileActiveSession();
      if (!_isCurrent(epoch, scope)) return;

      if (!server.active) {
        final stopped = await _stopExact(null);
        if (!_isCurrent(epoch, scope)) return;
        if (!stopped.accepted) {
          _setState(
            MovementLifecycleState.failed,
            stopped.message ??
                'The phone collector could not be stopped safely.',
          );
          return;
        }
        _activeSessionId = null;
        _activeRequestId = null;
        _setState(MovementLifecycleState.idle);
        return;
      }

      final sessionId = server.sessionId!;
      _activeSessionId = sessionId;
      _activeRequestId = server.requestId;
      final native = await driver.status(sessionId);
      if (!_isCurrent(epoch, scope)) return;
      if (native.isHealthy && native.sessionId == sessionId) {
        _setState(MovementLifecycleState.healthy);
        return;
      }

      if (native.status == MovementCollectorStatus.sessionMismatch) {
        final stopped = await _stopExact(null);
        if (!_isCurrent(epoch, scope)) return;
        if (!stopped.accepted) {
          _setState(
            MovementLifecycleState.failed,
            stopped.message ??
                'Another phone session owns tracking and could not be cleared safely.',
          );
          return;
        }
        // Native stop is an acknowledged service request, not a synchronous
        // teardown. Never race a new exact-session start behind it. The next
        // resume/reconcile verifies that the previous owner is gone first.
        _setState(
          MovementLifecycleState.degraded,
          'The previous phone tracking session is stopping. Reopen this movement to resume safely.',
        );
        return;
      }

      final readiness = await driver.preflight();
      if (!_isCurrent(epoch, scope)) return;
      if (!readiness.isReady) {
        _setState(
          MovementLifecycleState.degraded,
          readiness.message ?? 'Open movement tracking to restore phone setup.',
        );
        return;
      }

      final started = await driver.start(server);
      if (!_isCurrent(epoch, scope)) return;
      if (started.accepted) {
        _setState(MovementLifecycleState.healthy);
        return;
      }

      final code = started.startFailedWireCode;
      if (code != null) {
        try {
          await _api.reportCollectorStartFailed(sessionId, code: code);
        } catch (_) {
          // The exact session remains reconcilable; the next resume retries.
        }
      }
      if (_isCurrent(epoch, scope)) {
        _setState(
          MovementLifecycleState.failed,
          started.message ?? 'Phone tracking could not restart.',
        );
      }
    } on StateError catch (error) {
      if (_isCurrent(epoch, scope)) {
        _setState(MovementLifecycleState.degraded, error.message);
      }
    } catch (_) {
      if (_isCurrent(epoch, scope)) {
        _setState(
          MovementLifecycleState.degraded,
          'Phone tracking status is temporarily unavailable.',
        );
      }
    }
  }

  void _setState(MovementLifecycleState next, [String? message]) {
    if (_disposed) return;
    final changed = _state != next || _message != message;
    _state = next;
    _message = message;
    if (changed) notifyListeners();
  }
}
