import 'dart:async';

import 'package:flutter/material.dart';

import 'theme.dart';

/// The app-wide ROOT ScaffoldMessenger key (still wired to `MaterialApp.router`, so any
/// legacy `ScaffoldMessenger.of(context)` lookups keep resolving). Toasts themselves no
/// longer go through ScaffoldMessenger — see [AppSnack].
final GlobalKey<ScaffoldMessengerState> rootMessengerKey =
    GlobalKey<ScaffoldMessengerState>();

enum _SnackType { success, error, warning, info }

/// Branded toast notifications.
///
/// Rendered through the ROOT [Overlay] (above every route, drawer, side-sheet and dialog)
/// as a SINGLE entry. This fixes two long-standing bugs of the old ScaffoldMessenger
/// approach:
///   1. DOUBLE toasts — a ScaffoldMessenger paints its current SnackBar on *every* live
///      descendant Scaffold, so with a page Scaffold + an open side-sheet Scaffold the
///      same toast appeared twice (once on the page, once inside the sheet).
///   2. CLIPPING — a page-level toast sat half-hidden behind an open right-side sheet.
///
/// One toast shows at a time; a new one replaces the current (with a quick out/in).
class AppSnack {
  AppSnack._();

  static OverlayEntry? _current;

  static void _show(
    BuildContext context,
    _SnackType type,
    String title,
    String message,
  ) {
    // rootOverlay: true → the top-most overlay (the root Navigator's), which sits ABOVE
    // every pushed route including `useRootNavigator` side-sheets and dialogs.
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (overlay == null) return;

    final (Color bg, IconData icon) = switch (type) {
      _SnackType.success => (AppColors.successInk, Icons.check_circle_rounded),
      _SnackType.error => (AppColors.errorInk, Icons.error_rounded),
      _SnackType.warning => (
        const Color(0xFFA8680B),
        Icons.warning_amber_rounded,
      ),
      _SnackType.info => (AppColors.primary, Icons.info_rounded),
    };

    // Replace any visible toast immediately — never stack, never double.
    _remove();

    late final OverlayEntry entry;
    entry = OverlayEntry(
      builder: (_) => _SnackHost(
        bg: bg,
        icon: icon,
        title: title,
        message: message,
        onDismissed: () {
          if (_current == entry) _current = null;
          if (entry.mounted) entry.remove();
        },
      ),
    );
    _current = entry;
    overlay.insert(entry);
  }

  static void _remove() {
    final e = _current;
    _current = null;
    if (e != null && e.mounted) e.remove();
  }

  static void success(
    BuildContext context,
    String message, {
    String title = 'Done',
  }) => _show(context, _SnackType.success, title, message);

  static void error(
    BuildContext context,
    String message, {
    String title = 'Oops',
  }) => _show(context, _SnackType.error, title, message);

  static void warning(
    BuildContext context,
    String message, {
    String title = 'Heads up',
  }) => _show(context, _SnackType.warning, title, message);

  static void info(
    BuildContext context,
    String message, {
    String title = 'FYI',
  }) => _show(context, _SnackType.info, title, message);

  /// Context-free WARNING toast — for places with no widget `BuildContext`
  /// (e.g. a Dio error interceptor). Resolves the root Overlay via
  /// [rootMessengerKey]'s context (it wraps the root Navigator, so
  /// `rootOverlay: true` finds it). Best-effort: a no-op (never throws) until
  /// [MaterialApp] / the Flutter binding is mounted, so a callsite like an error
  /// interceptor can fire it unconditionally without risking a secondary throw.
  static void globalWarning(String message, {String title = 'Heads up'}) {
    try {
      final ctx = rootMessengerKey.currentContext;
      if (ctx == null) return;
      _show(ctx, _SnackType.warning, title, message);
    } catch (_) {
      // No binding / no overlay yet — a toast is purely informational, so it must
      // never escalate into an error of its own.
    }
  }
}

/// Positions the toast at the bottom-centre (clear of an open side-sheet), animates it
/// in, auto-dismisses after 4s, and animates out on close — then asks [AppSnack] to drop
/// the overlay entry. Owns its own lifecycle so the toast is fully self-contained.
class _SnackHost extends StatefulWidget {
  const _SnackHost({
    required this.bg,
    required this.icon,
    required this.title,
    required this.message,
    required this.onDismissed,
  });

  final Color bg;
  final IconData icon;
  final String title;
  final String message;
  final VoidCallback onDismissed;

  @override
  State<_SnackHost> createState() => _SnackHostState();
}

class _SnackHostState extends State<_SnackHost>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final Animation<double> _fade = CurvedAnimation(
    parent: _c,
    curve: Curves.easeOutCubic,
    reverseCurve: Curves.easeInCubic,
  );
  late final Animation<Offset> _slide = Tween<Offset>(
    begin: const Offset(0, 0.35),
    end: Offset.zero,
  ).animate(_fade);

  Timer? _auto;
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _c.forward();
    _auto = Timer(const Duration(seconds: 4), _dismiss);
  }

  Future<void> _dismiss() async {
    if (_leaving) return;
    _leaving = true;
    _auto?.cancel();
    try {
      if (mounted) await _c.reverse();
    } catch (_) {
      // Controller disposed mid-flight (a new toast replaced this one) — ignore.
    }
    widget.onDismissed();
  }

  @override
  void dispose() {
    _auto?.cancel();
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: SafeArea(
        child: Align(
          alignment: Alignment.bottomCenter,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
            child: FadeTransition(
              opacity: _fade,
              child: SlideTransition(
                position: _slide,
                child: _SnackCard(
                  bg: widget.bg,
                  icon: widget.icon,
                  title: widget.title,
                  message: widget.message,
                  onClose: _dismiss,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SnackCard extends StatelessWidget {
  const _SnackCard({
    required this.bg,
    required this.icon,
    required this.title,
    required this.message,
    required this.onClose,
  });

  final Color bg;
  final IconData icon;
  final String title;
  final String message;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      container: true,
      liveRegion: true,
      label: message.trim().isEmpty ? title : '$title. $message',
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Material(
          color: bg,
          elevation: 6,
          shadowColor: Colors.black.withValues(alpha: 0.3),
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 6, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(icon, color: Colors.white, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      if (message.trim().isNotEmpty) ...[
                        const SizedBox(height: 2),
                        Text(
                          message,
                          style: TextStyle(
                            color: Colors.white.withValues(alpha: 0.92),
                            fontSize: 13,
                            height: 1.35,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'Dismiss notification',
                  onPressed: onClose,
                  icon: Icon(
                    Icons.close_rounded,
                    color: Colors.white.withValues(alpha: 0.85),
                    size: 18,
                  ),
                  constraints: const BoxConstraints(
                    minWidth: 36,
                    minHeight: 36,
                  ),
                  padding: EdgeInsets.zero,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
