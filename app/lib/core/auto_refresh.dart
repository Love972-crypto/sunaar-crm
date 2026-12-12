import 'dart:async';

import 'package:flutter/widgets.dart';

import '../services/realtime_service.dart';

/// Drop-in live refresh for any list/detail page — so data another device or agent changed shows up
/// without a manual refresh (Issue 6). Two layers:
///
///  1. PUSH (instant) — if the page declares [realtimeResource], it subscribes to the app-wide SSE
///     stream ([RealtimeService]) and re-runs [onAutoRefresh] the moment the server pings that
///     resource ('calls' | 'customers'). This is the real-time path.
///  2. POLL (fallback) — a slow silent re-fetch on a timer + on app-foreground, so a silently
///     stalled/dropped stream (or a page with no realtime resource) still converges. The interval
///     is intentionally slow when push is active (push does the heavy lifting) and quicker when it
///     isn't.
///
/// Usage — a page's State:
/// ```dart
/// class _FooState extends State<Foo> with WidgetsBindingObserver, AutoRefreshMixin {
///   @override String? get realtimeResource => 'customers';   // opt into push
///   @override void initState() { super.initState(); _load(); startAutoRefresh(); }
///   @override void dispose() { stopAutoRefresh(); super.dispose(); }
///   @override Future<void> onAutoRefresh() => _load(silent: true);
/// }
/// ```
/// [onAutoRefresh] MUST be silent — keep the current data painted (no loader flash) and guard
/// against overlapping fetches — so a background tick or push never disrupts what the user sees.
mixin AutoRefreshMixin<T extends StatefulWidget>
    on State<T>, WidgetsBindingObserver {
  Timer? _autoRefreshTimer;
  StreamSubscription<String>? _rtSub;
  bool _foreground = true;

  /// The resource this page cares about ('calls' | 'customers'). Override to opt into instant push.
  /// null (default) = polling only.
  String? get realtimeResource => null;

  /// How often to silently re-fetch while open + foregrounded. SSE push is the primary live path
  /// when [realtimeResource] is set, but it can be silently blocked end-to-end in some deployments
  /// (a proxy that buffers `text/event-stream`, or a pooled Postgres connection that drops LISTEN) —
  /// in which case the screen would otherwise sit stale until a manual refresh. So the safety poll
  /// stays brisk (~20s) either way, guaranteeing the page converges on its own within seconds even
  /// when not a single push gets through. Override per page if needed.
  Duration get autoRefreshInterval => const Duration(seconds: 20);

  /// Re-fetch silently. Implementations should NOT blank to a loader and should skip when a fetch
  /// is already in flight.
  Future<void> onAutoRefresh();

  /// Call once after the first load (e.g. end of initState). Registers the lifecycle observer, arms
  /// the poll, and (if [realtimeResource] is set) subscribes to the push stream. Safe to call again.
  void startAutoRefresh() {
    WidgetsBinding.instance.addObserver(this);
    _ensureAutoRefreshTimer();
    _subscribeRealtime();
  }

  /// Call from dispose() to stop the poll, drop the push subscription, and unregister the observer.
  void stopAutoRefresh() {
    WidgetsBinding.instance.removeObserver(this);
    _autoRefreshTimer?.cancel();
    _autoRefreshTimer = null;
    _rtSub?.cancel();
    _rtSub = null;
  }

  void _subscribeRealtime() {
    final resource = realtimeResource;
    if (resource == null || _rtSub != null) return;
    _rtSub = RealtimeService.instance.changes.where((r) => r == resource).listen((
      _,
    ) {
      // Push arrived → refresh now, unless backgrounded (never wake the server off-screen).
      if (mounted && _foreground) onAutoRefresh();
    });
  }

  void _ensureAutoRefreshTimer() {
    _autoRefreshTimer ??= Timer.periodic(autoRefreshInterval, (_) {
      if (mounted) onAutoRefresh();
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      // Returned to the app — refresh immediately (something may have changed while away) and re-arm.
      if (mounted) onAutoRefresh();
      _ensureAutoRefreshTimer();
    } else {
      _foreground = false;
      // Backgrounded — never wake the server off-screen.
      _autoRefreshTimer?.cancel();
      _autoRefreshTimer = null;
    }
  }
}
