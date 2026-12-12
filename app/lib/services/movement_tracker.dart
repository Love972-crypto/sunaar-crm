import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

/// The reason an Android device is or is not ready to begin movement tracking.
enum MovementTrackingReadinessStatus {
  ready,
  backgroundLocationDenied,
  backgroundLocationSettingsRequired,
  prominentDisclosureRequired,
  permissionRequestInProgress,
  unsupportedPlatform,
  bridgeUnavailable,
  permissionDenied,
  notificationDenied,
  locationDisabled,
  nativeFailure,
}

/// Typed result of the native Android readiness check.
class MovementTrackingPreflightResult {
  const MovementTrackingPreflightResult({
    required this.status,
    this.preciseLocationGranted = false,
    this.backgroundLocationGranted = false,
    this.notificationGranted = false,
    this.providerEnabled = false,
    this.batteryOptimizationIgnored = false,
    this.backgroundRestricted = false,
    this.degraded = false,
    this.code,
    this.provider,
    this.message,
  });

  final MovementTrackingReadinessStatus status;
  final bool preciseLocationGranted;
  final bool backgroundLocationGranted;
  final bool notificationGranted;
  final bool providerEnabled;
  final bool batteryOptimizationIgnored;
  final bool backgroundRestricted;
  final bool degraded;
  final String? code;
  final String? provider;
  final String? message;

  bool get isReady =>
      status == MovementTrackingReadinessStatus.ready ||
      status == MovementTrackingReadinessStatus.backgroundLocationDenied ||
      status ==
          MovementTrackingReadinessStatus.backgroundLocationSettingsRequired;
  bool get isSupported =>
      status != MovementTrackingReadinessStatus.unsupportedPlatform;
}

enum MovementTrackingStartStatus {
  confirmed,
  unsupportedPlatform,
  invalidSession,
  notReady,
  bridgeUnavailable,
  nativeFailure,
}

/// Typed acknowledgement that Android accepted (or rejected) a collector start.
///
/// [confirmed] means the native service entered foreground mode, subscribed to
/// a provider, and received the first exact-session server acknowledgement.
class MovementTrackingStartResult {
  const MovementTrackingStartResult({
    required this.status,
    this.sessionId,
    this.readiness,
    this.message,
  });

  final MovementTrackingStartStatus status;
  final String? sessionId;
  final MovementTrackingPreflightResult? readiness;
  final String? message;

  bool get accepted => status == MovementTrackingStartStatus.confirmed;

  /// Stable PII-free code accepted by the movement `start-failed` API.
  ///
  /// Dart enum names are camelCase, while the server contract deliberately
  /// accepts only lowercase snake_case. Keep that translation here so every
  /// caller reports the same wire value and new statuses require an exhaustive
  /// mapping update.
  String? get startFailedWireCode => switch (status) {
    MovementTrackingStartStatus.confirmed => null,
    MovementTrackingStartStatus.unsupportedPlatform => 'unsupported_platform',
    MovementTrackingStartStatus.invalidSession => 'invalid_session',
    MovementTrackingStartStatus.notReady => 'not_ready',
    MovementTrackingStartStatus.bridgeUnavailable => 'bridge_unavailable',
    MovementTrackingStartStatus.nativeFailure => 'native_failure',
  };
}

enum MovementTrackingStopStatus {
  requested,
  alreadyStopped,
  unsupportedPlatform,
  invalidSession,
  sessionMismatch,
  bridgeUnavailable,
  nativeFailure,
}

enum MovementCollectorStatus {
  active,
  recovering,
  paused,
  inactive,
  sessionMismatch,
  unsupportedPlatform,
  bridgeUnavailable,
  unknown,
}

/// Read-only native collector health for one server-authoritative session.
class MovementCollectorStatusResult {
  const MovementCollectorStatusResult({
    required this.status,
    this.sessionId,
    this.subscribed = false,
    this.lastFixAt,
    this.queueCount,
    this.queueBytes,
    this.queueHighWater = false,
    this.providerEnabled,
    this.backgroundLocationGranted,
    this.batteryOptimizationIgnored,
    this.backgroundRestricted,
    this.actionRequired,
    this.message,
  });

  final MovementCollectorStatus status;
  final String? sessionId;
  final bool subscribed;
  final DateTime? lastFixAt;
  final int? queueCount;
  final int? queueBytes;
  final bool queueHighWater;
  final bool? providerEnabled;
  final bool? backgroundLocationGranted;
  final bool? batteryOptimizationIgnored;
  final bool? backgroundRestricted;
  final bool? actionRequired;
  final String? message;

  bool get isHealthy =>
      status == MovementCollectorStatus.active ||
      status == MovementCollectorStatus.recovering;

  bool get canReconnect =>
      actionRequired ??
      (status == MovementCollectorStatus.paused ||
          status == MovementCollectorStatus.inactive ||
          status == MovementCollectorStatus.sessionMismatch);
}

/// Typed acknowledgement for a session-scoped collector stop request.
class MovementTrackingStopResult {
  const MovementTrackingStopResult({
    required this.status,
    this.sessionId,
    this.message,
  });

  final MovementTrackingStopStatus status;
  final String? sessionId;
  final String? message;

  bool get accepted =>
      status == MovementTrackingStopStatus.requested ||
      status == MovementTrackingStopStatus.alreadyStopped;
}

class MovementPendingStop {
  const MovementPendingStop({
    required this.scope,
    required this.sessionId,
    this.requestId,
    required this.requestedAt,
    required this.eligibleThroughPointId,
  });

  final String scope;
  final String sessionId;
  final String? requestId;
  final DateTime requestedAt;
  final int eligibleThroughPointId;
}

/// Fail-closed result of reading the encrypted pending movement-stop marker.
///
/// A corrupt or temporarily unreadable marker is deliberately different from
/// an absent marker: treating either condition as `null` could allow a new
/// movement to start while an older session still owns queued points.
enum MovementPendingStopLookupStatus { absent, present, corrupt, unavailable }

class MovementPendingStopLookup {
  const MovementPendingStopLookup._({
    required this.status,
    this.marker,
    this.code,
  });

  const MovementPendingStopLookup.absent()
    : this._(status: MovementPendingStopLookupStatus.absent);

  const MovementPendingStopLookup.present(MovementPendingStop marker)
    : this._(status: MovementPendingStopLookupStatus.present, marker: marker);

  const MovementPendingStopLookup.corrupt({String? code})
    : this._(status: MovementPendingStopLookupStatus.corrupt, code: code);

  const MovementPendingStopLookup.unavailable({String? code})
    : this._(status: MovementPendingStopLookupStatus.unavailable, code: code);

  final MovementPendingStopLookupStatus status;
  final MovementPendingStop? marker;
  final String? code;

  bool get blocksTracking => status != MovementPendingStopLookupStatus.absent;
  bool get storageIsUnsafe =>
      status == MovementPendingStopLookupStatus.corrupt ||
      status == MovementPendingStopLookupStatus.unavailable;
}

enum MovementPendingDrainStatus {
  prepared,
  invalidArguments,
  pendingStopMismatch,
  invalidMovementToken,
  storageError,
  bridgeUnavailable,
  nativeFailure,
}

class MovementPendingDrainResult {
  const MovementPendingDrainResult({
    required this.status,
    this.sessionId,
    this.remainingPointCount,
    this.message,
  });

  final MovementPendingDrainStatus status;
  final String? sessionId;
  final int? remainingPointCount;
  final String? message;

  bool get accepted => status == MovementPendingDrainStatus.prepared;
}

enum MovementPendingDrainHealth {
  drained,
  expired,
  pending,
  collectorStillActive,
  markerMismatch,
  storageError,
  bridgeUnavailable,
  invalidArguments,
  unknown,
}

class MovementPendingDrainStatusResult {
  const MovementPendingDrainStatusResult({
    required this.status,
    this.sessionId,
    this.eligibleThroughPointId,
    this.remainingPointCount,
    this.ineligiblePointCount,
    this.active = false,
  });

  final MovementPendingDrainHealth status;
  final String? sessionId;
  final int? eligibleThroughPointId;
  final int? remainingPointCount;
  final int? ineligiblePointCount;
  final bool active;

  bool get canClearMarker =>
      (status == MovementPendingDrainHealth.drained ||
          status == MovementPendingDrainHealth.expired) &&
      remainingPointCount == 0 &&
      !active;
}

/// Bridges to the native Android movement GPS foreground collector
/// (`MovementTrackingService.kt`) over the `anvatrix/movement_tracking`
/// MethodChannel.
///
/// Call [preflight] before creating the server movement session. [start] and
/// [stop] are session-aware as a second line of defence: an old trip cannot
/// accidentally stop or reuse the collector for a newer trip.
class MovementTracker {
  MovementTracker._();

  static const MethodChannel _channel = MethodChannel(
    'anvatrix/movement_tracking',
  );

  /// Whether this Flutter runtime can host the native Android collector.
  static bool get isAndroidSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// Checks permission + enabled location provider without mutating server or
  /// collector state.
  static Future<MovementTrackingPreflightResult> preflight() async {
    if (!isAndroidSupported) {
      return const MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.unsupportedPlatform,
        message: 'Movement collection is available only in the Android app.',
      );
    }

    try {
      final raw = await _channel.invokeMethod<Object?>('preflight');
      if (raw is! Map) {
        return const MovementTrackingPreflightResult(
          status: MovementTrackingReadinessStatus.bridgeUnavailable,
          message: 'This app build does not expose movement readiness checks.',
        );
      }
      return _parsePreflight(raw);
    } on MissingPluginException {
      return const MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.bridgeUnavailable,
        message: 'Update the Android app before starting movement tracking.',
      );
    } on PlatformException catch (error) {
      return MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.nativeFailure,
        message: error.message ?? 'Could not check Android tracking readiness.',
      );
    } catch (_) {
      return const MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.nativeFailure,
        message: 'Could not check Android tracking readiness.',
      );
    }
  }

  /// Google Play REQUIRED prominent disclosure shown BEFORE any movement-location request. Kept here
  /// as the single source so the movement-start flow AND the Settings readiness grant show the exact
  /// same wording (background-location apps must disclose collection + purpose before the OS prompt).
  static const String locationDisclosureTitle = 'Allow active-trip location?';
  static const String locationDisclosureMessage =
      'During an approved trip, Anvatrix collects your precise location even when the app is closed or the screen is locked. '
      'Android keeps a persistent tracking notification visible, authorized managers can view the trip, and collection stops when the trip ends.\n\n'
      'Choose “Allow all the time” for automatic recovery after reboot. If you decline background access, the trip can continue but you must tap the recovery notification after reboot.';

  /// Requests movement-only Android permissions after Flutter has shown and
  /// the employee has accepted the prominent active-trip disclosure.
  static Future<MovementTrackingPreflightResult> requestPermissions({
    required bool prominentDisclosureAccepted,
  }) async {
    if (!isAndroidSupported) {
      return const MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.unsupportedPlatform,
        message: 'Movement collection is available only in the Android app.',
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('requestPermissions', {
        'prominentDisclosureAccepted': prominentDisclosureAccepted,
      });
      if (raw is! Map) {
        return const MovementTrackingPreflightResult(
          status: MovementTrackingReadinessStatus.bridgeUnavailable,
          message: 'Update the Android app before starting movement tracking.',
        );
      }
      return _parsePreflight(raw);
    } on MissingPluginException {
      return const MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.bridgeUnavailable,
        message: 'Update the Android app before starting movement tracking.',
      );
    } on PlatformException catch (error) {
      return MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.nativeFailure,
        message: error.message ?? 'Could not request Android tracking access.',
      );
    } catch (_) {
      return const MovementTrackingPreflightResult(
        status: MovementTrackingReadinessStatus.nativeFailure,
        message: 'Could not request Android tracking access.',
      );
    }
  }

  /// Requests the foreground collector for [sessionId].
  ///
  /// [sessionId] remains nullable for source compatibility with older callers,
  /// but an absent id is an explicit failure and no native action is attempted.
  static Future<MovementTrackingStartResult> start({
    String? sessionId,
    required String baseUrl,
    required String token,
    int intervalMs = 5000,
    int batchMax = 100,
    String purpose = 'Field movement',
  }) async {
    final normalizedSessionId = sessionId?.trim() ?? '';
    if (!isAndroidSupported) {
      return MovementTrackingStartResult(
        status: MovementTrackingStartStatus.unsupportedPlatform,
        sessionId: normalizedSessionId.isEmpty ? null : normalizedSessionId,
        message: 'Movement collection is available only in the Android app.',
      );
    }
    if (normalizedSessionId.isEmpty ||
        token.trim().isEmpty ||
        baseUrl.trim().isEmpty) {
      return MovementTrackingStartResult(
        status: MovementTrackingStartStatus.invalidSession,
        sessionId: normalizedSessionId.isEmpty ? null : normalizedSessionId,
        message:
            'A valid movement session, token, and API address are required.',
      );
    }

    try {
      final raw = await _channel.invokeMethod<Object?>('start', {
        'sessionId': normalizedSessionId,
        'baseUrl': baseUrl,
        'token': token,
        'intervalMs': intervalMs,
        'batchMax': batchMax,
        'purpose': purpose,
      });
      if (raw is! Map) {
        return MovementTrackingStartResult(
          status: MovementTrackingStartStatus.bridgeUnavailable,
          sessionId: normalizedSessionId,
          message: 'Update the Android app before starting movement tracking.',
        );
      }

      final code = '${raw['code'] ?? ''}';
      if (raw['ok'] == true && code == 'start_confirmed') {
        return MovementTrackingStartResult(
          status: MovementTrackingStartStatus.confirmed,
          sessionId: normalizedSessionId,
        );
      }
      if (code == 'location_permission_denied' ||
          code == 'notification_permission_denied' ||
          code == 'location_disabled') {
        final readiness = _parsePreflight(raw);
        return MovementTrackingStartResult(
          status: MovementTrackingStartStatus.notReady,
          sessionId: normalizedSessionId,
          readiness: readiness,
          message: readiness.message,
        );
      }
      return MovementTrackingStartResult(
        status: MovementTrackingStartStatus.nativeFailure,
        sessionId: normalizedSessionId,
        message:
            raw['message']?.toString() ??
            'Android could not start movement tracking.',
      );
    } on MissingPluginException {
      return MovementTrackingStartResult(
        status: MovementTrackingStartStatus.bridgeUnavailable,
        sessionId: normalizedSessionId,
        message: 'Update the Android app before starting movement tracking.',
      );
    } on PlatformException catch (error) {
      return MovementTrackingStartResult(
        status: MovementTrackingStartStatus.nativeFailure,
        sessionId: normalizedSessionId,
        message: error.message ?? 'Android could not start movement tracking.',
      );
    } catch (_) {
      return MovementTrackingStartResult(
        status: MovementTrackingStartStatus.nativeFailure,
        sessionId: normalizedSessionId,
        message: 'Android could not start movement tracking.',
      );
    }
  }

  /// Reads native collector state without starting, stopping, or mutating the
  /// server session. Older app builds fail closed to [bridgeUnavailable], so a
  /// healthy active trip never gains a speculative Reconnect action.
  static Future<MovementCollectorStatusResult> status({
    required String sessionId,
  }) async {
    final normalizedSessionId = sessionId.trim();
    if (!isAndroidSupported) {
      return MovementCollectorStatusResult(
        status: MovementCollectorStatus.unsupportedPlatform,
        sessionId: normalizedSessionId.isEmpty ? null : normalizedSessionId,
      );
    }
    if (normalizedSessionId.isEmpty) {
      return const MovementCollectorStatusResult(
        status: MovementCollectorStatus.unknown,
        message: 'A movement session is required to check tracking.',
      );
    }

    try {
      final raw = await _channel.invokeMethod<Object?>('status', {
        'sessionId': normalizedSessionId,
      });
      if (raw is! Map) {
        return MovementCollectorStatusResult(
          status: MovementCollectorStatus.bridgeUnavailable,
          sessionId: normalizedSessionId,
        );
      }
      return _parseCollectorStatus(raw, fallbackSessionId: normalizedSessionId);
    } on MissingPluginException {
      return MovementCollectorStatusResult(
        status: MovementCollectorStatus.bridgeUnavailable,
        sessionId: normalizedSessionId,
      );
    } on PlatformException catch (error) {
      return MovementCollectorStatusResult(
        status: MovementCollectorStatus.unknown,
        sessionId: normalizedSessionId,
        message: error.message,
      );
    } catch (_) {
      return MovementCollectorStatusResult(
        status: MovementCollectorStatus.unknown,
        sessionId: normalizedSessionId,
      );
    }
  }

  /// Returns whichever native movement session currently owns the collector.
  /// This is used before login/account switching so stale User A state can be
  /// stopped without guessing a session id from Flutter memory.
  static Future<MovementCollectorStatusResult> activeStatus() async {
    if (!isAndroidSupported) {
      return const MovementCollectorStatusResult(
        status: MovementCollectorStatus.unsupportedPlatform,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('activeStatus');
      if (raw is! Map) {
        return const MovementCollectorStatusResult(
          status: MovementCollectorStatus.bridgeUnavailable,
        );
      }
      return _parseCollectorStatus(raw);
    } on MissingPluginException {
      return const MovementCollectorStatusResult(
        status: MovementCollectorStatus.bridgeUnavailable,
      );
    } catch (_) {
      return const MovementCollectorStatusResult(
        status: MovementCollectorStatus.unknown,
      );
    }
  }

  /// Stops only the collector that belongs to [sessionId]. A stop for another
  /// active session is rejected by both the native bridge and the service.
  static Future<MovementTrackingStopResult> stop({String? sessionId}) async {
    final normalizedSessionId = sessionId?.trim() ?? '';
    if (!isAndroidSupported) {
      return MovementTrackingStopResult(
        status: MovementTrackingStopStatus.unsupportedPlatform,
        sessionId: normalizedSessionId.isEmpty ? null : normalizedSessionId,
        message: 'Movement collection is available only in the Android app.',
      );
    }
    if (normalizedSessionId.isEmpty) {
      return const MovementTrackingStopResult(
        status: MovementTrackingStopStatus.invalidSession,
        message: 'A movement session is required to stop tracking.',
      );
    }

    try {
      final raw = await _channel.invokeMethod<Object?>('stop', {
        'sessionId': normalizedSessionId,
      });
      if (raw is! Map) {
        return MovementTrackingStopResult(
          status: MovementTrackingStopStatus.bridgeUnavailable,
          sessionId: normalizedSessionId,
          message: 'Update the Android app before stopping movement tracking.',
        );
      }
      return _parseStopResult(raw, fallbackSessionId: normalizedSessionId);
    } on MissingPluginException {
      return MovementTrackingStopResult(
        status: MovementTrackingStopStatus.bridgeUnavailable,
        sessionId: normalizedSessionId,
        message: 'Update the Android app before stopping movement tracking.',
      );
    } on PlatformException catch (error) {
      return MovementTrackingStopResult(
        status: MovementTrackingStopStatus.nativeFailure,
        sessionId: normalizedSessionId,
        message: error.message ?? 'Android could not stop movement tracking.',
      );
    } catch (_) {
      return MovementTrackingStopResult(
        status: MovementTrackingStopStatus.nativeFailure,
        sessionId: normalizedSessionId,
        message: 'Android could not stop movement tracking.',
      );
    }
  }

  /// Hard account boundary used by logout/account switch. Native code stops
  /// only the currently persisted movement collector and returns its exact id.
  static Future<MovementTrackingStopResult> stopActive() async {
    if (!isAndroidSupported) {
      return const MovementTrackingStopResult(
        status: MovementTrackingStopStatus.unsupportedPlatform,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('stopActive');
      if (raw is! Map) {
        return const MovementTrackingStopResult(
          status: MovementTrackingStopStatus.bridgeUnavailable,
        );
      }
      return _parseStopResult(raw);
    } on MissingPluginException {
      return const MovementTrackingStopResult(
        status: MovementTrackingStopStatus.bridgeUnavailable,
      );
    } catch (_) {
      return const MovementTrackingStopResult(
        status: MovementTrackingStopStatus.nativeFailure,
        message: 'Android could not stop movement tracking.',
      );
    }
  }

  /// Confirms that an acknowledged stop request has actually detached the
  /// exact native collector. `stop()` only confirms that Android accepted the
  /// service intent; logout/account switch must not treat that as teardown.
  static Future<bool> waitUntilStopped({
    required String sessionId,
    Duration timeout = const Duration(seconds: 3),
    Duration pollInterval = const Duration(milliseconds: 100),
  }) async {
    final expected = sessionId.trim();
    if (expected.isEmpty) return false;
    if (!isAndroidSupported) return true;
    final deadline = DateTime.now().add(timeout);
    while (true) {
      final snapshot = await status(sessionId: expected);
      final detached =
          snapshot.status == MovementCollectorStatus.inactive ||
          snapshot.status == MovementCollectorStatus.paused;
      if (detached && !snapshot.subscribed && snapshot.sessionId == expected) {
        return true;
      }
      if (snapshot.status == MovementCollectorStatus.sessionMismatch ||
          !DateTime.now().isBefore(deadline)) {
        return false;
      }
      final remaining = deadline.difference(DateTime.now());
      final delay = remaining < pollInterval ? remaining : pollInterval;
      if (delay > Duration.zero) await Future<void>.delayed(delay);
    }
  }

  /// Installs a freshly reconciled exact-session token into an already-stopped
  /// native queue and schedules only its bounded final drain. Native verifies
  /// the encrypted pending-stop scope/session/high-water and never restarts
  /// location collection from this method.
  static Future<MovementPendingDrainResult> preparePendingDrain({
    required String scope,
    required String sessionId,
    required String movementToken,
    required int eligibleThroughPointId,
  }) async {
    final normalizedScope = scope.trim();
    final normalizedSessionId = sessionId.trim();
    final normalizedToken = movementToken.trim();
    if (normalizedScope.isEmpty ||
        normalizedSessionId.isEmpty ||
        normalizedToken.isEmpty ||
        eligibleThroughPointId < 0) {
      return const MovementPendingDrainResult(
        status: MovementPendingDrainStatus.invalidArguments,
      );
    }
    if (!isAndroidSupported) {
      return const MovementPendingDrainResult(
        status: MovementPendingDrainStatus.bridgeUnavailable,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('preparePendingDrain', {
        'scope': normalizedScope,
        'sessionId': normalizedSessionId,
        'movementToken': normalizedToken,
        'eligibleThroughPointId': eligibleThroughPointId,
      });
      if (raw is! Map) {
        return const MovementPendingDrainResult(
          status: MovementPendingDrainStatus.bridgeUnavailable,
        );
      }
      final code = '${raw['code'] ?? ''}';
      return MovementPendingDrainResult(
        status: switch (code) {
          'drain_prepared' when raw['ok'] == true =>
            MovementPendingDrainStatus.prepared,
          'invalid_arguments' => MovementPendingDrainStatus.invalidArguments,
          'pending_stop_mismatch' =>
            MovementPendingDrainStatus.pendingStopMismatch,
          'invalid_movement_token' =>
            MovementPendingDrainStatus.invalidMovementToken,
          'storage_error' => MovementPendingDrainStatus.storageError,
          'bridge_unavailable' => MovementPendingDrainStatus.bridgeUnavailable,
          _ => MovementPendingDrainStatus.nativeFailure,
        },
        sessionId: (raw['sessionId'] ?? raw['session_id'])?.toString(),
        remainingPointCount: _asInt(raw['remainingPointCount']),
        message: raw['message']?.toString(),
      );
    } on MissingPluginException {
      return const MovementPendingDrainResult(
        status: MovementPendingDrainStatus.bridgeUnavailable,
      );
    } catch (_) {
      return const MovementPendingDrainResult(
        status: MovementPendingDrainStatus.nativeFailure,
      );
    }
  }

  /// Reads only the queue bounded by the encrypted pending-stop marker. The
  /// marker may be cleared only when this exact contract reports drained.
  static Future<MovementPendingDrainStatusResult> pendingDrainStatus({
    required String scope,
    required String sessionId,
  }) async {
    final normalizedScope = scope.trim();
    final normalizedSessionId = sessionId.trim();
    if (normalizedScope.isEmpty || normalizedSessionId.isEmpty) {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.invalidArguments,
      );
    }
    if (!isAndroidSupported) {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.bridgeUnavailable,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('pendingDrainStatus', {
        'scope': normalizedScope,
        'sessionId': normalizedSessionId,
      });
      if (raw is! Map) {
        return const MovementPendingDrainStatusResult(
          status: MovementPendingDrainHealth.bridgeUnavailable,
        );
      }
      final code = '${raw['code'] ?? ''}';
      return MovementPendingDrainStatusResult(
        status: switch (code) {
          'drained' when raw['ok'] == true =>
            MovementPendingDrainHealth.drained,
          'drain_pending' => MovementPendingDrainHealth.pending,
          'collector_still_active' =>
            MovementPendingDrainHealth.collectorStillActive,
          'pending_stop_mismatch' => MovementPendingDrainHealth.markerMismatch,
          'storage_error' => MovementPendingDrainHealth.storageError,
          'bridge_unavailable' => MovementPendingDrainHealth.bridgeUnavailable,
          'invalid_arguments' => MovementPendingDrainHealth.invalidArguments,
          _ => MovementPendingDrainHealth.unknown,
        },
        sessionId: (raw['sessionId'] ?? raw['session_id'])?.toString(),
        eligibleThroughPointId: _asInt(raw['eligibleThroughPointId']),
        remainingPointCount: _asInt(raw['remainingPointCount']),
        ineligiblePointCount: _asInt(raw['ineligiblePointCount']),
        active: raw['active'] == true,
      );
    } on MissingPluginException {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.bridgeUnavailable,
      );
    } catch (_) {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.unknown,
      );
    }
  }

  /// Removes an exact bounded queue only after the server explicitly reports
  /// that its final-drain window is expired/ineligible. Native re-verifies the
  /// encrypted marker and refuses to touch an active collector.
  static Future<MovementPendingDrainStatusResult> expirePendingDrain({
    required String scope,
    required String sessionId,
    required int eligibleThroughPointId,
  }) async {
    final normalizedScope = scope.trim();
    final normalizedSessionId = sessionId.trim();
    if (normalizedScope.isEmpty ||
        normalizedSessionId.isEmpty ||
        eligibleThroughPointId < 0) {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.invalidArguments,
      );
    }
    if (!isAndroidSupported) {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.bridgeUnavailable,
      );
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('expirePendingDrain', {
        'scope': normalizedScope,
        'sessionId': normalizedSessionId,
        'eligibleThroughPointId': eligibleThroughPointId,
      });
      if (raw is! Map) {
        return const MovementPendingDrainStatusResult(
          status: MovementPendingDrainHealth.bridgeUnavailable,
        );
      }
      final code = '${raw['code'] ?? ''}';
      return MovementPendingDrainStatusResult(
        status: switch (code) {
          'drain_expired' when raw['ok'] == true =>
            MovementPendingDrainHealth.expired,
          'pending_stop_mismatch' => MovementPendingDrainHealth.markerMismatch,
          'storage_error' => MovementPendingDrainHealth.storageError,
          'bridge_unavailable' => MovementPendingDrainHealth.bridgeUnavailable,
          'invalid_arguments' => MovementPendingDrainHealth.invalidArguments,
          _ => MovementPendingDrainHealth.unknown,
        },
        sessionId: (raw['sessionId'] ?? raw['session_id'])?.toString(),
        eligibleThroughPointId: _asInt(raw['eligibleThroughPointId']),
        remainingPointCount: _asInt(raw['remainingPointCount']),
        active: raw['active'] == true,
      );
    } on MissingPluginException {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.bridgeUnavailable,
      );
    } catch (_) {
      return const MovementPendingDrainStatusResult(
        status: MovementPendingDrainHealth.unknown,
      );
    }
  }

  /// Persists the exact logout intent before collection is stopped or auth is
  /// cleared. Native Android encrypts it with the Keystore and snapshots the
  /// final eligible point id atomically.
  static Future<bool> rememberPendingStop({
    required String scope,
    required String sessionId,
    String? requestId,
  }) async {
    if (!isAndroidSupported) return true;
    try {
      return await _channel.invokeMethod<bool>('rememberPendingStop', {
            'scope': scope.trim(),
            'sessionId': sessionId.trim(),
            if (requestId != null && requestId.trim().isNotEmpty)
              'requestId': requestId.trim(),
          }) ==
          true;
    } catch (_) {
      return false;
    }
  }

  static Future<MovementPendingStopLookup> pendingStopLookup(
    String scope,
  ) async {
    if (!isAndroidSupported) {
      return const MovementPendingStopLookup.absent();
    }
    try {
      final raw = await _channel.invokeMethod<Object?>('pendingStop', {
        'scope': scope.trim(),
      });
      if (raw == null) return const MovementPendingStopLookup.absent();
      if (raw is! Map) {
        return const MovementPendingStopLookup.corrupt(
          code: 'pending_stop_invalid_response',
        );
      }
      final lookupStatus = '${raw['lookupStatus'] ?? ''}'.trim();
      final code = '${raw['code'] ?? ''}'.trim();
      if (lookupStatus == 'corrupt' || code == 'pending_stop_corrupt') {
        return MovementPendingStopLookup.corrupt(
          code: code.isEmpty ? 'pending_stop_corrupt' : code,
        );
      }
      final sessionId = '${raw['sessionId'] ?? ''}'.trim();
      if (sessionId.isEmpty) {
        return const MovementPendingStopLookup.corrupt(
          code: 'pending_stop_missing_session',
        );
      }
      final requestedAtMs = _asInt(raw['requestedAtMs']) ?? 0;
      return MovementPendingStopLookup.present(
        MovementPendingStop(
          scope: '${raw['scope'] ?? scope}',
          sessionId: sessionId,
          requestId: '${raw['requestId'] ?? ''}'.trim().isEmpty
              ? null
              : '${raw['requestId']}'.trim(),
          requestedAt: DateTime.fromMillisecondsSinceEpoch(
            requestedAtMs,
            isUtc: true,
          ),
          eligibleThroughPointId: _asInt(raw['eligibleThroughPointId']) ?? 0,
        ),
      );
    } catch (_) {
      return const MovementPendingStopLookup.unavailable(
        code: 'pending_stop_lookup_unavailable',
      );
    }
  }

  /// Compatibility helper for non-critical status displays. Lifecycle and
  /// start gates must use [pendingStopLookup] so corruption cannot fail open.
  static Future<MovementPendingStop?> pendingStop(String scope) async =>
      (await pendingStopLookup(scope)).marker;

  static Future<bool> clearPendingStop({
    required String scope,
    required String sessionId,
  }) async {
    if (!isAndroidSupported) return true;
    try {
      return await _channel.invokeMethod<bool>('clearPendingStop', {
            'scope': scope.trim(),
            'sessionId': sessionId.trim(),
          }) ==
          true;
    } catch (_) {
      return false;
    }
  }

  static int? _asInt(Object? value) =>
      value is num ? value.toInt() : int.tryParse('${value ?? ''}');

  static MovementCollectorStatusResult _parseCollectorStatus(
    Map<dynamic, dynamic> raw, {
    String? fallbackSessionId,
  }) {
    final code = '${raw['code'] ?? ''}';
    final status = switch (code) {
      'collector_active' => MovementCollectorStatus.active,
      'collector_recovering' => MovementCollectorStatus.recovering,
      'collector_paused' ||
      'local_storage_full' => MovementCollectorStatus.paused,
      'collector_inactive' => MovementCollectorStatus.inactive,
      'session_mismatch' => MovementCollectorStatus.sessionMismatch,
      _ => MovementCollectorStatus.unknown,
    };
    int? readInt(dynamic value) =>
        value is num ? value.toInt() : int.tryParse('${value ?? ''}');
    bool? readBool(String snake, String camel) {
      if (!raw.containsKey(snake) && !raw.containsKey(camel)) return null;
      return (raw[snake] ?? raw[camel]) == true;
    }

    final lastFixAtMs = readInt(raw['last_fix_at'] ?? raw['lastFixAtMs']);
    return MovementCollectorStatusResult(
      status: status,
      sessionId:
          (raw['session_id'] ?? raw['sessionId'])?.toString() ??
          fallbackSessionId,
      subscribed: raw['subscribed'] == true,
      lastFixAt: lastFixAtMs == null || lastFixAtMs <= 0
          ? null
          : DateTime.fromMillisecondsSinceEpoch(lastFixAtMs, isUtc: true),
      queueCount: readInt(raw['queue_count'] ?? raw['queueCount']),
      queueBytes: readInt(raw['queue_bytes'] ?? raw['queueBytes']),
      queueHighWater:
          (raw['queue_high_water'] ?? raw['queueHighWater']) == true,
      providerEnabled: readBool('provider_enabled', 'providerEnabled'),
      backgroundLocationGranted: readBool(
        'background_location_granted',
        'backgroundLocationGranted',
      ),
      batteryOptimizationIgnored: readBool(
        'battery_optimization_ignored',
        'batteryOptimizationIgnored',
      ),
      backgroundRestricted: readBool(
        'background_restricted',
        'backgroundRestricted',
      ),
      actionRequired: raw.containsKey('action_required')
          ? raw['action_required'] == true
          : null,
      message: (raw['message'] ?? raw['pause_reason'])?.toString(),
    );
  }

  static MovementTrackingStopResult _parseStopResult(
    Map<dynamic, dynamic> raw, {
    String? fallbackSessionId,
  }) {
    final code = '${raw['code'] ?? ''}';
    return MovementTrackingStopResult(
      status: switch (code) {
        'stop_requested' => MovementTrackingStopStatus.requested,
        'already_stopped' => MovementTrackingStopStatus.alreadyStopped,
        'session_mismatch' => MovementTrackingStopStatus.sessionMismatch,
        _ => MovementTrackingStopStatus.nativeFailure,
      },
      sessionId:
          (raw['session_id'] ?? raw['sessionId'])?.toString() ??
          fallbackSessionId,
      message: raw['message']?.toString(),
    );
  }

  static MovementTrackingPreflightResult _parsePreflight(
    Map<dynamic, dynamic> raw,
  ) {
    final code = '${raw['code'] ?? ''}';
    final status = switch (code) {
      'ready' => MovementTrackingReadinessStatus.ready,
      'background_location_denied' =>
        MovementTrackingReadinessStatus.backgroundLocationDenied,
      'background_location_settings_required' =>
        MovementTrackingReadinessStatus.backgroundLocationSettingsRequired,
      'prominent_disclosure_required' =>
        MovementTrackingReadinessStatus.prominentDisclosureRequired,
      'permission_request_in_progress' =>
        MovementTrackingReadinessStatus.permissionRequestInProgress,
      'location_permission_denied' =>
        MovementTrackingReadinessStatus.permissionDenied,
      'notification_permission_denied' =>
        MovementTrackingReadinessStatus.notificationDenied,
      'location_disabled' => MovementTrackingReadinessStatus.locationDisabled,
      _ => MovementTrackingReadinessStatus.nativeFailure,
    };
    bool readBool(String camel, String snake, {required bool fallback}) {
      if (!raw.containsKey(camel) && !raw.containsKey(snake)) return fallback;
      return (raw[camel] ?? raw[snake]) == true;
    }

    return MovementTrackingPreflightResult(
      status: status,
      preciseLocationGranted: raw['precise'] == true,
      backgroundLocationGranted:
          (raw['backgroundLocationGranted'] ??
              raw['background_location_granted']) ==
          true,
      notificationGranted: readBool(
        'notificationGranted',
        'notification_granted',
        fallback: status != MovementTrackingReadinessStatus.notificationDenied,
      ),
      providerEnabled: readBool(
        'providerEnabled',
        'provider_enabled',
        fallback: status != MovementTrackingReadinessStatus.locationDisabled,
      ),
      batteryOptimizationIgnored: readBool(
        'batteryOptimizationIgnored',
        'battery_optimization_ignored',
        fallback: false,
      ),
      backgroundRestricted: readBool(
        'backgroundRestricted',
        'background_restricted',
        fallback: false,
      ),
      degraded: raw['degraded'] == true,
      code: code,
      provider: raw['provider']?.toString(),
      message: raw['message']?.toString(),
    );
  }
}
