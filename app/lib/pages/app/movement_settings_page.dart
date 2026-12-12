import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/hrms_clay.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/movement_request.dart';
import '../../services/movement_api.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/movement_ui.dart';
import 'app_shell.dart';

/// The page header that carries the shared workforce body inset
/// (`context.workforceHeaderPadding`) for Tenant policy › Tracking settings,
/// frames `515:3312` desktop / `515:3542` DARK. Keyed so the banded gutter is
/// measurable from a test rather than inferred from a screenshot.
const Key movementSettingsHeaderKey = ValueKey<String>(
  'movement-settings-header',
);

/// Everything under that header — the workspace nav, the workflow strip, the
/// activation notice, the two setting sections and the completion policy — at
/// `context.workforceBodyPadding`. Keyed separately so a body that kept the old
/// inherited inset cannot hide behind a correct header.
const Key movementSettingsBodyKey = ValueKey<String>('movement-settings-body');

/// The scroll view hosting both. It spends NO vertical inset of its own: the
/// header owns the body's top pad and the body owns the bottom pad, so the
/// keyed pair above is the page's whole vertical story. Keyed so a re-added
/// outer inset cannot silently double the top.
const Key movementSettingsScrollKey = ValueKey<String>(
  'movement-settings-scroll',
);

/// The sticky save bar under that scroll view. It is page-level chrome, so it
/// shares the body's banded side gutter — otherwise the Save button's right
/// edge would part company with the cards above it on two of the three bands.
const Key movementSettingsSaveBarKey = ValueKey<String>(
  'movement-settings-save-bar',
);

/// Tenant-wide Live Tracking policy. Field labels explain the operational
/// effect and units, while validation mirrors the server's accepted ranges.
class MovementSettingsPage extends StatefulWidget {
  const MovementSettingsPage({super.key});

  @override
  State<MovementSettingsPage> createState() => _MovementSettingsPageState();
}

class _MovementSettingsPageState extends State<MovementSettingsPage> {
  bool _loading = true;
  bool _saving = false;
  String? _error;
  bool _didInit = false;
  bool _requireApproval = false;
  bool _validationAttempted = false;
  MovementSettings? _loaded;

  final _interval = TextEditingController();
  final _stop = TextEditingController();
  final _longHalt = TextEditingController();
  final _offline = TextEditingController();
  final _retention = TextEditingController();
  final _batch = TextEditingController();
  final Set<TextEditingController> _touched = {};

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _fetch();
  }

  @override
  void dispose() {
    for (final controller in [
      _interval,
      _stop,
      _longHalt,
      _offline,
      _retention,
      _batch,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final settings = await context.read<MovementApi>().getSettings();
      if (!mounted) return;
      _applySettings(settings);
      setState(() {
        _loaded = settings;
        _requireApproval = settings.requireCompletionApproval;
        _validationAttempted = false;
        _touched.clear();
        _loading = false;
      });
    } on DioException catch (error) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = error.response?.statusCode == 403
            ? 'Only an admin can view Live Tracking settings.'
            : 'Could not load Live Tracking settings. Please try again.';
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load Live Tracking settings. Please try again.';
      });
    }
  }

  void _applySettings(MovementSettings settings) {
    _interval.text = '${settings.trackingIntervalS}';
    _stop.text = '${settings.stopThresholdM}';
    _longHalt.text = '${settings.longHaltMinutes}';
    _offline.text = '${settings.offlineAlertMinutes}';
    _retention.text = '${settings.pointRetentionDays}';
    _batch.text = '${settings.batchMaxPoints}';
  }

  ({int? value, String? error}) _parse(
    TextEditingController controller,
    int min,
    int max,
  ) {
    final raw = controller.text.trim();
    if (raw.isEmpty) {
      return (value: null, error: 'This field is required.');
    }
    final value = int.tryParse(raw);
    if (value == null) {
      return (value: null, error: 'Enter a whole number.');
    }
    if (value < min || value > max) {
      return (value: null, error: 'Enter a value from $min to $max.');
    }
    return (value: value, error: null);
  }

  String? _visibleError(TextEditingController controller, int min, int max) {
    if (!_validationAttempted && !_touched.contains(controller)) return null;
    return _parse(controller, min, max).error;
  }

  void _markTouched(TextEditingController controller) {
    setState(() => _touched.add(controller));
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _validationAttempted = true);

    final fields = {
      'tracking_interval_s': _parse(_interval, 5, 600),
      'stop_threshold_m': _parse(_stop, 1, 1000),
      'long_halt_minutes': _parse(_longHalt, 1, 240),
      'offline_alert_minutes': _parse(_offline, 1, 240),
      'point_retention_days': _parse(_retention, 7, 3650),
      'batch_max_points': _parse(_batch, 1, 100),
    };
    if (fields.values.any((result) => result.error != null)) {
      AppSnack.error(context, 'Fix the highlighted values before saving.');
      return;
    }

    final snapshot = _loaded;
    final current = <String, Object?>{
      'tracking_interval_s': fields['tracking_interval_s']!.value,
      'stop_threshold_m': fields['stop_threshold_m']!.value,
      'long_halt_minutes': fields['long_halt_minutes']!.value,
      'offline_alert_minutes': fields['offline_alert_minutes']!.value,
      'point_retention_days': fields['point_retention_days']!.value,
      'batch_max_points': fields['batch_max_points']!.value,
      'require_completion_approval': _requireApproval,
    };
    final original = <String, Object?>{
      'tracking_interval_s': snapshot?.trackingIntervalS,
      'stop_threshold_m': snapshot?.stopThresholdM,
      'long_halt_minutes': snapshot?.longHaltMinutes,
      'offline_alert_minutes': snapshot?.offlineAlertMinutes,
      'point_retention_days': snapshot?.pointRetentionDays,
      'batch_max_points': snapshot?.batchMaxPoints,
      'require_completion_approval': snapshot?.requireCompletionApproval,
    };
    final changes = <String, dynamic>{
      for (final entry in current.entries)
        if (snapshot == null || entry.value != original[entry.key])
          entry.key: entry.value,
    };
    if (changes.isEmpty) {
      AppSnack.info(context, 'No changes to save.');
      return;
    }

    setState(() => _saving = true);
    try {
      final updated = await context.read<MovementApi>().patchSettings(changes);
      if (!mounted) return;
      _applySettings(updated);
      setState(() {
        _loaded = updated;
        _requireApproval = updated.requireCompletionApproval;
        _validationAttempted = false;
        _touched.clear();
      });
      AppSnack.success(context, 'Live Tracking settings saved.');
    } on DioException catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not save settings. Please try again.');
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not save settings. Please try again.');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppShell(
      activeNav: 'movement-settings',
      child: Builder(builder: _body),
    );
  }

  /// The page-level gutter is the shared workforce body contract.
  ///
  /// It used to be inherited: the page passed no `horizontalPadding`, so
  /// `AttendanceContent` fell back to its own two-way default, which turns over
  /// at `Responsive.tablet` = 900. The contract's edges are 600 and 1024, so the
  /// two schemes disagree exactly between them — a 700px window took a phone's
  /// inset and a 1000px window a desktop's, where the frames ask for the same
  /// 28 on both. The header owns the body's top pad and the gap below it;
  /// everything under it starts at 0 and spends the bottom pad, so the scroll
  /// view itself adds no vertical inset at all.
  ///
  /// `515:3312` and `515:3542` are a desktop frame and its dark twin; this
  /// screen has no tablet or mobile frame. The mobile row (16 across, 16 down,
  /// gap 12) is therefore the house convention rather than frame-backed — the
  /// route really does render on a phone inside the nav shell, and every other
  /// adopted screen uses 16 there.
  Widget _body(BuildContext context) {
    return Column(
      children: [
        Expanded(
          child: ListView(
            key: movementSettingsScrollKey,
            padding: EdgeInsets.zero,
            children: [
              AttendanceContent(
                maxWidth: double.infinity,
                // The gutter is named by the contract below, not inherited from
                // this widget's own nav-switch default.
                horizontalPadding: 0,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      key: movementSettingsHeaderKey,
                      padding: context.workforceHeaderPadding,
                      child: const MovementPageHeader(
                        title: 'Tracking settings',
                        icon: Icons.tune_rounded,
                      ),
                    ),
                    Padding(
                      key: movementSettingsBodyKey,
                      padding: context.workforceBodyPadding,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          const MovementWorkspaceNav(
                            active: 'movement-settings',
                          ),
                          const SizedBox(height: AppSpacing.md),
                          const MovementWorkflowStrip(currentStep: 2),
                          const SizedBox(height: AppSpacing.lg),
                          if (_loading)
                            const SizedBox(
                              height: 280,
                              child: BrandLoadingView(),
                            )
                          else if (_error != null)
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                vertical: AppSpacing.xl,
                              ),
                              child: AppErrorState(
                                message: _error!,
                                onRetry: _fetch,
                              ),
                            )
                          else ...[
                            _settingsActivationNotice(),
                            const SizedBox(height: AppSpacing.md),
                            _settingsGrid(context),
                            const SizedBox(height: AppSpacing.md),
                            _completionPolicy(),
                          ],
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        if (!_loading && _error == null) _saveBar(context),
      ],
    );
  }

  Widget _settingsActivationNotice() {
    final colors = context.colors;
    return MovementClayCard(
      accent: AppColors.accentBlue,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.info_outline_rounded,
            color: AppColors.accentBlue,
            size: 20,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              'GPS cadence and upload batch changes apply when a new trip starts. A trip already in progress keeps the values captured at its start, including after reconnect.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _settingsGrid(BuildContext context) {
    final collection = _settingsSection(
      context,
      title: 'Location collection',
      icon: Icons.location_searching_rounded,
      children: [
        _numberField(
          label: 'GPS recording interval',
          controller: _interval,
          helper:
              'Expected phone-fix cadence while tracking. 5 seconds gives the most responsive map; higher values use less battery.',
          unit: 'seconds',
          min: 5,
          max: 600,
          icon: Icons.timer_outlined,
        ),
        _numberField(
          label: 'Stationary distance threshold',
          controller: _stop,
          helper:
              'Movement below this distance is treated as the employee staying in one place.',
          unit: 'metres',
          min: 1,
          max: 1000,
          icon: Icons.social_distance_rounded,
        ),
        _numberField(
          label: 'Upload batch limit',
          controller: _batch,
          helper: 'Maximum queued GPS points sent in one upload.',
          unit: 'points',
          min: 1,
          max: 100,
          icon: Icons.cloud_upload_outlined,
          last: true,
        ),
      ],
    );

    final monitoring = _settingsSection(
      context,
      title: 'Monitoring and records',
      icon: Icons.monitor_heart_outlined,
      children: [
        _numberField(
          label: 'Long stop label after',
          controller: _longHalt,
          helper:
              'Marks a stationary period as a long stop in the trip activity timeline.',
          unit: 'minutes',
          min: 1,
          max: 240,
          icon: Icons.pause_circle_outline_rounded,
        ),
        _numberField(
          label: 'No-location alert after',
          controller: _offline,
          helper:
              'Flag an active trip when the server receives no new GPS point for this long.',
          unit: 'minutes',
          min: 1,
          max: 240,
          icon: Icons.gps_off_rounded,
        ),
        _numberField(
          label: 'Raw GPS trail retention',
          controller: _retention,
          helper: 'Raw location points are deleted after this many days.',
          unit: 'days',
          min: 7,
          max: 3650,
          icon: Icons.delete_sweep_outlined,
          last: true,
        ),
      ],
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 900) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              collection,
              const SizedBox(height: AppSpacing.md),
              monitoring,
            ],
          );
        }
        return IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: collection),
              const SizedBox(width: AppSpacing.md),
              Expanded(child: monitoring),
            ],
          ),
        );
      },
    );
  }

  Widget _settingsSection(
    BuildContext context, {
    required String title,
    required IconData icon,
    required List<Widget> children,
  }) {
    final colors = context.colors;
    final sectionInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.porcelain,
          )
        : AppColors.primary;
    return MovementClayCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(icon, color: sectionInk, size: 20),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.lg),
          ...children,
        ],
      ),
    );
  }

  Widget _numberField({
    required String label,
    required TextEditingController controller,
    required String helper,
    required String unit,
    required int min,
    required int max,
    required IconData icon,
    bool last = false,
  }) {
    final colors = context.colors;
    final fieldError = _visibleError(controller, min, max);
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '$label *',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 12.5,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            helper,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          AppTextField(
            controller: controller,
            label: 'Enter value in $unit',
            helper: 'Allowed range: $min-$max $unit.',
            icon: icon,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.next,
            inputFormatters: [FilteringTextInputFormatter.digitsOnly],
            onChanged: (_) => _markTouched(controller),
          ),
          if (fieldError != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Semantics(
              liveRegion: true,
              child: Text(
                fieldError,
                style: const TextStyle(
                  color: AppColors.error,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _completionPolicy() {
    final colors = context.colors;
    return MovementClayCard(
      accent: AppColors.accentBlue,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Trip completion review',
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w800,
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          AttendanceSwitchRow(
            value: _requireApproval,
            title: 'Manager review required',
            subtitle:
                'The employee can always end GPS sharing immediately. When enabled, the completed trip stays marked Awaiting review until a manager reviews it; when disabled, review is optional.',
            onChanged: (value) => setState(() => _requireApproval = value),
          ),
        ],
      ),
    );
  }

  Widget _saveBar(BuildContext context) {
    final colors = context.colors;
    return Container(
      decoration: context.isHrmsClay
          ? movementClayDecoration(context, radius: 0)
          : BoxDecoration(
              color: colors.surface,
              border: Border(top: BorderSide(color: colors.softBorder)),
            ),
      child: SafeArea(
        top: false,
        child: AttendanceContent(
          maxWidth: double.infinity,
          // Page-level chrome, so the side gutter is the body's banded one; the
          // bar's own vertical rhythm is unchanged.
          horizontalPadding: 0,
          child: Padding(
            key: movementSettingsSaveBarKey,
            padding: EdgeInsets.fromLTRB(
              context.workforceGutterX,
              AppSpacing.md,
              context.workforceGutterX,
              AppSpacing.md,
            ),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final compact = constraints.maxWidth < 600;
                return Align(
                  alignment: Alignment.centerRight,
                  child: SizedBox(
                    width: compact ? double.infinity : 240,
                    child: AppButton(
                      label: 'Save settings',
                      icon: Icons.save_rounded,
                      fullWidth: true,
                      keepLabelOnMobile: true,
                      loading: _saving,
                      onPressed: _saving ? null : _save,
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
