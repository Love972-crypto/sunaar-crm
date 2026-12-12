import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';

import '../models/notification_item.dart';
import '../services/notification_api.dart';
import 'app_state.dart';

/// App-wide live notification state for the topbar bell + side-sheet panel
/// (memory feedback_ui_perfection: the user must never refresh to see a change).
///
/// Holds the unread COUNT (badge) and the LIST (panel) in one ChangeNotifier so
/// they stay in sync. Refresh triggers:
///   • auth false→true edge (login / warm-start) → refreshUnread() + start poll
///   • auth true→false edge (logout / dead session) → stop poll + reset
///   • Timer.periodic(45s) while authenticated → refreshUnread() (surfaces a
///     server-side SLA breach with no manual refresh)
///   • app resume (WidgetsBindingObserver) → refreshUnread()
///   • panel open → load(); mark-read / mark-all → optimistic + refreshUnread()
///
/// It listens to AppState's auth edge itself, so it never competes for the single
/// AppState.onSessionCleared callback (FCM owns that).
class NotificationsController extends ChangeNotifier
    with WidgetsBindingObserver {
  NotificationsController(this._api, this._appState) {
    _wasAuthed = _appState.isAuthenticated;
    _appState.addListener(_onAuthChanged);
    WidgetsBinding.instance.addObserver(this);
    if (_wasAuthed) start();
  }

  final NotificationApi _api;
  final AppState _appState;

  static const Duration _pollEvery = Duration(seconds: 45);
  static const List<Duration> _networkBackoffSteps = [
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];

  // Badge
  int _unreadCount = 0;
  int get unreadCount => _unreadCount;
  bool get hasUnread => _unreadCount > 0;

  // Panel list
  List<NotificationItem> _items = const [];
  List<NotificationItem> get items => _items;
  bool _loading = false;
  bool get loading => _loading;
  String? _error;
  String? get error => _error;

  Timer? _timer;
  bool _disposed = false;
  Future<void>? _unreadRefresh;
  DateTime? _unreadPausedUntil;
  int _networkFailures = 0;
  late bool _wasAuthed;

  // ── lifecycle ───────────────────────────────────────────────────────────────
  void _onAuthChanged() {
    final now = _appState.isAuthenticated;
    if (now == _wasAuthed) return;
    _wasAuthed = now;
    if (now) {
      start();
    } else {
      stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _appState.isAuthenticated) {
      refreshUnread();
    }
  }

  /// Begin live tracking for an authenticated session. Idempotent (`_timer ??=`).
  void start() {
    _timer ??= Timer.periodic(_pollEvery, (_) {
      if (_appState.isAuthenticated) refreshUnread();
    });
    refreshUnread();
  }

  /// Stop tracking + reset (logout / dead session). Safe to call repeatedly.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _unreadRefresh = null;
    _unreadPausedUntil = null;
    _networkFailures = 0;
    _items = const [];
    _error = null;
    _loading = false;
    _setUnread(0);
  }

  // ── badge ──────────────────────────────────────────────────────────────────
  /// Best-effort: a transient error keeps the last good count (no flicker to 0).
  Future<void> refreshUnread() async {
    if (_disposed || !_appState.isAuthenticated) return;
    final pausedUntil = _unreadPausedUntil;
    if (pausedUntil != null && DateTime.now().isBefore(pausedUntil)) return;
    final inFlight = _unreadRefresh;
    if (inFlight != null) return inFlight;
    final future = _refreshUnreadOnce().whenComplete(
      () => _unreadRefresh = null,
    );
    _unreadRefresh = future;
    return future;
  }

  Future<void> _refreshUnreadOnce() async {
    try {
      if (_disposed || !_appState.isAuthenticated) return;
      _setUnread(await _api.unreadCount());
      _networkFailures = 0;
      _unreadPausedUntil = null;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        await _appState.clearSafely();
        stop();
        return;
      }
      if (_isNetworkish(e)) _pauseUnreadPolling();
    } catch (_) {
      /* keep last good value; next poll/refresh retries */
    }
  }

  bool _isNetworkish(DioException e) {
    return e.response == null ||
        e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout;
  }

  void _pauseUnreadPolling() {
    final step =
        _networkBackoffSteps[_networkFailures
            .clamp(0, _networkBackoffSteps.length - 1)
            .toInt()];
    _networkFailures++;
    _unreadPausedUntil = DateTime.now().add(step);
  }

  // While an optimistic mark-read is in flight, a 45s poll tick can return the
  // still-stale (higher) count and momentarily re-raise the badge. Suppress such
  // INCREASES during a mutation; the mutation's own final refreshUnread() sets the
  // true value. Decreases always apply.
  int _inFlightMutations = 0;

  void _setUnread(int n) {
    if (n == _unreadCount || _disposed) return;
    if (_inFlightMutations > 0 && n > _unreadCount) {
      return; // ignore a stale bump
    }
    _unreadCount = n;
    notifyListeners();
  }

  // ── panel list ──────────────────────────────────────────────────────────────
  Future<void> load() async {
    _loading = true;
    _error = null;
    notifyListeners();
    try {
      final page = await _api.list(limit: 30);
      _items = page.items;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        await _appState.clearSafely();
        stop();
        return;
      }
      _error = "Couldn't load notifications. Check your connection and retry.";
    } catch (_) {
      _error = "Couldn't load notifications. Check your connection and retry.";
    } finally {
      _loading = false;
      notifyListeners();
    }
  }

  /// Optimistic mark-one-read: stamp the row + drop the badge instantly, fire the
  /// PATCH, then reconcile via refreshUnread(). The _inFlightMutations guard stops
  /// an independent 45s poll from re-raising the badge with a stale count mid-PATCH.
  Future<void> markReadOptimistic(int id) async {
    final idx = _items.indexWhere((n) => n.id == id);
    if (idx < 0 || _items[idx].isRead) return;
    _items = List.of(_items)..[idx] = _items[idx].markedRead();
    _setUnread((_unreadCount - 1).clamp(0, 1 << 31));
    notifyListeners();
    _inFlightMutations++;
    try {
      await _api.markRead(id);
    } catch (_) {
      /* server reconcile below corrects any drift */
    } finally {
      _inFlightMutations--;
    }
    await refreshUnread();
  }

  Future<void> markAllReadOptimistic() async {
    _items = _items.map((n) => n.isRead ? n : n.markedRead()).toList();
    _setUnread(0);
    notifyListeners();
    _inFlightMutations++;
    try {
      await _api.markAllRead();
    } catch (_) {
      /* reconciled below */
    } finally {
      _inFlightMutations--;
    }
    await refreshUnread();
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _appState.removeListener(_onAuthChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}
