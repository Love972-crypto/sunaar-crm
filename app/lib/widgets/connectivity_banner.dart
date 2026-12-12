import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/theme.dart';
import '../state/connectivity_controller.dart';

/// D192 — a slim status strip shown at the top of the app body when the device is
/// OFFLINE or when queued writes are waiting to sync. Zero footprint (shrinks away)
/// when online with an empty queue. Reads a NULLABLE controller so it's inert on
/// surfaces/tests that don't provide one.
class ConnectivityBanner extends StatelessWidget {
  const ConnectivityBanner({super.key});

  @override
  Widget build(BuildContext context) {
    final ctrl = context.watch<ConnectivityController?>();
    if (ctrl == null) return const SizedBox.shrink();
    final offline = !ctrl.online;
    final pending = ctrl.pendingCount;
    if (!offline && pending == 0) return const SizedBox.shrink();

    final colors = context.colors;
    // Offline = warning (amber); online-but-syncing = info (brand).
    final Color tint = offline ? AppColors.warning : AppColors.primary;
    final Color ink = offline ? AppColors.tertiaryInk : AppColors.primary;
    final IconData icon = offline
        ? Icons.cloud_off_rounded
        : Icons.sync_rounded;
    final String msg = offline
        ? (pending > 0
              ? 'Offline — $pending change${pending == 1 ? '' : 's'} saved, will sync when you reconnect'
              : 'You\'re offline — changes are saved and sync automatically')
        : 'Syncing $pending change${pending == 1 ? '' : 's'}…';

    return Semantics(
      liveRegion: true,
      label: msg,
      child: Material(
        color: tint.withValues(alpha: colors.isDark ? 0.22 : 0.14),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.lg,
            vertical: AppSpacing.sm,
          ),
          child: Row(
            children: [
              Icon(icon, size: 16, color: ink),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  msg,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ink,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              // "Retry now" only when online with a stuck queue (offline retry is pointless).
              if (!offline && pending > 0)
                TextButton(
                  onPressed: ctrl.drain,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: AppSpacing.sm,
                    ),
                  ),
                  child: Text(
                    'Retry',
                    style: TextStyle(color: ink, fontWeight: FontWeight.w700),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
