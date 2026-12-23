import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/user.dart';
import '../services/call_sync_api.dart';

/// Single source of truth for session + selection state (apptask Day-11 T2),
/// exposed app-wide via `provider`'s ChangeNotifierProvider (see `main.dart`).
/// UI reads it with `context.watch<AppState>()`; services mutate it through the
/// methods below.
///
/// The session (access + refresh tokens + user) is persisted to
/// `shared_preferences`, so a reload / app relaunch keeps the user signed in
/// until the refresh token is rejected or they log out (apptask Day 14).
class AppState extends ChangeNotifier {
  static const _kAccess = 'anvatrix.access_token';
  static const _kRefresh = 'anvatrix.refresh_token';
  static const _kUser = 'anvatrix.user';
  static const _kHrHiddenTenant = 'anvatrix.hr_hidden_for_owner_tenant';

  SharedPreferences? _prefs;

  AppUser? _currentUser;
  String? _currentTenantId;
  String? _accessToken;
  String? _refreshToken;
  String? _selectedCustomerId;
  String? _pendingDeepLink;
  String? _hrHiddenTenantId;

  AppUser? get currentUser => _currentUser;
  String? get currentTenantId => _currentTenantId;
  String? get accessToken => _accessToken;
  String? get refreshToken => _refreshToken;
  String? get selectedCustomerId => _selectedCustomerId;
  String? get pendingDeepLink => _pendingDeepLink;

  bool get isAuthenticated => _accessToken != null && _currentUser != null;

  /// The owner's "hide the HR section" menu preference (workspace setting
  /// `hr_hidden_for_owner`). True ONLY for a signed-in `super_admin` whose
  /// workspace has it switched on — every other role always reads false, so
  /// their navigation, landing and routes are untouched. Presentation-only:
  /// no HR API or data depends on it.
  ///
  /// The value is remembered per workspace (not per session) so the owner's
  /// next login lands on the right home without waiting for a settings fetch;
  /// it is only a boolean menu preference, and it never applies to a
  /// different workspace or role.
  bool get ownerHrHidden =>
      _currentUser?.role == 'super_admin' &&
      _hrHiddenTenantId != null &&
      _hrHiddenTenantId == _currentTenantId;

  /// Record the workspace's current `hr_hidden_for_owner` value (after a
  /// settings read or the owner's own toggle). No-op for non-owners. Notifies
  /// only on a real change so the router/nav re-evaluate once.
  void setOwnerHrHidden(bool hidden) {
    final tenantId = _currentTenantId;
    if (_currentUser?.role != 'super_admin' || tenantId == null) return;
    final before = ownerHrHidden;
    if (hidden) {
      _hrHiddenTenantId = tenantId;
      _prefs?.setString(_kHrHiddenTenant, tenantId);
    } else {
      _hrHiddenTenantId = null;
      _prefs?.remove(_kHrHiddenTenant);
    }
    if (before != ownerHrHidden) notifyListeners();
  }

  // CRM-Lite calling (23-Dec-2026): the calling duties the signed-in person holds, read once
  // per sign-in by the app shell. Presentation-only — it decides whether "Calling" shows in the
  // menu of somebody who is not an owner/admin; the server decides what they can read.
  List<String> _callingDuties = const [];
  String? _callingDutiesUserId;

  /// True once [setCallingDuties] has run for the signed-in person.
  bool get callingDutiesKnown =>
      _currentUser != null && _callingDutiesUserId == _currentUser!.id;

  /// The signed-in person does thank-you / birthday / kitty calling.
  bool get hasCallingDuty => callingDutiesKnown && _callingDuties.isNotEmpty;

  void setCallingDuties(List<String> duties) {
    final user = _currentUser;
    if (user == null) return;
    final before = hasCallingDuty;
    final wasKnown = callingDutiesKnown;
    _callingDuties = List.unmodifiable(duties);
    _callingDutiesUserId = user.id;
    if (before != hasCallingDuty || !wasKnown) notifyListeners();
  }

  /// Invoked at the END of [clear] (logout OR a failed-refresh dead session) so
  /// session-scoped services can re-arm. FcmService wires this in `main.dart` to
  /// re-enable push registration for the next login. Optional; null = no-op.
  VoidCallback? onSessionCleared;

  /// Native movement reliability boundary. Production logout/dead-session
  /// paths await this before credentials are erased so the previous exact
  /// collector is frozen, marked, and stopped under its original account.
  Future<void> Function()? beforeSessionClear;
  Future<void>? _safeClearInFlight;

  /// Load any persisted session from disk. Call ONCE at startup (see `main.dart`)
  /// BEFORE building the router, so the first auth-redirect sees the real state.
  Future<void> init() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _prefs = prefs;
      final access = prefs.getString(_kAccess);
      final refresh = prefs.getString(_kRefresh);
      final userJson = prefs.getString(_kUser);
      _hrHiddenTenantId = prefs.getString(_kHrHiddenTenant);
      if (access != null && refresh != null && userJson != null) {
        _accessToken = access;
        _refreshToken = refresh;
        _currentUser = AppUser.fromJson(
          jsonDecode(userJson) as Map<String, dynamic>,
        );
        _currentTenantId = _currentUser?.tenantId;
      }
    } catch (_) {
      // Corrupt or unavailable storage → start logged out (never crash on boot).
    }
  }

  /// Store a full session after a successful login / refresh.
  void setSession({
    required AppUser user,
    required String accessToken,
    required String refreshToken,
  }) {
    _currentUser = user;
    _currentTenantId = user.tenantId;
    _accessToken = accessToken;
    _refreshToken = refreshToken;
    _persistSession();
    notifyListeners();
  }

  /// Swap only the tokens (used by the 401 → refresh interceptor). By default it
  /// does NOT notify, so an in-flight request can rotate tokens without forcing
  /// a widget rebuild mid-flight; pass [notify] = true when a listener must react.
  void updateTokens({
    required String accessToken,
    required String refreshToken,
    bool notify = false,
  }) {
    _accessToken = accessToken;
    _refreshToken = refreshToken;
    _prefs?.setString(_kAccess, accessToken);
    _prefs?.setString(_kRefresh, refreshToken);
    if (notify) notifyListeners();
  }

  /// Replace the signed-in user in place (e.g. after a self-profile edit) so the
  /// topbar name/avatar reflect it immediately. Tokens are left untouched.
  void updateCurrentUser(AppUser user) {
    _currentUser = user;
    _currentTenantId = user.tenantId;
    _persistSession();
    notifyListeners();
  }

  /// Remember which customer the user opened (deep-link / cross-page context).
  void selectCustomer(String? customerId) {
    _selectedCustomerId = customerId;
    notifyListeners();
  }

  /// Quarantine an in-app route derived from a notification tapped BEFORE the
  /// user was authenticated. [LoginPage] consumes and discards it after sign-in
  /// so the required Punch In / Organisation first landing cannot be bypassed.
  ///
  /// Deliberately NOT persisted and does NOT notify: a stale link across app
  /// restarts would misdirect, on a shared device it must never survive a user
  /// switch (it is also wiped in [clear]), and no widget needs to rebuild on a stash.
  void stashDeepLink(String route) {
    _pendingDeepLink = route;
  }

  /// Atomically read-and-clear the stashed deep link (null if none). Idempotent:
  /// a second call returns null, so stale pre-auth intent cannot survive login.
  String? consumePendingDeepLink() {
    final route = _pendingDeepLink;
    _pendingDeepLink = null;
    return route;
  }

  /// Wipe everything — logout, or a failed token refresh.
  Future<void> clearSafely() {
    final existing = _safeClearInFlight;
    if (existing != null) return existing;
    late final Future<void> future;
    future = _clearSafely().whenComplete(() {
      if (identical(_safeClearInFlight, future)) _safeClearInFlight = null;
    });
    _safeClearInFlight = future;
    return future;
  }

  Future<void> _clearSafely() async {
    try {
      await beforeSessionClear?.call();
    } catch (_) {
      // Security still requires local credential removal. The lifecycle
      // listener performs a second best-effort exact stop after notify.
    } finally {
      clear();
    }
  }

  /// Synchronous fallback retained for initialization/tests. Authenticated
  /// production paths use [clearSafely] so movement ownership is fenced first.
  void clear() {
    _currentUser = null;
    _callingDuties = const [];
    _callingDutiesUserId = null;
    _currentTenantId = null;
    _accessToken = null;
    _refreshToken = null;
    _selectedCustomerId = null;
    // Shared-device safety: never let User A's tapped-but-unreplayed deep link
    // survive into User B's session.
    _pendingDeepLink = null;
    _prefs?.remove(_kAccess);
    _prefs?.remove(_kRefresh);
    _prefs?.remove(_kUser);
    // Day 101 — kill the background call-sync credential on logout so a signed-out device can
    // never keep uploading calls. The native worker treats a missing token / disabled flag as
    // "do nothing"; the next login re-mints + re-enables it.
    // Day 107 — the token now lives in the Keystore-encrypted SecureTokenStore; wipe BOTH that
    // (fire-and-forget) and any legacy plaintext copy. bg_sync_allowed=false stops the worker
    // immediately even before the async clear lands.
    _prefs?.remove('anvatrix.device_sync_token');
    unawaited(CallSyncApi.clearSecureDeviceSyncToken());
    _prefs?.setBool('anvatrix.bg_sync_allowed', false);
    onSessionCleared
        ?.call(); // re-arm FCM etc. for the next login (logout + dead-session)
    notifyListeners();
  }

  void _persistSession() {
    final prefs = _prefs;
    final user = _currentUser;
    final access = _accessToken;
    final refresh = _refreshToken;
    if (prefs == null || user == null || access == null || refresh == null) {
      return;
    }
    prefs.setString(_kAccess, access);
    prefs.setString(_kRefresh, refresh);
    prefs.setString(_kUser, jsonEncode(user.toJson()));
  }
}
