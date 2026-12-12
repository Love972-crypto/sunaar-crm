import 'dart:async';

// Private fields are assigned from named/required params in the initializer list —
// they can't be named initializing formals.
// ignore_for_file: prefer_initializing_formals
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../services/offline_queue.dart';

/// D192 — app-wide connectivity state + the offline write-queue drain driver.
///
/// Watches `connectivity_plus` for the online↔offline edge. On regaining
/// connectivity it drains the [OfflineQueue] (replaying each queued mutation
/// through the shared authed [Dio]; the server's Idempotency-Key dedup makes a
/// replay of an already-applied write a no-op). Exposes `online` + `pendingCount`
/// so the shell can show an offline banner + "N changes will sync" indicator, and
/// so a page can react (e.g. a punch screen showing "saved offline").
///
/// `connectivity_plus` reports the TRANSPORT (wifi/mobile/none), not real
/// reachability — a captive portal still reads "wifi". So a drain never trusts
/// the transport blindly: it replays and lets the actual request result decide
/// (a network failure just re-queues the tail).
class ConnectivityController extends ChangeNotifier {
  ConnectivityController({
    required OfflineQueue queue,
    required Dio dio,
    Connectivity? connectivity,
  })  : _queue = queue,
        _dio = dio,
        _connectivity = connectivity ?? Connectivity();

  final OfflineQueue _queue;
  final Dio _dio;
  final Connectivity _connectivity;
  StreamSubscription<List<ConnectivityResult>>? _sub;

  bool _online = true;
  int _pending = 0;
  bool _draining = false;

  bool get online => _online;
  int get pendingCount => _pending;
  bool get hasPending => _pending > 0;

  Future<void> start() async {
    _applyResults(await _connectivity.checkConnectivity());
    _pending = await _queue.count();
    _sub = _connectivity.onConnectivityChanged.listen(_applyResults);
    notifyListeners();
    // A queue left over from a prior run (app killed before it drained) gets no
    // fresh offline→online edge when we're ALREADY online at launch — so drain
    // it now, else leftover punches sit forever under a "Syncing…" banner that
    // never actually syncs. drain() is single-flighted, so a racing edge is safe.
    if (_online && _pending > 0) unawaited(drain());
  }

  static bool _isOnline(List<ConnectivityResult> r) =>
      r.isNotEmpty && r.any((e) => e != ConnectivityResult.none);

  void _applyResults(List<ConnectivityResult> r) {
    final wasOnline = _online;
    _online = _isOnline(r);
    notifyListeners();
    // Rising edge offline→online → drain the queue.
    if (_online && !wasOnline) unawaited(drain());
  }

  /// A mutation was just queued (called by the ApiClient interceptor) — bump the
  /// visible count. Kept separate from the queue write so the UI updates instantly.
  Future<void> onEnqueued() async {
    _pending = await _queue.count();
    notifyListeners();
  }

  /// Replay the queue. Safe to call repeatedly (single-flight); refreshes the
  /// pending count when done. Also invokable from a manual "Retry now" button.
  Future<void> drain() async {
    if (_draining) return;
    _draining = true;
    try {
      await _queue.drain(_dio);
    } catch (_) {
      // never throw out of the background driver
    } finally {
      _pending = await _queue.count();
      _draining = false;
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }
}
