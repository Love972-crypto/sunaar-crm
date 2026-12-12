import 'dart:async';

import 'package:flutter/material.dart';

import '../core/theme.dart';
import '../services/customer_api.dart' show WhatsappWindow;

/// The WhatsApp 24h service-window chip (§7.6 Day 75/76) — a live "Free reply window: Hh Mm"
/// countdown while the window is open, or "Window closed — template only" once it lapses.
///
/// Owns its OWN 30s ticker (cancelled on dispose) so the countdown updates live AND flips to the
/// closed style the moment `expires_at` passes — the host page wires no timer. Shared by
/// CustomerDetailPage (header) and ConversationPage (AppBar) so there is exactly ONE implementation
/// (no copy-paste drift, no leaked ticker). [Day 76]
class WhatsappWindowChip extends StatefulWidget {
  const WhatsappWindowChip({super.key, required this.window});

  final WhatsappWindow window;

  @override
  State<WhatsappWindowChip> createState() => _WhatsappWindowChipState();
}

class _WhatsappWindowChipState extends State<WhatsappWindowChip> {
  Timer? _ticker;

  bool get _hasCountdown {
    final exp = widget.window.expiresAt;
    return exp != null && exp.isAfter(DateTime.now());
  }

  @override
  void initState() {
    super.initState();
    _startIfNeeded();
  }

  @override
  void didUpdateWidget(WhatsappWindowChip old) {
    super.didUpdateWidget(old);
    // A new window (e.g. a refresh that re-opened the 24h window) may need the countdown (re)started —
    // this is also what keeps the chip live on a host with no ticker of its own (CustomerDetailPage).
    _startIfNeeded();
  }

  void _startIfNeeded() {
    if (_hasCountdown) {
      _ticker ??= Timer.periodic(const Duration(seconds: 30), (_) {
        if (!mounted) return;
        setState(() {}); // re-render the countdown
        if (!_hasCountdown) {
          _ticker?.cancel();
          _ticker =
              null; // lapsed → stop; a later reopen restarts it via didUpdateWidget
        }
      });
    } else {
      // No future expiry (closed window) → no countdown to run; don't leak a no-op 30s timer.
      _ticker?.cancel();
      _ticker = null;
    }
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final exp = widget.window.expiresAt;
    final now = DateTime.now();
    if (exp != null && exp.isAfter(now)) {
      final rem = exp.difference(now);
      return _pill(
        'Free reply window: ${rem.inHours}h ${rem.inMinutes % 60}m',
        Icons.schedule_rounded,
        accent: AppColors.success,
        lightInk: AppColors.successInk,
        lightBorderAlpha: 0.22,
      );
    }
    return _pill(
      'Window closed — template only',
      Icons.history_toggle_off_rounded,
      accent: AppColors.tertiary,
      lightInk: AppColors.tertiaryInk,
      lightBorderAlpha: 0.24,
    );
  }

  Widget _pill(
    String label,
    IconData icon, {
    required Color accent,
    required Color lightInk,
    required double lightBorderAlpha,
  }) {
    // The AA-safe dark inks ([successInk]/[tertiaryInk]) are tuned for a LIGHT
    // tint and lose contrast on the dark-mode tint, so in dark mode lighten the
    // accent toward white for the label/icon and lift the fill — the same
    // treatment the AI-score chip and stage pills use.
    final dark = context.colors.isDark;
    final fg = dark ? Color.lerp(accent, Colors.white, 0.55)! : lightInk;
    final bg = accent.withValues(alpha: dark ? 0.20 : 0.12);
    final border = accent.withValues(alpha: dark ? 0.42 : lightBorderAlpha);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: fg),
          const SizedBox(width: 5),
          Flexible(
            child: Text(
              label,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: fg,
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The single source of truth for "is the 24h free-reply window OPEN?" — derived from
/// `expires_at` vs now (so it flips live as the window lapses), NOT the once-fetched `open`
/// flag. Drives whether the composer allows free-form text or forces the template picker. [Day 76]
bool whatsappWindowOpen(WhatsappWindow? w) {
  final exp = w?.expiresAt;
  return exp != null && exp.isAfter(DateTime.now());
}
