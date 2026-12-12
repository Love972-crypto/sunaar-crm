import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:anvatrix_crm/models/user.dart';
import 'package:anvatrix_crm/services/movement_api.dart';
import 'package:anvatrix_crm/services/movement_lifecycle_coordinator.dart';
import 'package:anvatrix_crm/services/movement_tracker.dart';
import 'package:anvatrix_crm/state/app_state.dart';

class _FakeApi implements MovementReconcileDataSource {
  _FakeApi(this.result, {this.eventLog});

  MovementReconcileResult result;
  MovementReconcileResult? terminalResult;
  Completer<MovementReconcileResult>? pending;
  int reconciles = 0;
  final List<String?> pendingSessionIds = [];
  final List<(String, String)> startFailures = [];
  final List<String> completedLogoutStops = [];
  final List<String> completedRecoveryStops = [];
  final List<String> completedMovements = [];
  Object? completionError;
  final List<String>? eventLog;

  @override
  Future<MovementReconcileResult> reconcileActiveSession({
    String? pendingSessionId,
  }) {
    eventLog?.add(
      pendingSessionId == null ? 'api.reconcile' : 'api.terminalReconcile',
    );
    reconciles++;
    pendingSessionIds.add(pendingSessionId);
    return pending?.future ??
        Future.value(
          pendingSessionId == null ? result : (terminalResult ?? result),
        );
  }

  @override
  Future<void> completePendingLogoutStop(String requestId) async {
    if (completionError != null) throw completionError!;
    completedLogoutStops.add(requestId);
    result = const MovementReconcileResult.inactive();
  }

  @override
  Future<void> completePendingRecoveryStop(String requestId) async {
    if (completionError != null) throw completionError!;
    completedRecoveryStops.add(requestId);
    result = const MovementReconcileResult.inactive();
  }

  @override
  Future<void> completeActiveMovement(String requestId) async {
    eventLog?.add('api.complete');
    if (completionError != null) throw completionError!;
    completedMovements.add(requestId);
    result = const MovementReconcileResult.inactive();
  }

  @override
  Future<void> reportCollectorStartFailed(
    String sessionId, {
    required String code,
  }) async {
    startFailures.add((sessionId, code));
  }
}

class _FakeDriver implements MovementTrackingDriver {
  List<String>? eventLog;
  MovementCollectorStatusResult statusResult =
      const MovementCollectorStatusResult(
        status: MovementCollectorStatus.inactive,
      );
  MovementCollectorStatusResult activeResult =
      const MovementCollectorStatusResult(
        status: MovementCollectorStatus.inactive,
      );
  MovementTrackingPreflightResult preflightResult =
      const MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.ready,
        preciseLocationGranted: true,
      );
  MovementTrackingStartResult startResult = const MovementTrackingStartResult(
    status: MovementTrackingStartStatus.confirmed,
  );
  int starts = 0;
  int stopActiveCalls = 0;
  bool waitUntilStoppedResult = true;
  int waitUntilStoppedCalls = 0;
  MovementTrackingStopResult? stopResult;
  final List<MovementTrackingStopResult> stopResults = [];
  final List<String> statusSessions = [];
  final List<String> stoppedSessions = [];
  MovementPendingStop? pending;
  MovementPendingStopLookup? pendingLookupOverride;
  bool clearPendingResult = true;
  final List<bool> rememberResults = [];
  Completer<void>? stopGate;
  MovementPendingDrainResult pendingDrainResult =
      const MovementPendingDrainResult(
        status: MovementPendingDrainStatus.prepared,
        sessionId: 'session-1',
      );
  final List<(String, String, String, int)> preparedDrains = [];
  MovementPendingDrainStatusResult drainStatus =
      const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.drained,
        sessionId: 'session-1',
        remainingPointCount: 0,
      );
  MovementPendingDrainStatusResult expiredDrain =
      const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.expired,
        sessionId: 'session-1',
        remainingPointCount: 0,
      );
  final List<(String, String)> drainStatusReads = [];
  final List<(String, String, int)> expiredDrains = [];
  final List<(String, String, String?)> rememberedStops = [];
  final List<(String, String, String?)> rememberAttempts = [];

  @override
  bool get isSupported => true;

  @override
  Future<MovementCollectorStatusResult> activeStatus() async => activeResult;

  @override
  Future<MovementTrackingPreflightResult> preflight() async => preflightResult;

  @override
  Future<MovementTrackingStartResult> start(
    MovementReconcileResult session,
  ) async {
    starts++;
    if (startResult.status == MovementTrackingStartStatus.confirmed) {
      statusResult = MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: session.sessionId,
        subscribed: true,
      );
      activeResult = statusResult;
    }
    return MovementTrackingStartResult(
      status: startResult.status,
      sessionId: session.sessionId,
      readiness: startResult.readiness,
      message: startResult.message,
    );
  }

  @override
  Future<MovementCollectorStatusResult> status(String sessionId) async {
    statusSessions.add(sessionId);
    return statusResult;
  }

  @override
  Future<MovementTrackingStopResult> stop(String sessionId) async {
    eventLog?.add('native.stop');
    stopActiveCalls++;
    stoppedSessions.add(sessionId);
    await stopGate?.future;
    final result =
        (stopResults.isNotEmpty ? stopResults.removeAt(0) : null) ??
        stopResult ??
        MovementTrackingStopResult(
          status: MovementTrackingStopStatus.requested,
          sessionId: sessionId,
        );
    if (result.accepted && activeResult.sessionId == sessionId) {
      activeResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.inactive,
      );
    }
    return result;
  }

  @override
  Future<MovementTrackingStopResult> stopActive() async {
    final sessionId = activeResult.sessionId;
    if (sessionId == null || sessionId.isEmpty) {
      return const MovementTrackingStopResult(
        status: MovementTrackingStopStatus.alreadyStopped,
      );
    }
    return stop(sessionId);
  }

  @override
  Future<bool> waitUntilStopped(String sessionId) async {
    eventLog?.add('native.waitStopped');
    waitUntilStoppedCalls++;
    return waitUntilStoppedResult;
  }

  @override
  Future<MovementPendingDrainResult> preparePendingDrain({
    required String scope,
    required String sessionId,
    required String movementToken,
    required int eligibleThroughPointId,
  }) async {
    eventLog?.add('native.prepareDrain');
    preparedDrains.add((
      scope,
      sessionId,
      movementToken,
      eligibleThroughPointId,
    ));
    return pendingDrainResult;
  }

  @override
  Future<MovementPendingDrainStatusResult> pendingDrainStatus({
    required String scope,
    required String sessionId,
  }) async {
    eventLog?.add('native.drainStatus');
    drainStatusReads.add((scope, sessionId));
    return drainStatus;
  }

  @override
  Future<MovementPendingDrainStatusResult> expirePendingDrain({
    required String scope,
    required String sessionId,
    required int eligibleThroughPointId,
  }) async {
    expiredDrains.add((scope, sessionId, eligibleThroughPointId));
    return expiredDrain;
  }

  @override
  Future<MovementPendingStopLookup> pendingStopLookup(String scope) async {
    final override = pendingLookupOverride;
    if (override != null) return override;
    final marker = pending?.scope == scope ? pending : null;
    return marker == null
        ? const MovementPendingStopLookup.absent()
        : MovementPendingStopLookup.present(marker);
  }

  @override
  Future<bool> rememberPendingStop({
    required String scope,
    required String sessionId,
    String? requestId,
  }) async {
    eventLog?.add('native.remember');
    rememberAttempts.add((scope, sessionId, requestId));
    if (rememberResults.isNotEmpty && !rememberResults.removeAt(0)) {
      return false;
    }
    if (pending?.scope == scope && pending!.sessionId != sessionId) {
      return false;
    }
    rememberedStops.add((scope, sessionId, requestId));
    pending = MovementPendingStop(
      scope: scope,
      sessionId: sessionId,
      requestId: requestId,
      requestedAt: DateTime.utc(2026, 7, 16),
      eligibleThroughPointId: 42,
    );
    return true;
  }

  @override
  Future<bool> clearPendingStop(String scope, String sessionId) async {
    if (pending?.scope != scope) return true;
    if (pending?.sessionId != sessionId) return false;
    if (clearPendingResult) pending = null;
    return clearPendingResult;
  }
}

const _active = MovementReconcileResult.active(
  requestId: 'request-1',
  sessionId: 'session-1',
  movementToken: 'purpose-token',
  intervalMs: 5000,
  batchMax: 100,
  purpose: 'Client visit',
  collectorState: 'collector_pending',
);

const _activeSecond = MovementReconcileResult.active(
  requestId: 'request-2',
  sessionId: 'session-2',
  movementToken: 'purpose-token-2',
  intervalMs: 5000,
  batchMax: 100,
  purpose: 'Second client visit',
  collectorState: 'collector_pending',
);

AppState _signedInState({String userId = 'user-1', String role = 'employee'}) {
  final state = AppState();
  state.setSession(
    user: AppUser(
      id: userId,
      tenantId: 'tenant-1',
      role: role,
      name: 'Employee',
    ),
    accessToken: 'access-$userId',
    refreshToken: 'refresh-$userId',
  );
  return state;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('matching healthy native session is a no-op', () async {
    final api = _FakeApi(_active);
    final driver = _FakeDriver()
      ..statusResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'session-1',
        subscribed: true,
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(coordinator.state, MovementLifecycleState.healthy);
    expect(coordinator.activeSessionId, 'session-1');
    expect(driver.starts, 0);
    expect(driver.stopActiveCalls, 0);
    coordinator.dispose();
  });

  test('server-active native-absent session is restored', () async {
    final api = _FakeApi(_active);
    final driver = _FakeDriver();
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(driver.statusSessions, contains('session-1'));
    expect(driver.starts, 1);
    expect(coordinator.state, MovementLifecycleState.healthy);
    coordinator.dispose();
  });

  test('failed native restore reports the server snake-case code', () async {
    final api = _FakeApi(_active);
    final driver = _FakeDriver()
      ..startResult = const MovementTrackingStartResult(
        status: MovementTrackingStartStatus.bridgeUnavailable,
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(api.startFailures, contains(('session-1', 'bridge_unavailable')));
    coordinator.dispose();
  });

  test('terminal server state stops a stale native collector', () async {
    final api = _FakeApi(const MovementReconcileResult.inactive());
    final driver = _FakeDriver()
      ..activeResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'stale-session',
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(driver.stopActiveCalls, 1);
    expect(coordinator.state, MovementLifecycleState.idle);
    coordinator.dispose();
  });

  test(
    'session mismatch stops old owner and never races a new start',
    () async {
      final api = _FakeApi(_active);
      final driver = _FakeDriver()
        ..statusResult = const MovementCollectorStatusResult(
          status: MovementCollectorStatus.sessionMismatch,
          sessionId: 'session-1',
        )
        ..activeResult = const MovementCollectorStatusResult(
          status: MovementCollectorStatus.active,
          sessionId: 'old-session',
        );
      final coordinator = MovementLifecycleCoordinator(
        api,
        _signedInState(),
        driver: driver,
      )..attach();

      await coordinator.reconcileNow();

      expect(driver.stoppedSessions, ['old-session']);
      expect(driver.starts, 0);
      expect(coordinator.state, MovementLifecycleState.degraded);
      coordinator.dispose();
    },
  );

  test('logout is a hard native collector boundary', () async {
    final appState = _signedInState();
    final api = _FakeApi(_active);
    final driver = _FakeDriver()
      ..statusResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'session-1',
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      appState,
      driver: driver,
    )..attach();
    await coordinator.reconcileNow();

    await appState.clearSafely();

    expect(driver.stopActiveCalls, 1);
    expect(driver.rememberedStops, [
      ('tenant-1:user-1', 'session-1', 'request-1'),
    ]);
    expect(coordinator.state, MovementLifecycleState.signedOut);
    coordinator.dispose();
  });

  test('safe clear waits for the exact collector to detach', () async {
    final appState = _signedInState();
    final driver = _FakeDriver()
      ..statusResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'session-1',
      )
      ..activeResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'session-1',
      )
      ..stopGate = Completer<void>();
    final coordinator = MovementLifecycleCoordinator(
      _FakeApi(_active),
      appState,
      driver: driver,
    )..attach();
    await coordinator.reconcileNow();

    final clearing = appState.clearSafely();
    await Future<void>.delayed(Duration.zero);

    expect(appState.isAuthenticated, isTrue);
    expect(driver.pending?.sessionId, 'session-1');
    expect(driver.waitUntilStoppedCalls, 0);

    driver.stopGate!.complete();
    await clearing;

    expect(appState.isAuthenticated, isFalse);
    expect(driver.waitUntilStoppedCalls, 1);
    coordinator.dispose();
  });

  test('failed marker write is retried by the signed-out listener', () async {
    final appState = _signedInState();
    final driver = _FakeDriver()
      ..statusResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'session-1',
      )
      ..activeResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'session-1',
      )
      ..rememberResults.addAll([false, true]);
    final coordinator = MovementLifecycleCoordinator(
      _FakeApi(_active),
      appState,
      driver: driver,
    )..attach();
    await coordinator.reconcileNow();

    await appState.clearSafely();
    await coordinator.reconcileNow();

    expect(driver.rememberAttempts, [
      ('tenant-1:user-1', 'session-1', 'request-1'),
      ('tenant-1:user-1', 'session-1', 'request-1'),
    ]);
    expect(driver.stoppedSessions, ['session-1']);
    expect(driver.pending?.sessionId, 'session-1');
    coordinator.dispose();
  });

  test(
    'rejected exact stop is retried before another account can track',
    () async {
      final appState = _signedInState();
      final driver = _FakeDriver()
        ..statusResult = const MovementCollectorStatusResult(
          status: MovementCollectorStatus.active,
          sessionId: 'session-1',
        )
        ..activeResult = const MovementCollectorStatusResult(
          status: MovementCollectorStatus.active,
          sessionId: 'session-1',
        )
        ..stopResults.addAll(const [
          MovementTrackingStopResult(
            status: MovementTrackingStopStatus.sessionMismatch,
            sessionId: 'session-1',
          ),
          MovementTrackingStopResult(
            status: MovementTrackingStopStatus.requested,
            sessionId: 'session-1',
          ),
        ]);
      final coordinator = MovementLifecycleCoordinator(
        _FakeApi(_active),
        appState,
        driver: driver,
      )..attach();
      await coordinator.reconcileNow();

      await appState.clearSafely();
      await coordinator.reconcileNow();

      expect(driver.stoppedSessions, ['session-1', 'session-1']);
      expect(driver.waitUntilStoppedCalls, 1);
      coordinator.dispose();
    },
  );

  test('corrupt pending marker blocks reconcile and auto-resume', () async {
    final api = _FakeApi(_active);
    final driver = _FakeDriver()
      ..pendingLookupOverride = const MovementPendingStopLookup.corrupt(
        code: 'pending_stop_corrupt',
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(api.reconciles, 0);
    expect(driver.starts, 0);
    expect(coordinator.state, MovementLifecycleState.failed);
    expect(coordinator.message, contains('safely read'));
    coordinator.dispose();
  });

  test(
    'ordinary completion freezes and stops before server completion then drains',
    () async {
      final events = <String>[];
      final api = _FakeApi(_active, eventLog: events)
        ..terminalResult = const MovementReconcileResult.finalDrain(
          requestId: 'request-1',
          sessionId: 'session-1',
          movementToken: 'fresh-terminal-token',
        );
      final driver = _FakeDriver()..eventLog = events;
      final coordinator = MovementLifecycleCoordinator(
        api,
        _signedInState(),
        driver: driver,
      )..attach();
      await coordinator.reconcileNow();
      events.clear();

      final result = await coordinator.completeActiveMovement(
        requestId: 'request-1',
        sessionId: 'session-1',
      );

      expect(result.allowed, isTrue);
      expect(result.serverRecorded, isTrue);
      expect(result.drainPending, isFalse);
      expect(api.completedMovements, ['request-1']);
      expect(driver.pending, isNull);
      expect(
        events.indexOf('native.remember'),
        lessThan(events.indexOf('native.stop')),
      );
      expect(
        events.indexOf('native.stop'),
        lessThan(events.indexOf('native.waitStopped')),
      );
      expect(
        events.indexOf('native.waitStopped'),
        lessThan(events.indexOf('native.prepareDrain')),
      );
      expect(
        events.indexOf('native.prepareDrain'),
        lessThan(events.indexOf('api.complete')),
      );
      expect(events, contains('api.terminalReconcile'));
      expect(
        driver.preparedDrains.map((entry) => entry.$3),
        containsAll(['purpose-token', 'fresh-terminal-token']),
      );
      coordinator.dispose();
    },
  );

  test(
    'failed ordinary server completion retains the exact frozen marker',
    () async {
      final api = _FakeApi(_active)..completionError = StateError('offline');
      final driver = _FakeDriver();
      final coordinator = MovementLifecycleCoordinator(
        api,
        _signedInState(),
        driver: driver,
      )..attach();
      await coordinator.reconcileNow();

      final result = await coordinator.completeActiveMovement(
        requestId: 'request-1',
        sessionId: 'session-1',
      );

      expect(result.allowed, isTrue);
      expect(result.serverRecorded, isFalse);
      expect(result.drainPending, isTrue);
      expect(driver.pending?.sessionId, 'session-1');
      expect(driver.stoppedSessions, contains('session-1'));
      expect(driver.preparedDrains, isNotEmpty);
      expect(coordinator.state, MovementLifecycleState.degraded);
      coordinator.dispose();
    },
  );

  test(
    'explicit logout protocol leaves marker while final drain is pending',
    () async {
      final appState = _signedInState();
      final api = _FakeApi(_active);
      final driver = _FakeDriver()
        ..activeResult = const MovementCollectorStatusResult(
          status: MovementCollectorStatus.active,
          sessionId: 'session-1',
          subscribed: true,
        )
        ..pendingDrainResult = const MovementPendingDrainResult(
          status: MovementPendingDrainStatus.prepared,
          sessionId: 'session-1',
          remainingPointCount: 3,
        )
        ..drainStatus = const MovementPendingDrainStatusResult(
          status: MovementPendingDrainHealth.pending,
          sessionId: 'session-1',
          remainingPointCount: 3,
        );
      final coordinator = MovementLifecycleCoordinator(
        api,
        appState,
        driver: driver,
      );

      final inspection = await coordinator.inspectExplicitLogout();
      final result = await coordinator.endExplicitLogout(inspection);

      expect(inspection.hasActiveMovement, isTrue);
      expect(result.allowed, isTrue);
      expect(result.serverRecorded, isTrue);
      expect(result.drainPending, isTrue);
      expect(driver.rememberedStops, [
        ('tenant-1:user-1', 'session-1', 'request-1'),
      ]);
      expect(driver.stoppedSessions, ['session-1']);
      expect(api.completedLogoutStops, ['request-1']);
      expect(driver.pending, isNotNull);
      coordinator.dispose();
    },
  );

  test('owner explicit logout is not mistaken for an account switch', () async {
    final appState = _signedInState(userId: 'owner-1', role: 'super_admin');
    final api = _FakeApi(_active);
    final driver = _FakeDriver();
    final coordinator = MovementLifecycleCoordinator(
      api,
      appState,
      driver: driver,
    );

    final inspection = await coordinator.inspectExplicitLogout();
    final result = await coordinator.endExplicitLogout(inspection);

    expect(inspection.accountScope, 'tenant-1:owner-1');
    expect(inspection.scope, isEmpty);
    expect(inspection.hasActiveMovement, isFalse);
    expect(api.reconciles, 0);
    expect(result.allowed, isTrue);
    coordinator.dispose();
  });

  test('signed-out inspection cannot authorize explicit logout', () async {
    final coordinator = MovementLifecycleCoordinator(
      _FakeApi(_active),
      AppState(),
      driver: _FakeDriver(),
    );

    final inspection = await coordinator.inspectExplicitLogout();
    final result = await coordinator.endExplicitLogout(inspection);

    expect(inspection.accountScope, isNull);
    expect(result.allowed, isFalse);
    coordinator.dispose();
  });

  test('owner explicit logout still blocks a real account switch', () async {
    final appState = _signedInState(userId: 'owner-1', role: 'super_admin');
    final coordinator = MovementLifecycleCoordinator(
      _FakeApi(_active),
      appState,
      driver: _FakeDriver(),
    );

    final inspection = await coordinator.inspectExplicitLogout();
    appState.setSession(
      user: const AppUser(
        id: 'owner-2',
        tenantId: 'tenant-1',
        role: 'super_admin',
        name: 'Second owner',
      ),
      accessToken: 'access-owner-2',
      refreshToken: 'refresh-owner-2',
    );
    final result = await coordinator.endExplicitLogout(inspection);

    expect(result.allowed, isFalse);
    expect(result.message, 'The signed-in account changed during logout.');
    coordinator.dispose();
  });

  test(
    'owner logout inspection blocks when the role becomes tracked',
    () async {
      final appState = _signedInState(userId: 'user-1', role: 'super_admin');
      final coordinator = MovementLifecycleCoordinator(
        _FakeApi(_active),
        appState,
        driver: _FakeDriver(),
      );

      final inspection = await coordinator.inspectExplicitLogout();
      appState.updateCurrentUser(
        const AppUser(
          id: 'user-1',
          tenantId: 'tenant-1',
          role: 'employee',
          name: 'Employee',
        ),
      );
      final result = await coordinator.endExplicitLogout(inspection);

      expect(result.allowed, isFalse);
      expect(result.message, 'The signed-in account changed during logout.');
      coordinator.dispose();
    },
  );

  test(
    'tracked logout inspection blocks when the role becomes owner',
    () async {
      final appState = _signedInState(userId: 'user-1');
      final coordinator = MovementLifecycleCoordinator(
        _FakeApi(const MovementReconcileResult.inactive()),
        appState,
        driver: _FakeDriver(),
      );

      final inspection = await coordinator.inspectExplicitLogout();
      appState.updateCurrentUser(
        const AppUser(
          id: 'user-1',
          tenantId: 'tenant-1',
          role: 'super_admin',
          name: 'Owner',
        ),
      );
      final result = await coordinator.endExplicitLogout(inspection);

      expect(result.allowed, isFalse);
      expect(result.message, 'The signed-in account changed during logout.');
      coordinator.dispose();
    },
  );

  test('account switch during movement stop cannot authorize logout', () async {
    final appState = _signedInState(userId: 'user-1');
    final driver = _FakeDriver()
      ..activeResult = const MovementCollectorStatusResult(
        status: MovementCollectorStatus.active,
        sessionId: 'session-1',
        subscribed: true,
      )
      ..stopGate = Completer<void>();
    final coordinator = MovementLifecycleCoordinator(
      _FakeApi(_active),
      appState,
      driver: driver,
    );

    final inspection = await coordinator.inspectExplicitLogout();
    final ending = coordinator.endExplicitLogout(inspection);
    await Future<void>.delayed(Duration.zero);
    expect(driver.stoppedSessions, ['session-1']);

    appState.setSession(
      user: const AppUser(
        id: 'user-2',
        tenantId: 'tenant-1',
        role: 'employee',
        name: 'Second employee',
      ),
      accessToken: 'access-user-2',
      refreshToken: 'refresh-user-2',
    );
    driver.stopGate!.complete();
    final result = await ending;

    expect(result.allowed, isFalse);
    expect(result.message, 'The signed-in account changed during logout.');
    coordinator.dispose();
  });

  test('old account response cannot start after an account switch', () async {
    final appState = _signedInState();
    final api = _FakeApi(_active)
      ..pending = Completer<MovementReconcileResult>();
    final driver = _FakeDriver();
    final coordinator = MovementLifecycleCoordinator(
      api,
      appState,
      driver: driver,
    )..attach();
    await Future<void>.delayed(Duration.zero);

    final oldAccountResponse = api.pending!;

    appState.setSession(
      user: const AppUser(
        id: 'user-2',
        tenantId: 'tenant-1',
        role: 'employee',
        name: 'Second employee',
      ),
      accessToken: 'access-2',
      refreshToken: 'refresh-2',
    );
    // Keep the new account's independent reconciliation pending. Completing
    // only the old request must not be allowed to start its collector.
    api.pending = Completer<MovementReconcileResult>();
    oldAccountResponse.complete(_active);
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(driver.starts, 0);
    coordinator.dispose();
  });

  test(
    'rapid logout and login serializes exact old-session stop before new start',
    () async {
      final appState = _signedInState();
      final api = _FakeApi(_active);
      final driver = _FakeDriver()
        ..statusResult = const MovementCollectorStatusResult(
          status: MovementCollectorStatus.active,
          sessionId: 'session-1',
          subscribed: true,
        )
        ..activeResult = const MovementCollectorStatusResult(
          status: MovementCollectorStatus.active,
          sessionId: 'session-1',
          subscribed: true,
        );
      final coordinator = MovementLifecycleCoordinator(
        api,
        appState,
        driver: driver,
      )..attach();
      await coordinator.reconcileNow();

      driver.stopGate = Completer<void>();
      appState.clear();
      api.result = _activeSecond;
      appState.setSession(
        user: const AppUser(
          id: 'user-2',
          tenantId: 'tenant-1',
          role: 'employee',
          name: 'Second employee',
        ),
        accessToken: 'access-2',
        refreshToken: 'refresh-2',
      );
      await Future<void>.delayed(Duration.zero);
      expect(driver.stoppedSessions, ['session-1']);
      expect(driver.starts, 0);

      driver.stopGate!.complete();
      await coordinator.reconcileNow();

      expect(driver.stoppedSessions, isNot(contains('session-2')));
      expect(driver.starts, 1);
      expect(coordinator.activeSessionId, 'session-2');
      coordinator.dispose();
    },
  );

  test('pending offline logout end blocks accidental auto-resume', () async {
    final api = _FakeApi(_active)..completionError = StateError('offline');
    final driver = _FakeDriver()
      ..pending = MovementPendingStop(
        scope: 'tenant-1:user-1',
        sessionId: 'session-1',
        requestId: 'request-1',
        requestedAt: DateTime.utc(2026, 7, 16),
        eligibleThroughPointId: 42,
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(driver.stoppedSessions, contains('session-1'));
    expect(driver.preparedDrains, isNotEmpty);
    expect(
      driver.preparedDrains,
      everyElement(('tenant-1:user-1', 'session-1', 'purpose-token', 42)),
    );
    expect(driver.starts, 0);
    expect(coordinator.state, MovementLifecycleState.degraded);
    expect(coordinator.message, contains('will not restart'));
    expect(driver.pending, isNotNull);
    coordinator.dispose();
  });

  test('pending logout refreshes the drain token before completion', () async {
    final api = _FakeApi(_active);
    final driver = _FakeDriver()
      ..pending = MovementPendingStop(
        scope: 'tenant-1:user-1',
        sessionId: 'session-1',
        requestId: 'request-1',
        requestedAt: DateTime.utc(2026, 7, 16),
        eligibleThroughPointId: 73,
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(driver.preparedDrains, [
      ('tenant-1:user-1', 'session-1', 'purpose-token', 73),
    ]);
    expect(api.pendingSessionIds.whereType<String>(), isEmpty);
    expect(api.completedRecoveryStops, ['request-1']);
    expect(api.completedLogoutStops, isEmpty);
    expect(driver.pending, isNull);
    expect(driver.starts, 0);
    coordinator.dispose();
  });

  test('terminal drain keeps marker until exact queue is empty', () async {
    final api = _FakeApi(const MovementReconcileResult.inactive())
      ..terminalResult = const MovementReconcileResult.finalDrain(
        requestId: 'request-1',
        sessionId: 'session-1',
        movementToken: 'fresh-terminal-token',
      );
    final driver = _FakeDriver()
      ..drainStatus = const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.pending,
        sessionId: 'session-1',
        remainingPointCount: 5,
      )
      ..pending = MovementPendingStop(
        scope: 'tenant-1:user-1',
        sessionId: 'session-1',
        requestId: 'request-1',
        requestedAt: DateTime.utc(2026, 7, 16),
        eligibleThroughPointId: 73,
      );
    final coordinator = MovementLifecycleCoordinator(
      api,
      _signedInState(),
      driver: driver,
    )..attach();

    await coordinator.reconcileNow();

    expect(api.pendingSessionIds, contains('session-1'));
    expect(driver.preparedDrains, isNotEmpty);
    expect(driver.preparedDrains.last, (
      'tenant-1:user-1',
      'session-1',
      'fresh-terminal-token',
      73,
    ));
    expect(api.completedLogoutStops, isEmpty);
    expect(driver.pending, isNotNull);
    expect(coordinator.state, MovementLifecycleState.degraded);
    expect(coordinator.message, contains('final upload'));
    coordinator.dispose();
  });

  test(
    'expired pending logout clears exact native queue then marker',
    () async {
      final api = _FakeApi(
        const MovementReconcileResult.inactive(
          sessionId: 'session-1',
          drainExpired: true,
        ),
      );
      final driver = _FakeDriver()
        ..pending = MovementPendingStop(
          scope: 'tenant-1:user-1',
          sessionId: 'session-1',
          requestId: 'request-1',
          requestedAt: DateTime.utc(2026, 7, 16),
          eligibleThroughPointId: 73,
        );
      final coordinator = MovementLifecycleCoordinator(
        api,
        _signedInState(),
        driver: driver,
      )..attach();

      await coordinator.reconcileNow();

      expect(driver.preparedDrains, isEmpty);
      expect(api.completedLogoutStops, isEmpty);
      expect(driver.expiredDrains, [('tenant-1:user-1', 'session-1', 73)]);
      expect(driver.pending, isNull);
      expect(coordinator.state, MovementLifecycleState.idle);
      coordinator.dispose();
    },
  );
}
