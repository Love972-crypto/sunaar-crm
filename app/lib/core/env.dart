import 'package:flutter_dotenv/flutter_dotenv.dart';

import 'api_host.dart';

/// Typed, crash-proof access to the runtime config loaded from the bundled
/// `.env` asset (apptask Day-11 T1).
///
/// [load] is called exactly once at startup (see `main.dart`) BEFORE `runApp`.
/// It is deliberately resilient: if `.env` is missing or malformed the app still
/// boots on the compiled-in defaults below rather than throwing on launch.
class Env {
  Env._();

  /// Sentry DSN for crash/error reporting (Day 70). Sourced from a build-time
  /// `--dart-define=SENTRY_DSN=...` (NOT the bundled `.env`, and never
  /// hard-coded) so dev/test builds — which pass no define — leave it EMPTY and
  /// Sentry stays fully disabled. A non-empty value at build time switches
  /// reporting on (see `main.dart`). A DSN is a write-only ingest key, so it is
  /// safe to ship in a release build.
  static const String sentryDsn = String.fromEnvironment(
    'SENTRY_DSN',
    defaultValue: '',
  );

  /// Load the `.env` asset. Tolerates a missing/unreadable file.
  static Future<void> load() async {
    try {
      await dotenv.load(fileName: '.env');
    } catch (_) {
      // No (or invalid) .env bundled — fall back to defaults in the getters.
    }
  }

  static String _read(String key, String fallback) {
    if (!dotenv.isInitialized) return fallback;
    final value = dotenv.maybeGet(key);
    if (value == null || value.trim().isEmpty) return fallback;
    return value.trim();
  }

  /// Build-time API-root override for PROD builds, supplied via
  /// `--dart-define=API_BASE_URL=https://crmapi.anvatrix.org`. Empty in dev/test
  /// (no define) → falls back to the bundled `.env`, then localhost. This lets
  /// `.env` stay PERMANENTLY on localhost, so a dev build (or `flutter run`) can
  /// never accidentally point at production — prod is chosen purely at build time.
  static const String _apiBaseUrlDefine = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: '',
  );

  /// Backend API root, no trailing slash — resolved with ZERO per-build config.
  /// Precedence:
  ///   1. `--dart-define=API_BASE_URL=…`  (explicit override; staging / CI)
  ///   2. bundled `.env` `API_BASE_URL`   (explicit override; e.g. Android
  ///      device → `http://<PC-LAN-IP>:3000`)
  ///   3. AUTO (the default): on web the page's own hostname decides
  ///      (`localhost` → `http://localhost:3000`, any real host → production);
  ///      on native, production.
  /// So ONE build runs correctly both locally and live — nothing to flip.
  static String get apiBaseUrl {
    if (_apiBaseUrlDefine.trim().isNotEmpty) {
      return _stripTrailingSlash(_apiBaseUrlDefine);
    }
    final envOverride = _read('API_BASE_URL', '');
    if (envOverride.isNotEmpty) return _stripTrailingSlash(envOverride);
    return _stripTrailingSlash(detectApiBaseUrl());
  }

  /// The project's PUBLIC Web-Push (VAPID) key — Firebase console → Cloud Messaging →
  /// Web Push certificates. Compiled in as the FALLBACK so web push works even when a web
  /// build was produced WITHOUT the bundled `.env` (a real bug we hit: no `.env` asset in
  /// build/web → [fcmVapidKey] was null → `_supported` false → web FCM silently never
  /// registered). Public key, same class as the Firebase web apiKey in firebase_options.dart
  /// — safe to ship. Keep in sync with `.env` / firebase-web-config.json if the cert rotates.
  static const String _kVapidPublicKey =
      'BG8MXRi2pklRzi70jdLmxZupddykp1EA_VnZvBb6JIHYMcLhqXCAyzn06k-1NbcmdHWpDGaLjY-trgCYCGXh1Qk';

  /// Web Push (VAPID) public key. Required ONLY for web FCM (Android/iOS don't use it). Reads
  /// the bundled `.env` first (so a rotated key needs no rebuild), then falls back to the
  /// compiled-in [_kVapidPublicKey] so web push is never silently disabled by a missing `.env`.
  static String? get fcmVapidKey {
    final v = _read('FCM_VAPID_KEY', _kVapidPublicKey);
    return v.isEmpty ? null : v;
  }

  static String _stripTrailingSlash(String s) =>
      s.endsWith('/') ? s.substring(0, s.length - 1) : s;
}
