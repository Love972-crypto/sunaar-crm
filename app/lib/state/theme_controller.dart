import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Owns the app's light/dark/system [ThemeMode] and persists the user's choice
/// to [SharedPreferences]. Provided app-wide (see `main.dart`); the root
/// `MaterialApp.router` watches it to pick `theme` vs `darkTheme`.
///
/// Defaults to [ThemeMode.light] so the (previously light-only) app boots
/// exactly as before until the user toggles.
class ThemeController extends ChangeNotifier {
  ThemeController._(this._mode);

  /// A light-default controller that does NOT touch persistence — for tests and
  /// any synchronous early-boot path.
  ThemeController.initial() : _mode = ThemeMode.light;

  ThemeMode _mode;
  ThemeMode get mode => _mode;

  bool get isDark => _mode == ThemeMode.dark;

  static const String _prefsKey = 'app_theme_mode';

  /// Reads the saved preference once at boot. Call before `runApp` (like
  /// `AppState.init`) so the first frame already paints the chosen theme.
  static Future<ThemeController> load() async {
    final prefs = await SharedPreferences.getInstance();
    return ThemeController._(_decode(prefs.getString(_prefsKey)));
  }

  Future<void> setMode(ThemeMode mode) async {
    if (_mode == mode) return;
    _mode = mode;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKey, _encode(mode));
  }

  /// Flip between explicit light and dark (ignores system mode).
  Future<void> toggle() =>
      setMode(_mode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark);

  static ThemeMode _decode(String? raw) => switch (raw) {
    'dark' => ThemeMode.dark,
    'system' => ThemeMode.system,
    _ => ThemeMode.light,
  };

  static String _encode(ThemeMode mode) => switch (mode) {
    ThemeMode.dark => 'dark',
    ThemeMode.system => 'system',
    ThemeMode.light => 'light',
  };
}
