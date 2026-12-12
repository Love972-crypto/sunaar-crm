import 'dart:async';

import 'package:firebase_core/firebase_core.dart' show FirebaseException;
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../core/deep_link.dart';
import '../core/env.dart';
import 'api_client.dart';
import 'foreground_notification_stub.dart'
    if (dart.library.io) 'foreground_notification_io.dart'
    if (dart.library.js_interop) 'foreground_notification_web.dart';

/// FCM push registration + deep-link routing (apptask Day 17 · §7.8).
///
/// Deliberately CRASH-PROOF and best-effort: a missing Firebase config, a denied
/// permission, or web-without-a-VAPID-key all degrade to a silent no-op and never
/// block login or break the UI.
///
/// Flow:
///   • [registerAfterLogin] — called once we hold a bearer token (right after a
///     successful login, and once at warm-start for a restored session). Asks for
///     permission, WIRES TAP HANDLERS FIRST, then fetches + uploads the FCM token.
///   • A notification TAP (background via onMessageOpenedApp, terminated via
///     getInitialMessage) becomes an in-app route on [onDeepLink]; `main.dart`
///     listens and calls `router.go(route)`.
///   • [resetForLogout] — re-arms registration so the NEXT login (e.g. a different
///     user on a shared device) re-registers the device under the new bearer.
///
/// Retry semantics (so a transient hiccup never permanently kills push):
///   • [_registered] latches ONLY on a permanent outcome — the user denied
///     permission, or a token was successfully uploaded. It is what blocks re-runs.
///   • A transient failure (iOS APNS token not ready yet, a null token, a failed
///     `/fcm/register` POST, any thrown error) does NOT latch, so the next login /
///     warm-start retries.
///   • [_inFlight] is a concurrency guard only.
///
/// WEB LIMITATION (known, V1): web push DELIVERY + display work (via
/// web/firebase-messaging-sw.js), but the firebase_messaging web plugin does not
/// surface onMessageOpenedApp / getInitialMessage, so a web notification TAP opens
/// the app at its home route rather than deep-linking. Native (Android/iOS) taps
/// deep-link correctly. A SW→Dart postMessage bridge is a future enhancement.
class FcmService {
  FcmService(this._client);

  final ApiClient _client;

  final StreamController<String> _taps = StreamController<String>.broadcast();

  /// Routes derived from tapped notifications (e.g. `/app/tasks`). `main.dart`
  /// subscribes and navigates.
  Stream<String> get onDeepLink => _taps.stream;

  // Day 59: a push that arrives while the app is FOREGROUNDED — firebase_messaging does
  // NOT post a tray notification then, so without this the most engaged user sees nothing.
  // Carries the notification title so main.dart can bump the bell badge + show a toast.
  final StreamController<String?> _foreground =
      StreamController<String?>.broadcast();
  Stream<String?> get onForegroundMessage => _foreground.stream;

  StreamSubscription<RemoteMessage>? _onOpenedSub;
  StreamSubscription<RemoteMessage>? _onMessageSub;
  StreamSubscription<String>? _onTokenRefreshSub;

  bool _registered = false; // permanent latch: denied OR successfully uploaded
  bool _inFlight = false; // concurrency guard
  bool _tapsWired = false; // tap handlers subscribed once
  bool _initialChecked =
      false; // the launch (getInitialMessage) tap is consumed once
  int _epoch =
      0; // bumped by resetForLogout() to cancel an interrupted in-flight register
  Timer? _retryTimer;
  int _retryAttempt = 0;

  static const _retryDelays = <Duration>[
    Duration(seconds: 2),
    Duration(seconds: 10),
    Duration(seconds: 30),
  ];

  /// FCM on web REQUIRES a VAPID key; without one we don't even try (no-op). On
  /// Android/iOS it's always supported (the SDK config is compiled in).
  bool get _supported => !kIsWeb || Env.fcmVapidKey != null;

  /// Register this device for push. Idempotent; safe from both the login path and
  /// the warm-start path. Short-retries after transient token/network failures.
  Future<void> registerAfterLogin() async {
    if (!_supported || _registered || _inFlight) return;
    _cancelRetry();
    _inFlight = true;
    final epoch =
        _epoch; // if a logout (resetForLogout) interrupts us, bail without latching
    try {
      final messaging = FirebaseMessaging.instance;

      final settings = await messaging.requestPermission();
      if (_epoch != epoch) return; // logged out mid-flight
      if (settings.authorizationStatus == AuthorizationStatus.denied) {
        _retryAttempt = 0;
        _registered = true; // user said no — respect it for the session
        return;
      }

      // Wire tap handling FIRST, independent of token success, so a notification
      // tap routes even if the token fetch / upload fails (or retries later).
      await _wireTaps(messaging, epoch);

      // iOS/macOS only: FCM can't mint a token until the APNS token has arrived
      // from Apple — a common race in the first seconds. Give it a few tries; if
      // still not ready, bail WITHOUT latching so the next trigger retries. (On
      // Android getAPNSToken() is always null, so this gate must NOT run there.)
      if (!kIsWeb &&
          (defaultTargetPlatform == TargetPlatform.iOS ||
              defaultTargetPlatform == TargetPlatform.macOS)) {
        String? apns;
        for (var i = 0; i < 3 && apns == null; i++) {
          apns = await messaging.getAPNSToken();
          if (apns == null) {
            await Future<void>.delayed(const Duration(seconds: 2));
          }
        }
        if (apns == null) _scheduleRetry(epoch);
        if (apns == null) return; // not ready → retry next login/warm-start
      }

      final token = kIsWeb
          ? await messaging.getToken(vapidKey: Env.fcmVapidKey)
          : await messaging.getToken();
      if (token == null || token.isEmpty) _scheduleRetry(epoch);
      if (token == null || token.isEmpty) return; // transient → retry next time

      // Keep the server copy fresh if FCM rotates the token (wire before the POST
      // so a failed POST doesn't lose the refresh listener).
      _onTokenRefreshSub ??= messaging.onTokenRefresh.listen(
        (t) => _postToken(t).catchError((_) {}),
      );

      await _postToken(token);
      _retryAttempt = 0;
      if (_epoch != epoch) {
        return; // logged out mid-flight → don't latch (next login re-registers)
      }
      _registered = true; // success → don't run again this session
    } on FirebaseException catch (e) {
      debugPrint('[fcm] disabled: ${e.message}'); // transient → not latched
      _scheduleRetry(epoch);
    } on PlatformException catch (e) {
      debugPrint('[fcm] unavailable: ${e.message}');
      _scheduleRetry(epoch);
    } catch (e) {
      debugPrint('[fcm] register skipped: $e');
      _scheduleRetry(epoch);
    } finally {
      // Only release the guard if we still own it. After a mid-flight logout
      // (resetForLogout already cleared _inFlight and a fresh register may now own
      // it), an epoch mismatch means this stale flight must NOT clobber it.
      if (_epoch == epoch) _inFlight = false;
    }
  }

  void _cancelRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  void _scheduleRetry(int epoch) {
    if (_epoch != epoch || _registered || !_supported) return;
    if (_retryAttempt >= _retryDelays.length) return;
    final delay = _retryDelays[_retryAttempt++];
    _cancelRetry();
    _retryTimer = Timer(delay, () {
      _retryTimer = null;
      if (_epoch != epoch || _registered) return;
      unawaited(registerAfterLogin());
    });
  }

  /// Subscribe the tap handlers exactly once (background + terminated taps).
  Future<void> _wireTaps(FirebaseMessaging messaging, int epoch) async {
    if (_tapsWired) return;
    _tapsWired = true;
    // Foreground OS-notification surface (Android local-notification / web
    // Notification API). Its tap routes through the SAME deep-link path as a real
    // push tap, so a foreground-popup tap and a background-push tap land identically.
    await initForegroundNotifications((payload) {
      final route = _toRoute(payload);
      if (route != null && !_taps.isClosed) _taps.add(route);
    });
    if (_epoch != epoch) return; // logged out during init → drop
    _onOpenedSub = FirebaseMessaging.onMessageOpenedApp.listen(_handleTap);
    // A push that arrives in the FOREGROUND: FCM posts no tray notification then.
    // So we (a) post an OS notification ourselves (Android + web) AND (b) signal
    // main.dart for the in-app bell badge + toast.
    _onMessageSub = FirebaseMessaging.onMessage.listen((m) {
      // Silent transport messages (native sync nudges) reach onMessage when the app
      // is foregrounded — never surface them as a notification or bell toast.
      if (m.data['type'] == 'call_sync_nudge') return;
      final n = m.notification;
      showForegroundOsNotification(
        n?.title ?? 'Anvatrix',
        n?.body ?? '',
        deepLink: m.data['deep_link'] as String?,
      );
      if (!_foreground.isClosed) _foreground.add(n?.title);
    });
    // The launch notification (terminated → tap) is consumed EXACTLY ONCE. If
    // [initialDeepLink] already retrieved it pre-login (main.dart, where logged-
    // out intent is quarantined), skip here so the same message can't route twice.
    if (!_initialChecked) {
      _initialChecked = true;
      final initial = await messaging.getInitialMessage();
      if (_epoch != epoch) {
        return; // logged out during the await → drop the stale initial
      }
      if (initial != null) _handleTap(initial);
    }
  }

  /// The deep-link route from the notification that COLD-STARTED the app (terminated
  /// → tap), or null. Unlike the tap stream, this is safe to call BEFORE login (it
  /// needs no bearer token) — `main.dart` calls it at startup so a push tapped at the
  /// lock screen / login wall can be quarantined until LoginPage applies the
  /// required role home. Consumes the launch message exactly once (a later [_wireTaps]
  /// call then skips it), so it can never double-route. Returns null on web
  /// (firebase_messaging doesn't surface getInitialMessage there) and on any error —
  /// always a safe no-op.
  Future<String?> initialDeepLink() async {
    if (!_supported || _initialChecked) return null;
    _initialChecked = true;
    try {
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      return _toRoute(initial?.data['deep_link'] as String?);
    } catch (_) {
      return null;
    }
  }

  /// Re-arm registration on logout so the next login re-registers this device for
  /// the new session/user. Cancels the per-session listeners but KEEPS [_taps]
  /// open (it must outlive a logout to carry the next session's deep links — only
  /// [dispose] closes it).
  void resetForLogout() {
    _epoch++; // cancel any in-flight registration so it can't latch after this reset
    _cancelRetry();
    _onOpenedSub?.cancel();
    _onMessageSub?.cancel();
    _onTokenRefreshSub?.cancel();
    _onOpenedSub = null;
    _onMessageSub = null;
    _onTokenRefreshSub = null;
    _retryAttempt = 0;
    _registered = false;
    _tapsWired = false;
    _inFlight =
        false; // let the next login register even if a stale flight is still draining
  }

  Future<void> _postToken(String token) async {
    final platform = kIsWeb
        ? 'web'
        : (defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'android');
    // /fcm/register is UNVERSIONED and UPSERTs on the token, so re-registering is
    // harmless. device_id is a stable per-install id (NOT a hardware id).
    await _client.dio.post(
      '/fcm/register',
      data: {
        'fcm_token': token,
        'device_id': await _deviceId(),
        'platform': platform,
      },
    );
  }

  void _handleTap(RemoteMessage message) {
    final route = _toRoute(message.data['deep_link'] as String?);
    if (route != null && !_taps.isClosed) _taps.add(route);
  }

  /// Map an `anvatrix://…` deep link to an in-app route — delegates to the shared
  /// `routeForDeepLink` (core/deep_link.dart) so push taps and the in-app
  /// notification panel can never route differently.
  String? _toRoute(String? link) => routeForDeepLink(link);

  /// A stable per-install identifier (persisted), NOT a real device/hardware id —
  /// just enough for the server to dedupe a device's token rows.
  Future<String> _deviceId() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('anvatrix.device_id');
    if (id == null || id.isEmpty) {
      id =
          'flutter-${DateTime.now().microsecondsSinceEpoch}-'
          '${UniqueKey().hashCode.toRadixString(16)}';
      await prefs.setString('anvatrix.device_id', id);
    }
    return id;
  }

  void dispose() {
    _cancelRetry();
    _onOpenedSub?.cancel();
    _onMessageSub?.cancel();
    _onTokenRefreshSub?.cancel();
    _taps.close();
    _foreground.close();
  }
}
