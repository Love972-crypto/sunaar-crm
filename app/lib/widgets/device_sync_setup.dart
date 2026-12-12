import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../core/hrms_clay.dart';
import '../core/snackbars.dart';
import '../core/theme.dart';
import '../services/call_log_bridge.dart';
import '../state/loading_controller.dart';
import 'app_action_row.dart';
import 'app_button.dart';
import 'recording_folder_picker.dart';

/// Battery % below which only large recording uploads wait. Single source of truth —
/// It is shared by the call page and setup copy; metadata never waits on this threshold.
const int deviceSyncLowBatteryThreshold = 15;

/// The device-sync setup/diagnostics block: per-permission status grid + a recording-folder picker
/// + a short Auto-start hint for OEMs that kill background apps.
///
/// Self-contained and reusable: it owns the "open Android settings" actions and resolves its own
/// [CallLogBridge] from the provider tree (overridable for tests).
///
/// Pass [status] to render immediately with an already-resolved permission status (the Call-logs
/// page does this — no loader flash). Omit it and the widget fetches its own status (Settings does
/// this). [onReload] is invoked after the user picks a recording folder so the host can re-read calls.
class DeviceSyncSetup extends StatefulWidget {
  const DeviceSyncSetup({super.key, this.status, this.service, this.onReload});

  final CallLogPermissionStatus? status;
  final CallLogBridge? service;
  final VoidCallback? onReload;

  @override
  State<DeviceSyncSetup> createState() => _DeviceSyncSetupState();
}

class _DeviceSyncSetupState extends State<DeviceSyncSetup>
    with WidgetsBindingObserver {
  CallLogPermissionStatus? _status;
  bool _loading = false;

  CallLogBridge get _service => widget.service ?? context.read<CallLogBridge>();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _status = widget.status;
    if (_status == null) _load();
  }

  @override
  void didUpdateWidget(covariant DeviceSyncSetup oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The host (Call-logs page) re-reads permission status on resume; mirror its latest snapshot.
    final incoming = widget.status;
    if (incoming != null && incoming != _status) {
      setState(() => _status = incoming);
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // Only self-fetching hosts (Settings) refresh here; when the host owns the status it pushes
    // updates via didUpdateWidget, so re-fetching would double-read the method channel.
    if (state == AppLifecycleState.resumed &&
        widget.status == null &&
        mounted) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() => _loading = true);
    CallLogPermissionStatus? status;
    try {
      status = await _service.permissionStatus();
    } catch (_) {
      // Leave _status null; build() shows a graceful "couldn't check" note.
    }
    if (!mounted) return;
    setState(() {
      _status = status;
      _loading = false;
    });
  }

  Future<void> _openOemSettings() async {
    final bool opened;
    try {
      opened = await context.runLoading(_service.openOemAutostartSettings);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open this device settings page.');
      return;
    }
    if (!mounted) return;
    if (opened) {
      AppSnack.info(
        context,
        'Turn Auto-start ON for Anvatrix, then return here.',
      );
    } else {
      // The exact OEM Auto-start screen didn't open (renamed on a newer OS, or hidden by package
      // visibility) → a calm nudge to the App Info button beside it, not an alarming warning.
      AppSnack.info(
        context,
        'Couldn’t open Auto-start here — tap App Info (the ⓘ action below) instead.',
      );
    }
  }

  // Guaranteed-resolvable App Info screen — the explicit last resort when a deep link misses.
  Future<void> _openAppInfo() async {
    try {
      await context.runLoading(_service.openAppSettings);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open App Info.');
    }
  }

  /// Battery exemption — the native side shows the one-tap "allow background use" system
  /// dialog first (23-Jul-2026), with the settings list and App Info as fallbacks.
  Future<void> _openBatterySettings() async {
    try {
      await context.runLoading(_service.openBatteryOptimizationSettings);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open this device settings page.');
    }
  }

  /// Data Saver whitelist (23-Jul-2026 audit): opens the app's "Unrestricted data usage"
  /// toggle; the native side falls back to App Info when an OEM hides that screen.
  Future<void> _openDataSaverSettings() async {
    try {
      await context.runLoading(_service.openDataSaverSettings);
      if (!mounted) return;
      AppSnack.info(
        context,
        'Turn "Unrestricted data usage" ON for Anvatrix, then return here.',
      );
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open this device settings page.');
    }
  }

  /// Unused-app auto-revoke exemption (21-Aug-2026 audit): opens the Android 11+
  /// "Pause app activity if unused" section; the native side falls back to App Info.
  Future<void> _openAutoRevokeSettings() async {
    try {
      await context.runLoading(_service.openAutoRevokeSettings);
      if (!mounted) return;
      AppSnack.info(
        context,
        'Turn "Pause app activity if unused" OFF for Anvatrix, then return here.',
      );
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open this device settings page.');
    }
  }

  Future<void> _chooseRecordingFolder(String? currentLabel) async {
    final picked = await showRecordingFolderPicker(
      context,
      _service,
      currentLabel: currentLabel,
    );
    if (!mounted || picked == null) return;
    AppSnack.success(
      context,
      picked.label,
      title: (currentLabel ?? '').trim().isEmpty
          ? 'Recording folder set — rescanning'
          : 'Recording folder changed — rescanning',
    );
    // Re-read our own status (recording roots may change) and let the host re-read its calls so
    // recordings in the new folder are matched + counted.
    await _load();
    if (mounted) widget.onReload?.call();
  }

  /// Day 108 — grant the access recordings need, in one tap. The media-read runtime dialog
  /// (READ_MEDIA_AUDIO on 13+ / READ_EXTERNAL_STORAGE on ≤12) is enough on most phones; only if the
  /// agent insists on the all-files power path — and the runtime dialog can't grant it — do we open
  /// the All-files-access settings screen. Previously NO screen ever opened this, so recordings were
  /// stuck on every Android 11+ phone.
  Future<void> _grantRecordingAccess() async {
    CallLogPermissionStatus next;
    try {
      next = await context.runLoading(_service.requestPermissions);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open the permission request.');
      return;
    }
    if (!mounted) return;
    if (!next.recordingAccessGranted) {
      // The media-audio runtime dialog didn't grant it (denied / permanently denied). The per-app
      // Permissions screen is the correct, lightweight recovery — NOT the heavyweight all-files
      // screen, which is only an optional power path and is the wrong target on 13+ where the
      // media-read permission alone enables scanning.
      final opened = await _service.openAppSettings();
      if (!mounted) return;
      AppSnack.info(
        context,
        opened
            ? 'Allow “Audio”/“Files” for Anvatrix under Permissions, then return here.'
            : 'Open Settings → Apps → Anvatrix → Permissions and allow audio/files access.',
        title: 'Allow recording access',
      );
    }
    if (!mounted) return;
    setState(() => _status = next);
    if (next.recordingAccessGranted) {
      AppSnack.success(
        context,
        'Call recordings can now be found on this phone.',
        title: 'Recording access on',
      );
    }
    widget.onReload?.call();
  }

  Widget _recordingAccessCallout(CallLogPermissionStatus status) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.24)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.mic_off_outlined,
                color: AppColors.tertiaryInk,
                size: 20,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Recordings are OFF until you allow access to this phone’s audio files. Calls still '
                  'sync, but their recordings won’t appear in the CRM until you allow it.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              key: const ValueKey('device-sync-allow-recording-access'),
              label: 'Allow recording access',
              icon: Icons.mic_none_rounded,
              keepLabelOnMobile: true,
              onPressed: _grantRecordingAccess,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = _status;
    if (status == null) {
      if (_loading) {
        return const Padding(
          padding: EdgeInsets.all(AppSpacing.lg),
          child: Center(child: CircularProgressIndicator(strokeWidth: 2)),
        );
      }
      return const SizedBox.shrink();
    }
    if (!status.supported) {
      final colors = context.colors;
      return Text(
        'Device sync setup is available only in the Android app.',
        style: TextStyle(color: colors.textSecondary, fontSize: 12.5),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Silent background-network killers (23-Jul-2026 audit) — shown ONLY when broken
        // (quiet-when-healthy) because each makes sync fail invisibly while looking fine.
        if (status.dataSaverBlocked) ...[
          _blockerBanner(
            key: const ValueKey('device-sync-data-saver-banner'),
            icon: Icons.data_saver_off_rounded,
            title: 'Data Saver is blocking sync',
            message:
                'Android is blocking background data for Anvatrix on mobile data, '
                'so calls stop syncing until you allow unrestricted data.',
            actionLabel: 'Allow unrestricted data',
            onAction: _openDataSaverSettings,
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        if (status.backgroundRestricted) ...[
          _blockerBanner(
            key: const ValueKey('device-sync-background-restricted-banner'),
            icon: Icons.battery_alert_rounded,
            title: 'Background use is restricted',
            message:
                'Battery is set to "Restricted" for Anvatrix, so Android stops '
                'background sync. In App Info, set Battery to Unrestricted.',
            actionLabel: 'Open App Info',
            onAction: _openAppInfo,
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        // 21-Aug-2026 audit: this phone's recorder folder is invisible to Android's media
        // index, so ONLY a picked folder can surface its recordings — without it they never
        // reach the CRM. Same quiet-when-healthy contract as the two banners above.
        if (status.needsRecordingFolder) ...[
          _blockerBanner(
            key: const ValueKey('device-sync-recording-folder-banner'),
            icon: Icons.folder_off_outlined,
            title: 'Recording folder needed',
            message:
                'This phone saves call recordings in a folder Android does not index, '
                'so Anvatrix cannot find them until you pick that folder.',
            actionLabel: 'Choose folder',
            onAction: () => _chooseRecordingFolder(
              (status.recordingFolderLabel ?? '').trim().isEmpty
                  ? null
                  : status.recordingFolderLabel,
            ),
          ),
          const SizedBox(height: AppSpacing.lg),
        ],
        _setupGrid(status),
        // ONE consolidated device-settings action row (owner redesign 23-Jul-2026) — the old
        // separate "Background sync" section repeated the Auto-start story a third time and
        // the call card never had a Battery button at all. Shown only while something is
        // still Recommended (quiet when healthy).
        if (status.needsBatterySettings ||
            status.needsOemAutostart ||
            status.needsAutoRevokeExemption) ...[
          const SizedBox(height: AppSpacing.md),
          // Owner ask 22-Aug-2026: one row — labelled on desktop, icon-only with tooltips on a
          // phone — never a tower of full-width text buttons.
          AppActionRow(
            items: [
              if (status.needsBatterySettings)
                AppActionItem(
                  key: const ValueKey('device-sync-battery-button'),
                  label: 'Allow background use',
                  icon: Icons.battery_charging_full_rounded,
                  onPressed: _openBatterySettings,
                ),
              if (status.needsOemAutostart)
                AppActionItem(
                  key: const ValueKey('call-logs-oem-autostart-button'),
                  label: 'Open Auto-start settings',
                  icon: Icons.settings_applications_outlined,
                  onPressed: _openOemSettings,
                ),
              if (status.needsAutoRevokeExemption)
                AppActionItem(
                  key: const ValueKey('device-sync-auto-revoke-button'),
                  label: 'Keep permissions active',
                  icon: Icons.verified_user_outlined,
                  onPressed: _openAutoRevokeSettings,
                ),
              AppActionItem(
                key: const ValueKey('device-sync-app-info-button'),
                label: 'Open App Info',
                icon: Icons.info_outline_rounded,
                variant: AppButtonVariant.tertiary,
                onPressed: _openAppInfo,
              ),
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        _recordingFolderCard(status),
      ],
    );
  }

  /// A compact, actionable "sync is silently broken" strip — error-tinted, one action.
  Widget _blockerBanner({
    required Key key,
    required IconData icon,
    required String title,
    required String message,
    required String actionLabel,
    required Future<void> Function() onAction,
  }) {
    final colors = context.colors;
    return Container(
      key: key,
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.error.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: AppColors.error.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 18, color: AppColors.error),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            message,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: actionLabel,
              icon: Icons.open_in_new_rounded,
              variant: AppButtonVariant.secondary,
              keepLabelOnMobile: true,
              onPressed: onAction,
            ),
          ),
        ],
      ),
    );
  }

  Widget _setupGrid(CallLogPermissionStatus status) {
    final batteryPct = status.batteryLevelPercent;
    final batteryBlocks =
        batteryPct != null && batteryPct < deviceSyncLowBatteryThreshold;
    final steps = [
      _SetupStepCard(
        title: 'Call-log access',
        subtitle: 'Reads recent call metadata from this Android device.',
        statusLabel: status.readCallLogGranted ? 'Allowed' : 'Required',
        complete: status.readCallLogGranted,
        icon: Icons.call_outlined,
        color: AppColors.primary,
      ),
      _SetupStepCard(
        title: 'Phone state',
        subtitle: 'Keeps sync tied to the correct device identity.',
        statusLabel: status.phoneStateGranted ? 'Allowed' : 'Required',
        complete: status.phoneStateGranted,
        icon: Icons.phone_android_rounded,
        color: AppColors.accentBlue,
      ),
      _SetupStepCard(
        title: 'Recording files',
        subtitle: _recordingAccessSubtitle(status),
        statusLabel: _recordingAccessLabel(status),
        complete: status.recordingAccessGranted,
        icon: status.recordingAccessGranted
            ? Icons.folder_copy_outlined
            : Icons.folder_off_outlined,
        color: status.recordingAccessGranted
            ? AppColors.success
            : AppColors.warning,
      ),
      _SetupStepCard(
        title: 'Battery level',
        subtitle:
            'Call metadata continues. Large audio may wait below $deviceSyncLowBatteryThreshold%.',
        statusLabel: batteryPct == null ? 'Unknown' : '$batteryPct%',
        complete: batteryPct != null,
        advisory: batteryBlocks,
        icon: Icons.battery_5_bar_rounded,
        color: AppColors.tertiary,
      ),
      // Owner redesign 23-Jul-2026: ONE badge vocabulary across every setup surface —
      // Allowed / Required (permissions) and Ready / Recommended (device settings).
      // The old 'Optional'/'Guide' wording contradicted the movement card's 'Recommended'
      // for the SAME phone setting and read as four different systems.
      _SetupStepCard(
        title: 'Battery unrestricted',
        subtitle: status.needsBatterySettings
            ? 'Keeps background sync and overnight recording uploads running.'
            : 'Background sync can run without Android pausing it.',
        statusLabel: status.needsBatterySettings ? 'Recommended' : 'Ready',
        complete: !status.needsBatterySettings,
        advisory: status.needsBatterySettings,
        icon: Icons.battery_charging_full_rounded,
        color: AppColors.success,
      ),
      _SetupStepCard(
        title: 'OEM Auto-start',
        subtitle: status.needsOemAutostart
            ? 'Lets background sync survive this phone\'s app-killer.'
            : 'Not needed on this phone.',
        statusLabel: status.needsOemAutostart ? 'Recommended' : 'Ready',
        complete: !status.needsOemAutostart,
        advisory: status.needsOemAutostart,
        icon: Icons.restart_alt_rounded,
        color: AppColors.accentPink,
      ),
      // 21-Aug-2026 audit: Android's unused-app protection revokes call/media permissions
      // after ~2-3 unopened months — the exact usage pattern call sync depends on.
      _SetupStepCard(
        title: 'Unused-app protection',
        subtitle: status.needsAutoRevokeExemption
            ? 'Stops Android from removing call permissions when the app stays unopened.'
            : 'Android will not remove permissions while the app stays unopened.',
        statusLabel: status.needsAutoRevokeExemption ? 'Recommended' : 'Ready',
        complete: !status.needsAutoRevokeExemption,
        advisory: status.needsAutoRevokeExemption,
        icon: Icons.verified_user_outlined,
        color: AppColors.accentBlue,
      ),
    ];

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth >= 960
            ? 3
            : constraints.maxWidth >= 620
            ? 2
            : 1;
        const gap = AppSpacing.md;
        final width = (constraints.maxWidth - (gap * (cols - 1))) / cols;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (final step in steps) SizedBox(width: width, child: step),
          ],
        );
      },
    );
  }

  String _recordingAccessLabel(CallLogPermissionStatus status) =>
      status.recordingAccessGranted ? 'Ready' : 'Allow';

  String _recordingAccessSubtitle(CallLogPermissionStatus status) =>
      status.recordingAccessGranted
      ? 'Recordings are found automatically and uploaded with each call.'
      : 'Allow access to this phone’s audio files so call recordings can be found.';

  /// Replaces the old verbose OEM guide + "folders to scan" list (Issue 3): the ONE thing an agent
  /// actually does is pick the folder their phone saves call recordings in — the picker (SAF) also
  /// grants the access Anvatrix needs, so no separate all-files storage permission is required. A
  /// short Auto-start hint stays for OEMs that kill background apps.
  Widget _recordingFolderCard(CallLogPermissionStatus status) {
    final colors = context.colors;
    final folderLabel = (status.recordingFolderLabel ?? '').trim();
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: colors.surfaceElevated,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Call recordings',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w800,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            status.recordingAccessGranted
                ? 'Anvatrix finds your call recordings on this phone automatically. If one still '
                      'isn’t found, pick the exact folder your phone saves recordings in.'
                : 'Allow recording access and Anvatrix finds your call recordings automatically — '
                      'no need to dig through folders. You can still pick the exact folder if needed.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
          if (folderLabel.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.md),
            Container(
              padding: const EdgeInsets.all(AppSpacing.sm),
              decoration: BoxDecoration(
                color: AppColors.success.withValues(alpha: 0.08),
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(
                  color: AppColors.success.withValues(alpha: 0.24),
                ),
              ),
              child: Row(
                children: [
                  const Icon(
                    Icons.folder_rounded,
                    size: 18,
                    color: AppColors.success,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Selected folder',
                          style: TextStyle(
                            color: colors.textTertiary,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 1),
                        Text(
                          folderLabel,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  const Icon(
                    Icons.check_circle_rounded,
                    size: 18,
                    color: AppColors.success,
                  ),
                ],
              ),
            ),
          ],
          if (!status.recordingAccessGranted) ...[
            const SizedBox(height: AppSpacing.md),
            _recordingAccessCallout(status),
          ],
          const SizedBox(height: AppSpacing.md),
          Align(
            alignment: Alignment.centerLeft,
            child: AppButton(
              label: folderLabel.isEmpty
                  ? 'Choose recording folder'
                  : 'Change folder',
              icon: folderLabel.isEmpty
                  ? Icons.create_new_folder_outlined
                  : Icons.folder_open_rounded,
              variant: AppButtonVariant.secondary,
              keepLabelOnMobile: true,
              onPressed: () => _chooseRecordingFolder(
                folderLabel.isEmpty ? null : folderLabel,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _SetupStepCard extends StatelessWidget {
  const _SetupStepCard({
    required this.title,
    required this.subtitle,
    required this.statusLabel,
    required this.complete,
    required this.icon,
    required this.color,
    this.advisory = false,
  });

  final String title;
  final String subtitle;
  final String statusLabel;
  final bool complete;
  final IconData icon;
  final Color color;
  final bool advisory;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final clayEnabled = context.isHrmsClay;
    final clay = context.hrmsClay;
    final cardSurface = colors.surfaceElevated;
    final statusColor = advisory
        ? AppColors.primary
        : complete
        ? AppColors.success
        : AppColors.warning;
    final statusSurface = clayEnabled
        ? Color.alphaBlend(statusColor.withValues(alpha: 0.11), cardSurface)
        : statusColor.withValues(alpha: 0.11);
    final statusInk = advisory
        ? clayEnabled
              ? clay.semanticInk(AppColors.primary, background: statusSurface)
              : AppColors.primary
        : complete
        ? AppColors.successInk
        : AppColors.tertiaryInk;
    final iconSurface = clayEnabled
        ? Color.alphaBlend(color.withValues(alpha: 0.10), cardSurface)
        : color.withValues(alpha: 0.10);
    final iconInk = clayEnabled
        ? clay.semanticInk(color, background: iconSurface)
        : color;
    return Container(
      constraints: const BoxConstraints(minHeight: 132),
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: cardSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(
          color: complete
              ? (advisory
                    ? AppColors.primary.withValues(alpha: 0.22)
                    : colors.softBorder)
              : advisory
              ? AppColors.primary.withValues(alpha: 0.22)
              : AppColors.warning.withValues(alpha: 0.30),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: iconSurface,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                ),
                child: Icon(icon, color: iconInk, size: 18),
              ),
              const Spacer(),
              Container(
                // Wide enough for the longest status label ("Recording access needed") at the base
                // text scale; the inner Text still wraps to 2 lines + ellipsis so a larger system
                // font degrades gracefully instead of clipping mid-word.
                constraints: const BoxConstraints(maxWidth: 180),
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.sm,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: statusSurface,
                  borderRadius: BorderRadius.circular(AppRadius.pill),
                  border: Border.all(
                    color: statusColor.withValues(alpha: 0.24),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      complete
                          ? (advisory
                                ? Icons.info_outline_rounded
                                : Icons.check_circle_rounded)
                          : Icons.info_outline_rounded,
                      size: 14,
                      color: statusInk,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        statusLabel,
                        maxLines: 2,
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
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.3,
            ),
          ),
        ],
      ),
    );
  }
}
