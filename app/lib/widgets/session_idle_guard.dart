import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/snackbars.dart';
import '../services/security_api.dart';
import '../state/app_state.dart';

/// Day 184 — client-side idle logout. When the tenant sets a session timeout, sign the user out after
/// that long with NO interaction. This covers the case the security bug-hunt flagged: an app left open
/// in the foreground never times out on the server, because its own background polls keep refreshing the
/// token. The server refresh-expiry remains the backstop for closed / backgrounded apps.
///
/// Disarmed (fully transparent — just returns [child]) when there is no session or no timeout set, so it
/// costs nothing for tenants that don't use it. Wraps the whole route tree (see main.dart builder).
class SessionIdleGuard extends StatefulWidget {
  const SessionIdleGuard({super.key, required this.child});

  final Widget child;

  @override
  State<SessionIdleGuard> createState() => _SessionIdleGuardState();
}

class _SessionIdleGuardState extends State<SessionIdleGuard>
    with WidgetsBindingObserver {
  Timer? _timer;
  int? _timeoutMinutes; // null/0 = disarmed
  String?
  _policyForUser; // the user id we fetched the policy for (refetch when it changes)
  DateTime? _lastBump;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    _timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Coming back to the foreground counts as activity (and re-arms after the OS suspended our timer).
    if (state == AppLifecycleState.resumed) _bump(force: true);
  }

  void _arm() {
    _timer?.cancel();
    final mins = _timeoutMinutes;
    if (mins == null || mins <= 0) return;
    _timer = Timer(Duration(minutes: mins), _onIdle);
  }

  void _bump({bool force = false}) {
    if (_timeoutMinutes == null) return;
    final now = DateTime.now();
    if (!force &&
        _lastBump != null &&
        now.difference(_lastBump!).inSeconds < 15) {
      return; // throttle
    }
    _lastBump = now;
    _arm();
  }

  Future<void> _onIdle() async {
    final app = context.read<AppState>();
    if (!app.isAuthenticated) return;
    AppSnack.info(
      context,
      'You were signed out after a period of inactivity.',
      title: 'Session ended',
    );
    await app.clearSafely(); // freezes/stops movement before auth disappears
  }

  Future<void> _syncPolicy(AppState app) async {
    if (!app.isAuthenticated) {
      _policyForUser = null;
      _timer?.cancel();
      if (_timeoutMinutes != null && mounted) {
        setState(() => _timeoutMinutes = null);
      }
      return;
    }
    final uid = app.currentUser?.id;
    _policyForUser = uid;
    try {
      final mins = await context.read<SecurityApi>().sessionPolicy();
      if (!mounted || context.read<AppState>().currentUser?.id != uid) return;
      if (mins != _timeoutMinutes) setState(() => _timeoutMinutes = mins);
      _bump(force: true);
    } catch (_) {
      _policyForUser = null; // allow a retry on the next auth-change rebuild
    }
  }

  @override
  Widget build(BuildContext context) {
    // Rebuild only when the signed-in user (or auth state) changes — then (re)fetch the policy.
    final uid = context.select<AppState, String?>(
      (a) => a.isAuthenticated ? a.currentUser?.id : null,
    );
    if (uid != _policyForUser) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _syncPolicy(context.read<AppState>());
      });
    }
    if (_timeoutMinutes == null) return widget.child; // disarmed → transparent
    return Listener(
      behavior: HitTestBehavior.translucent, // observe, never consume
      onPointerDown: (_) => _bump(),
      onPointerMove: (_) => _bump(),
      onPointerHover: (_) => _bump(),
      onPointerSignal: (_) => _bump(),
      child: widget.child,
    );
  }
}
