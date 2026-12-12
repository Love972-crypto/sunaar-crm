import 'dart:async';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:geolocator/geolocator.dart';

import 'browser_geolocation_stub.dart'
    if (dart.library.js_interop) 'browser_geolocation_web.dart'
    as browser_geolocation;

/// A thin, mockable seam over geolocator for the punch page. The page owns the
/// permission / services-off / timeout state machine; this just wraps the platform calls
/// so a fake can drive the page in widget tests (no real GPS).
class LocationService {
  const LocationService();

  /// Metres. A native fix at or under this accuracy is "good enough" to return without waiting for a
  /// further GPS-refinement pass (see [_currentNativeFix]). ~50 m comfortably clears a real GPS lock
  /// while rejecting the multi-hundred-metre-to-kilometre Wi-Fi/cell blends behind the "5-6 km off" bug.
  static const double _goodAccuracyM = 50;

  // On WEB there is no OS "location service" toggle and no settings screens — the browser
  // exposes geolocation directly behind a permission prompt. So on web: report the service
  // as ENABLED (gate purely on permission) and make the settings-openers no-ops, because the
  // underlying Geolocator.openLocationSettings / openAppSettings THROW on web (that was the
  // "Turn on location" uncaught error).
  Future<bool> isServiceEnabled() =>
      kIsWeb ? Future.value(true) : Geolocator.isLocationServiceEnabled();
  Future<LocationPermission> checkPermission() => Geolocator.checkPermission();
  Future<LocationPermission> requestPermission() =>
      Geolocator.requestPermission();
  Future<bool> openAppSettings() =>
      kIsWeb ? Future.value(false) : Geolocator.openAppSettings();
  Future<bool> openLocationSettings() =>
      kIsWeb ? Future.value(false) : Geolocator.openLocationSettings();

  /// One position fix, bounded by [timeLimit].
  ///
  /// On WEB/desktop there is usually no GPS chip; Chrome resolves location from Wi-Fi/IP and can
  /// fail even after the site permission is allowed. Use a tiny direct browser wrapper instead of
  /// geolocator_web's WebSettings path so JS interop argument issues do not strand the user.
  Future<Position> currentFix({Duration? timeLimit}) {
    final limit =
        timeLimit ??
        (kIsWeb ? const Duration(seconds: 30) : const Duration(seconds: 15));
    if (kIsWeb) return _currentWebFix(limit);
    return _currentNativeFix(limit);
  }

  Future<Position> _currentWebFix(Duration limit) async {
    return browser_geolocation.currentBrowserFix(limit);
  }

  /// Native one-shot fix with an accuracy floor. geolocator's `getCurrentPosition` (Fused provider on
  /// Android) returns the FIRST callback then unsubscribes — and that first fix is often a fast, COARSE
  /// Wi-Fi/cell blend produced before GPS has refined (cold start / indoors / urban canyon), a prime
  /// cause of a "location is several km off" reading. So we accept the first fix only if it already
  /// clears [_goodAccuracyM]; otherwise we briefly keep listening and take the best fix seen, stopping
  /// the instant one clears the floor. Total time stays bounded by [limit] + a short refine window.
  Future<Position> _currentNativeFix(Duration limit) async {
    final first = await Geolocator.getCurrentPosition(
      locationSettings: LocationSettings(
        accuracy: LocationAccuracy.high,
        timeLimit: limit,
      ),
    ).timeout(limit + const Duration(seconds: 2));
    if (first.accuracy > 0 && first.accuracy <= _goodAccuracyM) return first;
    return _refineFix(first, const Duration(seconds: 6));
  }

  /// Listen to the high-accuracy position stream for at most [window], returning the best (smallest-
  /// accuracy) fix seen — never null, falling back to [first]. Bails the instant a fix clears
  /// [_goodAccuracyM], and tears down the subscription + timer on every exit path (no leaked GPS stream).
  Future<Position> _refineFix(Position first, Duration window) {
    final done = Completer<Position>();
    var best = first;
    Timer? cap;
    StreamSubscription<Position>? sub;

    void finish() {
      if (done.isCompleted) return;
      cap?.cancel();
      sub?.cancel();
      done.complete(best);
    }

    cap = Timer(window, finish);
    sub =
        Geolocator.getPositionStream(
          locationSettings: const LocationSettings(
            accuracy: LocationAccuracy.high,
          ),
        ).listen(
          (p) {
            // `best.accuracy <= 0` means the seed fix reported unknown accuracy (0.0 sentinel) — treat it
            // as "no baseline yet" so the first real (>0) fix always wins, instead of being unable to beat 0.
            if (p.accuracy > 0 &&
                (best.accuracy <= 0 || p.accuracy < best.accuracy)) {
              best = p;
            }
            if (best.accuracy > 0 && best.accuracy <= _goodAccuracyM) finish();
          },
          onError: (_) => finish(),
          cancelOnError: true,
        );

    return done.future;
  }

  /// True iff location permission is ALREADY granted (whileInUse/always) — a NO-PROMPT probe used to
  /// light a map's blue dot (`myLocationEnabled`) when the attendance flow already granted it, without
  /// popping a permission prompt just from opening a map. False on any error (e.g. headless test).
  Future<bool> hasPermission() async {
    try {
      final p = await checkPermission();
      return p == LocationPermission.always ||
          p == LocationPermission.whileInUse;
    } catch (_) {
      return false;
    }
  }

  /// Native only: true iff the OS granted only "Approximate" (reduced) location. On Android 12+ the
  /// user can pick this at the permission prompt (or downgrade it later in Settings); the OS then
  /// blurs EVERY fix to ~city scale no matter what accuracy we request — a stable multi-km offset that
  /// no [LocationAccuracy] can override. Web/desktop has no such toggle, so this is always false there.
  /// Never throws (false on any error / a platform without the API).
  Future<bool> isApproximateOnly() async {
    if (kIsWeb) return false;
    try {
      return await Geolocator.getLocationAccuracy() ==
          LocationAccuracyStatus.reduced;
    } catch (_) {
      return false;
    }
  }

  /// Permission-aware one-shot fix for the map "recenter on me" control: ensures the service is on and
  /// permission is granted (requesting ONCE), then returns a fix — or NULL on any denial/timeout/error.
  /// Never throws into map UI (the caller shows a quiet message). The punch page keeps its own richer
  /// permission state machine; this is the lightweight convenience path for a map button.
  Future<Position?> tryCurrentFix({Duration? timeLimit}) async {
    try {
      if (!await isServiceEnabled()) return null;
      if (kIsWeb) {
        // On WEB do NOT call requestPermission(): geolocator_web routes it into an UNBOUNDED
        // getCurrentPosition (defaults to ~1 day) that hangs until the user clicks the address-bar
        // permission chip — leaving the map button stuck spinning with no timeout. currentFix() →
        // _currentWebFix() is Timer-bounded AND itself triggers the browser permission prompt, so it
        // covers the not-yet-granted case too. (Same reason punch_in_out_page skips requestPermission
        // on web.) A denial/timeout throws → caught below → null → the caller shows a soft snack.
        return await currentFix(timeLimit: timeLimit);
      }
      var perm = await checkPermission();
      if (perm == LocationPermission.denied) perm = await requestPermission();
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return null;
      }
      return await currentFix(timeLimit: timeLimit);
    } catch (_) {
      return null;
    }
  }
}
