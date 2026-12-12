import 'package:shared_preferences/shared_preferences.dart';

/// Per-user, best-effort gate for the Asset Management first-run coach marks.
class AssetTour {
  AssetTour._();

  static String keyFor(String userId) =>
      'anvatrix.asset_management_tour_done_$userId';

  static Future<bool> isDone(String userId) async {
    if (userId.trim().isEmpty) return true;
    try {
      final preferences = await SharedPreferences.getInstance();
      return preferences.getBool(keyFor(userId)) ?? false;
    } catch (_) {
      return true;
    }
  }

  static Future<void> markDone(String userId) async {
    if (userId.trim().isEmpty) return;
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(keyFor(userId), true);
    } catch (_) {
      // A storage failure must never block the operational page.
    }
  }
}
