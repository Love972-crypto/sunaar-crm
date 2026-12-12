import 'package:flutter/material.dart';

import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/call_log_bridge.dart';
import '../services/movement_tracker.dart';
import 'app_action_row.dart';
import 'app_button.dart';
import 'app_confirm.dart';
import 'brand_loading_view.dart';

/// Android readiness for active-trip movement collection.
///
/// A "Grant location & notifications" action requests the movement permissions
/// here too (not only at movement start), but ALWAYS behind the Play-required
/// prominent-disclosure confirm — [MovementTracker.locationDisclosureMessage] —
/// before the OS prompt. Otherwise it explains current state and opens the
/// relevant Android settings pages.
class MovementPhoneReadiness extends StatefulWidget {
  const MovementPhoneReadiness({
    super.key,
    this.status,
    this.service,
    this.oemAutostartRequired,
  });

  final MovementTrackingPreflightResult? status;
  final CallLogBridge? service;
  final bool? oemAutostartRequired;

  @override
  State<MovementPhoneReadiness> createState() => _MovementPhoneReadinessState();
}

class _MovementPhoneReadinessState extends State<MovementPhoneReadiness>
    with WidgetsBindingObserver {
  MovementTrackingPreflightResult? _status;
  bool? _oemAutostartRequired;
  bool _loading = false;
  bool _openingSettings = false;
  bool _granting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _status = widget.status;
    _oemAutostartRequired = widget.oemAutostartRequired;
    if (_status == null) _load();
  }

  @override
  void didUpdateWidget(covariant MovementPhoneReadiness oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.status != null && widget.status != oldWidget.status) {
      _status = widget.status;
    }
    if (widget.oemAutostartRequired != null &&
        widget.oemAutostartRequired != oldWidget.oemAutostartRequired) {
      _oemAutostartRequired = widget.oemAutostartRequired;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.status == null) _load();
  }

  Future<void> _load() async {
    if (_loading) return;
    setState(() => _loading = true);
    final readiness = await MovementTracker.preflight();
    bool? oemRequired = widget.oemAutostartRequired;
    final service = widget.service;
    if (oemRequired == null && service != null) {
      try {
        oemRequired = (await service.permissionStatus()).needsOemAutostart;
      } catch (_) {
        // OEM readiness remains Unknown; movement permission state is still
        // independently useful and must stay visible.
      }
    }
    if (!mounted) return;
    setState(() {
      _status = readiness;
      _oemAutostartRequired = oemRequired;
      _loading = false;
    });
  }

  /// Requests the movement permissions — but ONLY after the Play-required prominent disclosure is
  /// shown and accepted (single-sourced with the movement-start flow). Background "Allow all the
  /// time" cannot be prompted directly on Android 11+, so a partial grant points the user at App
  /// Info; the trip's tap-to-resume recovery still covers that honestly.
  Future<void> _grantAccess() async {
    if (_granting) return;
    final disclosure = await showAppConfirm(
      context,
      title: MovementTracker.locationDisclosureTitle,
      message: MovementTracker.locationDisclosureMessage,
      confirmLabel: 'Continue to Android',
    );
    if (!disclosure.confirmed || !mounted) return;
    setState(() => _granting = true);
    MovementTrackingPreflightResult next;
    try {
      next = await MovementTracker.requestPermissions(
        prominentDisclosureAccepted: true,
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _granting = false);
      AppSnack.error(
        context,
        'Could not open the location permission request.',
      );
      return;
    }
    if (!mounted) return;
    setState(() {
      _status = next;
      _granting = false;
    });
    if (next.preciseLocationGranted && next.backgroundLocationGranted) {
      AppSnack.success(
        context,
        'Location access is ready for movement tracking.',
      );
    } else if (next.preciseLocationGranted) {
      AppSnack.warning(
        context,
        next.message ??
            'Precise location is on. For recovery after reboot, choose “Allow all the time” under App Info → Permissions → Location.',
      );
    } else {
      AppSnack.info(
        context,
        next.message ??
            'Allow precise location for Anvatrix under App Info → Permissions to enable movement tracking.',
      );
    }
  }

  Future<void> _open(
    Future<bool> Function(CallLogBridge service) action, {
    required String openedMessage,
  }) async {
    if (_openingSettings) return;
    final service = widget.service;
    if (service == null) {
      AppSnack.warning(
        context,
        'Open Android Settings → Apps → Anvatrix to review this phone setting.',
      );
      return;
    }
    setState(() => _openingSettings = true);
    try {
      final opened = await action(service);
      if (!mounted) return;
      if (opened) {
        AppSnack.info(context, openedMessage, title: 'Android settings opened');
      } else {
        AppSnack.warning(
          context,
          'This phone did not expose that shortcut. Open App Info for Anvatrix and review it manually.',
          title: 'Open it manually',
        );
      }
    } catch (_) {
      if (mounted) {
        AppSnack.error(context, 'Could not open this Android settings page.');
      }
    } finally {
      if (mounted) setState(() => _openingSettings = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    return HrmsClaySurface(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: AppColors.primary.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: const Icon(
                  Icons.location_searching_rounded,
                  color: AppColors.primary,
                  size: 20,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Movement phone readiness',
                      style: TextStyle(
                        color: context.colors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      'Grant location and notifications here, or when you start an approved movement.',
                      style: TextStyle(
                        color: context.colors.textSecondary,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          if (_loading && status == null)
            const SizedBox(
              height: 104,
              child: BrandLoadingView(
                size: 38,
                message: 'Checking phone readiness',
              ),
            )
          else if (status == null || !status.isSupported)
            Text(
              status?.message ??
                  'Movement phone readiness is available in the Android app.',
              style: TextStyle(
                color: context.colors.textSecondary,
                fontSize: 12.5,
              ),
            )
          else ...[
            _readinessGrid(status),
            if (!status.preciseLocationGranted ||
                !status.notificationGranted) ...[
              const SizedBox(height: AppSpacing.lg),
              AppButton(
                key: const ValueKey('movement-grant-location'),
                label: 'Grant location & notifications',
                icon: Icons.my_location_rounded,
                keepLabelOnMobile: true,
                fullWidth: true,
                loading: _granting,
                onPressed: _grantAccess,
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
            // Owner ask 22-Aug-2026: one action row (icon-only on a phone), never stacked.
            AppActionRow(
              items: [
                AppActionItem(
                  key: const ValueKey('movement-open-app-settings'),
                  label: 'Open App settings',
                  icon: Icons.app_settings_alt_outlined,
                  loading: _openingSettings,
                  onPressed: () => _open(
                    (service) => service.openAppSettings(),
                    openedMessage:
                        'Review Location and Notifications for Anvatrix, then return here.',
                  ),
                ),
                AppActionItem(
                  key: const ValueKey('movement-open-battery-settings'),
                  label: 'Open Battery settings',
                  icon: Icons.battery_saver_outlined,
                  loading: _openingSettings,
                  onPressed: () => _open(
                    (service) => service.openBatteryOptimizationSettings(),
                    openedMessage:
                        'Set Anvatrix battery usage to Unrestricted, then return here.',
                  ),
                ),
                AppActionItem(
                  key: const ValueKey('movement-open-autostart-settings'),
                  label: 'Open Auto-start',
                  icon: Icons.restart_alt_rounded,
                  variant: AppButtonVariant.tertiary,
                  loading: _openingSettings,
                  onPressed: () => _open(
                    (service) => service.openOemAutostartSettings(),
                    openedMessage:
                        'Allow Auto-start for Anvatrix if this phone offers it, then return here.',
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _readinessGrid(MovementTrackingPreflightResult status) {
    final batteryReady =
        status.batteryOptimizationIgnored && !status.backgroundRestricted;
    final oemRequired = _oemAutostartRequired;
    final steps = <_MovementReadinessStep>[
      _MovementReadinessStep(
        title: 'Precise location',
        detail: 'Required while an approved movement is active.',
        label: status.preciseLocationGranted ? 'Allowed' : 'Required',
        ready: status.preciseLocationGranted,
        icon: Icons.my_location_rounded,
      ),
      _MovementReadinessStep(
        title: 'Background location',
        detail:
            'Enables automatic recovery after screen lock, app close, and reboot.',
        // Unified badge vocabulary (owner redesign 23-Jul-2026): Allowed/Required for
        // permissions, Ready/Recommended for device settings — 'Set during trip' was a
        // fifth vocabulary for the same idea (the subtitle already explains the timing).
        label: status.backgroundLocationGranted ? 'Allowed' : 'Recommended',
        ready: status.backgroundLocationGranted,
        advisory: !status.backgroundLocationGranted,
        icon: Icons.location_history_rounded,
      ),
      _MovementReadinessStep(
        title: 'Notifications',
        detail: 'Keeps the required active-trip indicator visible.',
        label: status.notificationGranted ? 'Allowed' : 'Required',
        ready: status.notificationGranted,
        icon: Icons.notifications_active_outlined,
      ),
      _MovementReadinessStep(
        title: 'GPS provider',
        detail: status.provider?.trim().isNotEmpty == true
            ? 'Current provider: ${status.provider!.trim()}.'
            : 'Location services must remain on during the trip.',
        label: status.providerEnabled ? 'On' : 'Off',
        ready: status.providerEnabled,
        icon: Icons.gps_fixed_rounded,
      ),
      _MovementReadinessStep(
        title: 'Battery unrestricted',
        detail:
            'Recommended so screen-off fixes and queued uploads are not delayed.',
        label: batteryReady ? 'Ready' : 'Recommended',
        ready: batteryReady,
        advisory: !batteryReady,
        icon: Icons.battery_charging_full_rounded,
      ),
      _MovementReadinessStep(
        title: 'OEM Auto-start',
        detail:
            'Recommended on phones that restrict automatic recovery after reboot.',
        label: oemRequired == null
            ? 'Check phone'
            : oemRequired
            ? 'Recommended'
            : 'Ready',
        ready: oemRequired == false,
        advisory: oemRequired != false,
        icon: Icons.restart_alt_rounded,
      ),
    ];
    return LayoutBuilder(
      builder: (context, constraints) {
        final columns = constraints.maxWidth >= 620 ? 2 : 1;
        const gap = AppSpacing.md;
        final width = (constraints.maxWidth - gap * (columns - 1)) / columns;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final step in steps)
              SizedBox(
                width: width,
                child: _MovementReadinessTile(step: step),
              ),
          ],
        );
      },
    );
  }
}

class _MovementReadinessStep {
  const _MovementReadinessStep({
    required this.title,
    required this.detail,
    required this.label,
    required this.ready,
    required this.icon,
    this.advisory = false,
  });

  final String title;
  final String detail;
  final String label;
  final bool ready;
  final bool advisory;
  final IconData icon;
}

class _MovementReadinessTile extends StatelessWidget {
  const _MovementReadinessTile({required this.step});

  final _MovementReadinessStep step;

  @override
  Widget build(BuildContext context) {
    final statusColor = step.ready
        ? AppColors.success
        : step.advisory
        ? AppColors.primary
        : AppColors.warning;
    final statusInk = step.ready
        ? AppColors.successInk
        : step.advisory
        ? AppColors.primary
        : AppColors.tertiaryInk;
    return Container(
      constraints: const BoxConstraints(minHeight: 116),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: context.colors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: statusColor.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(step.icon, size: 19, color: statusInk),
              const Spacer(),
              Container(
                constraints: const BoxConstraints(maxWidth: 144),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                ),
                child: Text(
                  step.label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: statusInk,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            step.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            step.detail,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.colors.textSecondary,
              fontSize: 12,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}
