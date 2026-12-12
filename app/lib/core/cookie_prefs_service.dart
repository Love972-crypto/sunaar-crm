import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists the user's cookie-banner choice (Day 44 · T4). V1 is **necessary-only**:
/// Anvatrix uses no analytics or advertising SDK, so there is NO "analytics opt-out"
/// toggle (a control that toggles nothing would be deceptive). [analyticsAllowed] is
/// a DORMANT hook kept at `false` — when an analytics SDK lands, gate it on this and
/// add a real category row to the banner.
///
/// A plain [ChangeNotifier] singleton (not Provider-wired) so the banner — mounted in
/// the `MaterialApp.router` builder, above the route tree — can listen without extra
/// plumbing. On web, SharedPreferences is backed by localStorage.
class CookiePrefsService extends ChangeNotifier {
  CookiePrefsService._();
  static final CookiePrefsService instance = CookiePrefsService._();

  static const _kDecided = 'anvatrix.cookie_consent_decided';
  static const _kAnalytics = 'anvatrix.cookie_analytics_allowed';

  SharedPreferences? _prefs;
  bool _decided = false;
  bool _analyticsAllowed = false;

  /// True once the user has acknowledged the banner — it never shows again.
  bool get decided => _decided;

  /// Dormant hook for a future analytics SDK. Always `false` in V1 (no SDK exists).
  bool get analyticsAllowed => _analyticsAllowed;

  /// Load the saved choice. Call ONCE before `runApp` (see `main.dart`). On any
  /// storage error we default to "not decided" so the disclosure still shows.
  Future<void> init() async {
    try {
      _prefs = await SharedPreferences.getInstance();
      _decided = _prefs?.getBool(_kDecided) ?? false;
      _analyticsAllowed = _prefs?.getBool(_kAnalytics) ?? false;
    } catch (_) {
      _decided = false;
      _analyticsAllowed = false;
    }
  }

  /// Acknowledge the necessary-cookies notice — hides the banner for good.
  Future<void> accept() async {
    if (_decided) return;
    _decided = true;
    notifyListeners();
    try {
      await _prefs?.setBool(_kDecided, true);
    } catch (_) {
      // non-fatal — worst case the banner reappears next session
    }
  }

  /// TEST-ONLY: reset in-memory state so each test starts undecided.
  @visibleForTesting
  void debugReset() {
    _decided = false;
    _analyticsAllowed = false;
    _prefs = null;
  }
}
