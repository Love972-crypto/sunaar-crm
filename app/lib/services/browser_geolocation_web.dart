import 'dart:async';
import 'dart:js_interop';

import 'package:geolocator/geolocator.dart';
import 'package:web/web.dart' as web;

Future<Position> currentBrowserFix(Duration limit) async {
  try {
    return await _getCurrentPosition(limit);
  } catch (error, stackTrace) {
    try {
      return await _watchFirstPosition(const Duration(seconds: 12));
    } catch (_) {
      Error.throwWithStackTrace(error, stackTrace);
    }
  }
}

Future<Position> _getCurrentPosition(Duration limit) {
  final completer = Completer<Position>();
  Timer? guard;

  void finish(Position position) {
    if (completer.isCompleted) return;
    guard?.cancel();
    completer.complete(position);
  }

  void fail(Object error) {
    if (completer.isCompleted) return;
    guard?.cancel();
    completer.completeError(error);
  }

  guard = Timer(
    limit + const Duration(seconds: 2),
    () =>
        fail(TimeoutException('Chrome did not return a location fix in time.')),
  );

  try {
    web.window.navigator.geolocation.getCurrentPosition(
      ((web.GeolocationPosition position) {
        finish(_toPosition(position));
      }).toJS,
      ((web.GeolocationPositionError error) {
        fail(_toException(error));
      }).toJS,
      web.PositionOptions(
        // GPS / precise Wi-Fi rather than the fast COARSE IP/Wi-Fi blend — the latter routinely
        // lands 5-6 km off. maximumAge:0 forces a fresh fix (never a stale cached coarse position).
        enableHighAccuracy: true,
        timeout: limit.inMilliseconds,
        maximumAge: 0,
      ),
    );
  } catch (error) {
    fail(error);
  }

  return completer.future;
}

Future<Position> _watchFirstPosition(Duration limit) {
  final completer = Completer<Position>();
  Timer? guard;
  int? watchId;

  void clearWatch() {
    final id = watchId;
    if (id != null) web.window.navigator.geolocation.clearWatch(id);
    watchId = null;
  }

  void finish(Position position) {
    if (completer.isCompleted) return;
    guard?.cancel();
    clearWatch();
    completer.complete(position);
  }

  void fail(Object error) {
    if (completer.isCompleted) return;
    guard?.cancel();
    clearWatch();
    completer.completeError(error);
  }

  guard = Timer(
    limit + const Duration(seconds: 2),
    () => fail(TimeoutException('Chrome did not return a live location fix.')),
  );

  try {
    watchId = web.window.navigator.geolocation.watchPosition(
      ((web.GeolocationPosition position) {
        finish(_toPosition(position));
      }).toJS,
      ((web.GeolocationPositionError error) {
        fail(_toException(error));
      }).toJS,
      web.PositionOptions(
        // GPS / precise Wi-Fi rather than the fast COARSE IP/Wi-Fi blend — the latter routinely
        // lands 5-6 km off. maximumAge:0 forces a fresh fix (never a stale cached coarse position).
        enableHighAccuracy: true,
        timeout: limit.inMilliseconds,
        maximumAge: 0,
      ),
    );
  } catch (error) {
    fail(error);
  }

  return completer.future;
}

Position _toPosition(web.GeolocationPosition webPosition) {
  final coords = webPosition.coords;
  return Position(
    latitude: coords.latitude,
    longitude: coords.longitude,
    timestamp: DateTime.fromMillisecondsSinceEpoch(webPosition.timestamp),
    altitude: coords.altitude ?? 0.0,
    altitudeAccuracy: coords.altitudeAccuracy ?? 0.0,
    accuracy: coords.accuracy,
    heading: coords.heading ?? 0.0,
    headingAccuracy: 0.0,
    floor: null,
    speed: coords.speed ?? 0.0,
    speedAccuracy: 0.0,
    isMocked: false,
  );
}

Exception _toException(web.GeolocationPositionError error) {
  switch (error.code) {
    case web.GeolocationPositionError.PERMISSION_DENIED:
      return PermissionDeniedException(error.message);
    case web.GeolocationPositionError.POSITION_UNAVAILABLE:
      return PositionUpdateException(error.message);
    case web.GeolocationPositionError.TIMEOUT:
      return TimeoutException(error.message);
    default:
      return PositionUpdateException(error.message);
  }
}
