import 'package:shared_preferences/shared_preferences.dart';

/// Per-USER gate for the one-time "set up call sync" dashboard callout (Day 92). Same shape
/// as [InboxTour] — client-only, namespaced by the signed-in user's id (zero migration / DDL
/// / RLS). Fail-safe to dismissed (`true`) on any storage error so it can never nag in a loop.
class OemSetupTour {
  OemSetupTour._();

  static String keyFor(String userId) =>
      'anvatrix.call_sync_setup_dismissed_$userId';

  static Future<bool> isDismissed(String userId) async {
    if (userId.trim().isEmpty) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(keyFor(userId)) ?? false;
    } catch (_) {
      return true; // never block the UI on a broken store
    }
  }

  static Future<void> dismiss(String userId) async {
    if (userId.trim().isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(keyFor(userId), true);
    } catch (_) {
      // ignore — non-fatal
    }
  }
}
