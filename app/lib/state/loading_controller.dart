import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

/// App-wide blocking-loader state for the branded [LoadingOverlay]. Wrap any async
/// ACTION the user waits on (submit, edit, apply-filters, etc.) in [run] — the
/// branded overlay shows automatically while it runs, with smoothing so the app
/// still feels fast:
///   • MIN-DELAY (200ms): an action that finishes quickly NEVER flashes the loader.
///   • MIN-SHOW (450ms): once shown, it stays at least this long — no flicker.
/// Re-entrant: nested/parallel `run`s are reference-counted; the overlay hides only
/// when the LAST one finishes.
class LoadingController extends ChangeNotifier {
  // Show only if the action runs longer than this (so genuinely-fast ops never
  // flash the loader), but low enough that any real network/DB wait surfaces it.
  static const _minDelay = Duration(milliseconds: 120);
  // Once shown, keep it at least this long so it never flickers.
  static const _minShow = Duration(milliseconds: 350);

  int _active = 0;
  bool _visible = false;
  bool _minShowActive = false;
  Timer? _delayTimer;
  Timer? _minShowTimer;
  bool _disposed = false;

  bool get visible => _visible;

  /// Run [action] with the blocking loader (shown only if it takes >200ms).
  Future<T> run<T>(Future<T> Function() action) async {
    _begin();
    try {
      return await action();
    } finally {
      _end();
    }
  }

  void _begin() {
    _active++;
    if (_active == 1 && !_visible) {
      _delayTimer?.cancel();
      _delayTimer = Timer(_minDelay, () {
        if (_active > 0) _show();
      });
    }
  }

  void _end() {
    if (_active > 0) _active--;
    if (_active == 0) {
      _delayTimer?.cancel(); // finished within the delay → never flashed
      if (_visible && !_minShowActive) _hide();
      // if still inside the min-show window, the min-show timer hides it.
    }
  }

  void _show() {
    _visible = true;
    _minShowActive = true;
    _minShowTimer?.cancel();
    _minShowTimer = Timer(_minShow, () {
      _minShowActive = false;
      if (_active == 0) _hide();
    });
    _notify();
  }

  void _hide() {
    _visible = false;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _delayTimer?.cancel();
    _minShowTimer?.cancel();
    super.dispose();
  }
}

/// Ergonomic call-site: `await context.runLoading(() async { … })`. This is the
/// STANDARD way to wrap any user-awaited action (Definition of Done) so every
/// future feature gets the branded loader without extra UI code.
extension LoadingX on BuildContext {
  Future<T> runLoading<T>(Future<T> Function() action) =>
      read<LoadingController>().run(action);
}
