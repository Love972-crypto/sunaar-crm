import 'dart:async';

import 'package:flutter/material.dart';

import '../services/tenant_brand_api.dart';
import 'app_state.dart';

/// App-wide per-tenant BRANDING (white-label, Day 186). After the user signs in,
/// fetches `GET /v1/white-label` and exposes the tenant's brand color + logo so
/// the root [MaterialApp] can re-theme (seed + [ColorScheme.primary]) and the
/// in-app topbar can swap the Anvatrix mark for the tenant logo.
///
/// Mirrors [NotificationsController]'s self-owned auth-edge pattern: it listens
/// to [AppState] directly (never competing for the single
/// `AppState.onSessionCleared` callback that FCM owns), fetches on the
/// false→true edge (login / warm-start), and clears on true→false (logout /
/// dead session) so User B never inherits User A's brand.
///
/// Null [brandPrimary] / [logoUrl] → the default Anvatrix theme + marketing mark.
/// Fetching is best-effort: any error leaves the defaults in place (branding is
/// cosmetic and must never block or break the app).
class TenantBrandController extends ChangeNotifier {
  TenantBrandController(this._api, this._appState) {
    _wasAuthed = _appState.isAuthenticated;
    _appState.addListener(_onAuthChanged);
    if (_wasAuthed) unawaited(_fetch());
  }

  final TenantBrandApi _api;
  final AppState _appState;

  Color? _brandPrimary;
  String? _logoUrl;
  bool _disposed = false;

  late bool _wasAuthed;

  /// The tenant's primary brand color, or null → default Anvatrix indigo.
  Color? get brandPrimary => _brandPrimary;

  /// The tenant's logo (public URL), or null → the Anvatrix mark.
  String? get logoUrl => _logoUrl;

  // ── lifecycle ───────────────────────────────────────────────────────────────
  void _onAuthChanged() {
    final now = _appState.isAuthenticated;
    if (now == _wasAuthed) return;
    _wasAuthed = now;
    if (now) {
      unawaited(_fetch());
    } else {
      clear();
    }
  }

  Future<void> _fetch() async {
    try {
      final cfg = await _api.getConfig();
      if (_disposed) return;
      _apply(brandColor: cfg.brandColor, logoUrl: cfg.logoUrl);
    } catch (_) {
      // Best-effort: keep whatever we have (defaults on a cold session). Branding
      // is cosmetic — a failed fetch must never surface an error or block boot.
    }
  }

  void _apply({required String? brandColor, required String? logoUrl}) {
    final next = _parseHex(brandColor);
    final changed = next != _brandPrimary || logoUrl != _logoUrl;
    _brandPrimary = next;
    _logoUrl = logoUrl;
    if (changed && !_disposed) notifyListeners();
  }

  /// Push a fresh config from a mutation (e.g. the Branding settings card saved a
  /// new color or logo) so the theme + topbar re-tint immediately, with no
  /// refetch and no manual refresh.
  void applyConfig({required String? brandColor, required String? logoUrl}) =>
      _apply(brandColor: brandColor, logoUrl: logoUrl);

  /// Reset to the default Anvatrix theme (logout / dead session).
  void clear() {
    if (_brandPrimary == null && _logoUrl == null) return;
    _brandPrimary = null;
    _logoUrl = null;
    if (!_disposed) notifyListeners();
  }

  /// Parse a `#RRGGBB` (or `#AARRGGBB`) hex string into a [Color]; null / malformed
  /// → null (falls back to the default theme). Tolerant of a missing `#`.
  static Color? _parseHex(String? hex) {
    if (hex == null) return null;
    var h = hex.trim();
    if (h.startsWith('#')) h = h.substring(1);
    if (h.length == 6) h = 'FF$h'; // add opaque alpha
    if (h.length != 8) return null;
    final v = int.tryParse(h, radix: 16);
    if (v == null) return null;
    return Color(v);
  }

  @override
  void dispose() {
    _disposed = true;
    _appState.removeListener(_onAuthChanged);
    super.dispose();
  }
}
