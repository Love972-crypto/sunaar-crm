import 'package:shared_preferences/shared_preferences.dart';

/// Per-USER gate for the one-time Lead Inbox coach-mark tour (Day-43 T4).
///
/// 🔴 Deliberately NOT `tenant_onboarding_progress.tour_completed`: the Day-40
/// signup wizard already sets that flag TRUE for the whole tenant *before*
/// anyone reaches the inbox, so reusing it would suppress this tour forever —
/// and being per-TENANT it would also hide the tour from every invited
/// teammate. This flag is per USER and client-only: zero migration, zero DDL,
/// zero RLS. The key is namespaced by the signed-in user's id.
class InboxTour {
  InboxTour._();

  static String keyFor(String userId) => 'anvatrix.inbox_tour_done_$userId';

  /// True once this user has seen the inbox tour (completed OR skipped). On any
  /// storage error we return `true` — fail safe is to NOT nag / NOT loop.
  static Future<bool> isDone(String userId) async {
    if (userId.trim().isEmpty) return true;
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(keyFor(userId)) ?? false;
    } catch (_) {
      return true; // never block the UI on a broken store
    }
  }

  /// Mark the tour seen for this user. Best-effort — a failure is non-fatal
  /// (worst case the tour shows once more next session).
  static Future<void> markDone(String userId) async {
    if (userId.trim().isEmpty) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(keyFor(userId), true);
    } catch (_) {
      // ignore — non-fatal
    }
  }
}
