import 'dart:async';

import 'package:flutter/foundation.dart';

import 'realtime_connect_stub.dart'
    if (dart.library.io) 'realtime_connect_io.dart'
    if (dart.library.js_interop) 'realtime_connect_web.dart';

/// App-wide real-time client (singleton). Holds ONE SSE stream to `/v1/events`
/// and rebroadcasts each "resource changed" ping ('calls' | 'customers') on
/// [changes]. Pages subscribe via AutoRefreshMixin and refetch the changed
/// resource (invalidate-and-refetch) — instantly, with no manual refresh.
///
/// Resilience: a dropped connection reconnects with exponential backoff (1s →
/// 30s, reset on a healthy event). The token is read fresh on each (re)connect
/// via [tokenProvider], so a refreshed access token is picked up automatically.
/// A silently-stalled stream is still covered by each page's slow-poll fallback.
class RealtimeService {
  RealtimeService._();

  /// The shared instance. Started after login, stopped on logout (see main).
  static final RealtimeService instance = RealtimeService._();

  final StreamController<String> _changes = StreamController<String>.broadcast();

  /// Resource names that just changed for this tenant ('calls' | 'customers').
  Stream<String> get changes => _changes.stream;

  String? _baseUrl;
  String? Function()? _tokenProvider;
  StreamSubscription<String>? _sub;
  Timer? _reconnect;
  Duration _backoff = const Duration(seconds: 1);
  bool _running = false;

  bool get isRunning => _running;

  /// Begin streaming. Idempotent — a second call while running is a no-op.
  void start({
    required String baseUrl,
    required String? Function() tokenProvider,
  }) {
    _baseUrl = baseUrl;
    _tokenProvider = tokenProvider;
    if (_running) return;
    _running = true;
    _connect();
  }

  /// Stop streaming + cancel any pending reconnect (logout / app teardown).
  void stop() {
    _running = false;
    _reconnect?.cancel();
    _reconnect = null;
    _sub?.cancel();
    _sub = null;
    _backoff = const Duration(seconds: 1);
  }

  void _connect() {
    if (!_running) return;
    final base = _baseUrl;
    final token = _tokenProvider?.call();
    if (base == null || token == null || token.isEmpty) {
      _scheduleReconnect(); // not signed in yet — retry shortly
      return;
    }
    try {
      _sub = connectRealtime(base, token).listen(
        (data) {
          _backoff = const Duration(seconds: 1); // healthy → reset backoff
          final resource = parseResource(data);
          if (resource != null && !_changes.isClosed) _changes.add(resource);
        },
        onError: (_) => _onDisconnect(),
        onDone: _onDisconnect,
        cancelOnError: true,
      );
    } catch (_) {
      _onDisconnect();
    }
  }

  void _onDisconnect() {
    _sub?.cancel();
    _sub = null;
    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (!_running || _reconnect != null) return;
    final delay = _backoff;
    final nextMs = (_backoff.inMilliseconds * 2).clamp(1000, 30000);
    _backoff = Duration(milliseconds: nextMs);
    _reconnect = Timer(delay, () {
      _reconnect = null;
      _connect();
    });
  }

  /// Extract the resource name from an SSE `data:` payload, e.g.
  /// `{"resource":"calls"}` → `'calls'`. Returns null if absent/malformed.
  @visibleForTesting
  static String? parseResource(String data) {
    final m = RegExp(r'"resource"\s*:\s*"([^"]+)"').firstMatch(data);
    return m?.group(1);
  }

  /// Push a change onto [changes] directly — TEST ONLY, to drive subscribers without a live stream.
  @visibleForTesting
  void debugEmit(String resource) {
    if (!_changes.isClosed) _changes.add(resource);
  }
}
