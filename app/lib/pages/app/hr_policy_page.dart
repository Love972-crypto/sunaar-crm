import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../services/config_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/attendance_ui.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/settings_list.dart';
import 'app_shell.dart';

/// The page header block that carries the page-level body gutter
/// (`context.workforceHeaderPadding`). Tests read the inset through this key.
const Key hrPolicyHeaderKey = ValueKey<String>('hr-policy-header');

/// Everything under that header — the Corrections and Overtime settings
/// sections — at the SAME gutter (`context.workforceBodyPadding`). The header
/// already spent the body's top pad and the section gap below itself, so this
/// block opens flush and spends only the bottom pad.
const Key hrPolicyBodyKey = ValueKey<String>('hr-policy-body');

/// HR Policy owns the true tenant-level HRMS policy keys.
///
/// Late-fine, leave-type, statutory, and wage-basis setup already live in
/// their own nav destinations, so this page keeps only Corrections and
/// Overtime. PATCH sends only changed keys and every numeric control is
/// range-validated before save.
///
/// Page gutter: the shared W4/W5 body contract (`D-401`) —
/// [ResponsiveContext.workforceHeaderPadding] on the header block and
/// [ResponsiveContext.workforceBodyPadding] on everything under it. Figma
/// Tenant policy › HR policy Desktop `99:976` / DARK `103:3047`, Tablet
/// `101:2716`, Mobile `102:2733` / DARK `103:3857`: 28 across and 24 down at
/// gap 16 on tablet+desktop, 16/16 at gap 12 on mobile. Banded by `anvBandFor`
/// (edges 600 and 1024), NOT by `Responsive` (edge 900). The page used to
/// inherit [AttendanceContent]'s app-wide compact-vs-wide default, so a 700px
/// window took a phone's 16 and a 1000px window a desktop's 24 — both wrong
/// against a contract that asks for 28 at each. (The old expression is
/// deliberately not quoted here: a source-text guard grepping for a forbidden
/// token matches the comment explaining its absence just as happily as real
/// code.) [AttendanceContent] keeps the centred max-width cap; its horizontal
/// inset is handed over so the two keyed blocks own the single banded gutter.
class HrPolicyPage extends StatefulWidget {
  const HrPolicyPage({super.key});

  @override
  State<HrPolicyPage> createState() => _HrPolicyPageState();
}

const double _hrPolicyMaxWidth = kAttendanceMaxWidth;

class _HrPolicyPageState extends State<HrPolicyPage> {
  HrPolicy? _policy;
  bool _loading = true;
  bool _prefilled = false;
  String? _error;
  bool _savingCorrections = false;
  bool _savingOvertime = false;

  bool _correctionsEnabled = true;
  final _maxPerMonth = TextEditingController();
  final _windowDays = TextEditingController();
  bool _autoApproveEnabled = false;
  final _autoApproveMin = TextEditingController();
  final _correctionsKey = GlobalKey<FormState>();

  bool _overtimeEnabled = false;
  final _otThresholdMin = TextEditingController();
  bool _otPreApproval = false;
  bool _otCapEnabled = false;
  final _otCapHours = TextEditingController();
  final _overtimeKey = GlobalKey<FormState>();

  bool _didInit = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _fetch();
  }

  @override
  void dispose() {
    _maxPerMonth.dispose();
    _windowDays.dispose();
    _autoApproveMin.dispose();
    _otThresholdMin.dispose();
    _otCapHours.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final p = await context.read<ConfigApi>().getHrPolicy();
      if (!mounted) return;
      setState(() {
        _applySnapshot(p);
        _loading = false;
        _prefilled = true;
      });
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _loadErr(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load HR policy. Please try again.';
      });
    }
  }

  void _applySnapshot(HrPolicy p) {
    _policy = p;
    _correctionsEnabled = p.correctionsEnabled;
    _maxPerMonth.text = p.correctionMaxPerMonth.toString();
    _windowDays.text = p.correctionWindowDays.toString();
    _autoApproveEnabled = p.correctionAutoApproveMaxMin != null;
    _autoApproveMin.text = (p.correctionAutoApproveMaxMin ?? '').toString();
    _overtimeEnabled = p.overtimeEnabled;
    _otThresholdMin.text = (p.overtimeThresholdMin ?? '').toString();
    _otPreApproval = p.overtimePreApproval;
    _otCapEnabled = p.overtimeMonthlyCapHours != null;
    _otCapHours.text = (p.overtimeMonthlyCapHours ?? '').toString();
  }

  String _loadErr(DioException e) {
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load HR policy. Please try again.';
  }

  String _saveErr(DioException e) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    if (code == 'invalid_body') {
      return 'Please check the values; something looks invalid.';
    }
    if (code == 'forbidden') {
      return 'You don\'t have permission to change this.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save HR policy.';
  }

  Future<void> _saveCorrections() async {
    if (_savingCorrections || !_prefilled) return;
    if (!(_correctionsKey.currentState?.validate() ?? false)) return;
    final snap = _policy;
    if (snap == null) return;

    final cap = int.tryParse(_maxPerMonth.text.trim());
    final window = int.tryParse(_windowDays.text.trim());
    final autoMin = _autoApproveEnabled
        ? int.tryParse(_autoApproveMin.text.trim())
        : null;

    setState(() => _savingCorrections = true);
    try {
      final updated = await context.runLoading(
        () => context.read<ConfigApi>().updateHrPolicy(
          correctionsEnabled: snap.correctionsEnabled != _correctionsEnabled
              ? _correctionsEnabled
              : null,
          correctionMaxPerMonth:
              cap != null && cap != snap.correctionMaxPerMonth ? cap : null,
          correctionWindowDays:
              window != null && window != snap.correctionWindowDays
              ? window
              : null,
          clearAutoApprove:
              !_autoApproveEnabled && snap.correctionAutoApproveMaxMin != null,
          correctionAutoApproveMaxMin:
              _autoApproveEnabled && autoMin != snap.correctionAutoApproveMaxMin
              ? autoMin
              : null,
        ),
      );
      if (!mounted) return;
      setState(() {
        _applySnapshot(updated);
        _savingCorrections = false;
      });
      AppSnack.success(context, 'Correction policy saved.', title: 'Saved');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingCorrections = false);
      AppSnack.error(context, _saveErr(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingCorrections = false);
      AppSnack.error(context, 'Could not save the correction policy.');
    }
  }

  Future<void> _saveOvertime() async {
    if (_savingOvertime || !_prefilled) return;
    if (!(_overtimeKey.currentState?.validate() ?? false)) return;
    final snap = _policy;
    if (snap == null) return;

    final threshold = int.tryParse(_otThresholdMin.text.trim());
    final cap = _otCapEnabled ? int.tryParse(_otCapHours.text.trim()) : null;
    final thresholdSet = _otThresholdMin.text.trim().isNotEmpty;

    setState(() => _savingOvertime = true);
    try {
      final updated = await context.runLoading(
        () => context.read<ConfigApi>().updateHrPolicy(
          overtimeEnabled: snap.overtimeEnabled != _overtimeEnabled
              ? _overtimeEnabled
              : null,
          clearOvertimeThreshold:
              !thresholdSet && snap.overtimeThresholdMin != null,
          overtimeThresholdMin:
              thresholdSet && threshold != snap.overtimeThresholdMin
              ? threshold
              : null,
          overtimePreApproval: snap.overtimePreApproval != _otPreApproval
              ? _otPreApproval
              : null,
          clearOvertimeCap:
              !_otCapEnabled && snap.overtimeMonthlyCapHours != null,
          overtimeMonthlyCapHours:
              _otCapEnabled && cap != snap.overtimeMonthlyCapHours ? cap : null,
        ),
      );
      if (!mounted) return;
      setState(() {
        _applySnapshot(updated);
        _savingOvertime = false;
      });
      AppSnack.success(context, 'Overtime policy saved.', title: 'Saved');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingOvertime = false);
      AppSnack.error(context, _saveErr(e));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingOvertime = false);
      AppSnack.error(context, 'Could not save the overtime policy.');
    }
  }

  @override
  Widget build(BuildContext context) {
    final me = context.watch<AppState>().currentUser;
    final canEdit = const {'super_admin', 'admin'}.contains(me?.role);
    return AppShell(activeNav: 'hr-policy', child: _body(canEdit));
  }

  Widget _body(bool canEdit) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) {
      return EmptyState(
        icon: Icons.cloud_off_outlined,
        title: 'Couldn\'t load HR policy',
        message: _error!,
        actionLabel: 'Retry',
        onAction: _fetch,
      );
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      // The page's own vertical pad now lives on the two keyed blocks below
      // (`D-401`), so the scroll view itself carries none.
      padding: EdgeInsets.zero,
      children: [
        AttendanceContent(
          maxWidth: _hrPolicyMaxWidth,
          horizontalPadding: 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                key: hrPolicyHeaderKey,
                padding: context.workforceHeaderPadding,
                child: AttendancePageHeader(
                  icon: Icons.admin_panel_settings_outlined,
                  title: 'HR Policy',
                  trailingStackBreakpoint: 0,
                  trailing: _AccessBadge(
                    label: canEdit ? 'Admin controls' : 'Read-only',
                  ),
                ),
              ),
              Padding(
                key: hrPolicyBodyKey,
                padding: context.workforceBodyPadding,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _correctionsSection(canEdit),
                    const SizedBox(height: AppSpacing.lg),
                    _overtimeSection(canEdit),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _correctionsSection(bool canEdit) {
    final cap = int.tryParse(_maxPerMonth.text.trim());
    final window = int.tryParse(_windowDays.text.trim());
    final rows = <Widget>[
      SettingsListSwitchRow(
        value: _correctionsEnabled,
        icon: Icons.edit_calendar_outlined,
        title: 'Allow self-corrections',
        subtitle: _correctionsEnabled
            ? 'Employees can request a correction for a wrong punch. Turn off to stop new requests.'
            : 'Off - employees cannot file new corrections. The approval queue stays open.',
        enabled: canEdit,
        onChanged: (v) => setState(() => _correctionsEnabled = v),
      ),
      if (_correctionsEnabled) ...[
        SettingsListFieldRow(
          icon: Icons.event_repeat_outlined,
          title: 'Monthly cap',
          subtitle: cap != null && cap >= 1
              ? 'Employees can file up to $cap correction${cap == 1 ? '' : 's'} per calendar month.'
              : 'How many corrections an employee may file each calendar month.',
          field: _numberField(
            controller: _maxPerMonth,
            label: 'Monthly cap *',
            enabled: canEdit,
            validator: (v) => _rangeError(v, min: 1, max: 100),
          ),
        ),
        SettingsListFieldRow(
          icon: Icons.history_toggle_off_outlined,
          title: 'Correction window',
          subtitle: window != null && window >= 1
              ? 'A punch can be corrected for up to $window day${window == 1 ? '' : 's'} after it.'
              : 'How many days back a punch can still be corrected.',
          field: _numberField(
            controller: _windowDays,
            label: 'Window days *',
            enabled: canEdit,
            validator: (v) => _rangeError(v, min: 1, max: 365),
          ),
        ),
        SettingsListSwitchRow(
          value: _autoApproveEnabled,
          icon: Icons.rule_outlined,
          title: 'Auto-approve small corrections',
          subtitle: _autoApproveEnabled
              ? 'Corrections within the minute limit below apply automatically.'
              : 'Off - every correction waits for an approver.',
          enabled: canEdit,
          onChanged: (v) => setState(() => _autoApproveEnabled = v),
        ),
        if (_autoApproveEnabled)
          SettingsListFieldRow(
            icon: Icons.bolt_outlined,
            title: 'Auto-approve limit',
            subtitle:
                'A correction changing a punch by this many minutes or fewer is applied automatically.',
            field: _numberField(
              controller: _autoApproveMin,
              label: 'Minutes *',
              enabled: canEdit,
              validator: (v) => _rangeError(v, min: 1, max: 480),
            ),
          ),
      ],
      if (canEdit)
        SettingsListActionRow(
          child: AppButton(
            label: _savingCorrections ? 'Saving...' : 'Save corrections',
            icon: Icons.save_outlined,
            fullWidth: true,
            loading: _savingCorrections,
            keepLabelOnMobile: true,
            onPressed: _saveCorrections,
          ),
        ),
    ];

    return Form(
      key: _correctionsKey,
      child: SettingsListSection(
        title: 'Corrections',
        subtitle: 'Wrong-punch self-correction rules and limits.',
        icon: Icons.edit_calendar_outlined,
        children: rows,
      ),
    );
  }

  Widget _overtimeSection(bool canEdit) {
    final cap = int.tryParse(_otCapHours.text.trim());
    final threshold = int.tryParse(_otThresholdMin.text.trim());
    final rows = <Widget>[
      const SettingsListInfoRow(
        icon: Icons.schedule_outlined,
        title: 'Tracked now, paid later',
        subtitle:
            'Overtime minutes are recorded today. These settings decide whether they count. Payout is configured with payroll.',
      ),
      SettingsListSwitchRow(
        value: _overtimeEnabled,
        icon: Icons.more_time_outlined,
        title: 'Count overtime',
        subtitle: _overtimeEnabled
            ? 'Hours worked past the shift count as overtime.'
            : 'Off - overtime is not counted. Minutes are still recorded for audit.',
        enabled: canEdit,
        onChanged: (v) => setState(() => _overtimeEnabled = v),
      ),
      if (_overtimeEnabled) ...[
        SettingsListFieldRow(
          icon: Icons.timelapse_outlined,
          title: 'Start after',
          subtitle: threshold != null
              ? 'Overtime accrues only after $threshold minute${threshold == 1 ? '' : 's'} past shift end.'
              : 'Leave blank to use the system default grace before overtime accrues.',
          field: _numberField(
            controller: _otThresholdMin,
            label: 'Minutes',
            enabled: canEdit,
            validator: (v) =>
                _rangeError(v, min: 0, max: 600, allowEmpty: true),
          ),
        ),
        SettingsListSwitchRow(
          value: _otPreApproval,
          icon: Icons.approval_outlined,
          title: 'Require pre-approval',
          subtitle: _otPreApproval
              ? 'Overtime must be requested and approved before it counts.'
              : 'Off - overtime counts without a prior request.',
          enabled: canEdit,
          onChanged: (v) => setState(() => _otPreApproval = v),
        ),
        SettingsListSwitchRow(
          value: _otCapEnabled,
          icon: Icons.hourglass_top_outlined,
          title: 'Cap monthly overtime',
          subtitle: _otCapEnabled
              ? 'Overtime stops counting once an employee hits the monthly ceiling below.'
              : 'Off - no monthly overtime ceiling.',
          enabled: canEdit,
          onChanged: (v) => setState(() => _otCapEnabled = v),
        ),
        if (_otCapEnabled)
          SettingsListFieldRow(
            icon: Icons.timer_outlined,
            title: 'Monthly cap',
            subtitle: cap != null
                ? 'Up to $cap hour${cap == 1 ? '' : 's'} of overtime count per employee each month.'
                : 'The most overtime hours that count per employee in a month.',
            field: _numberField(
              controller: _otCapHours,
              label: 'Hours *',
              enabled: canEdit,
              validator: (v) => _rangeError(v, min: 0, max: 400),
            ),
          ),
      ],
      if (canEdit)
        SettingsListActionRow(
          child: AppButton(
            label: _savingOvertime ? 'Saving...' : 'Save overtime',
            icon: Icons.save_outlined,
            fullWidth: true,
            loading: _savingOvertime,
            keepLabelOnMobile: true,
            onPressed: _saveOvertime,
          ),
        ),
    ];

    return Form(
      key: _overtimeKey,
      child: SettingsListSection(
        title: 'Overtime',
        subtitle: 'Extra-hour counting rules and monthly limits.',
        icon: Icons.more_time_outlined,
        children: rows,
      ),
    );
  }

  Widget _numberField({
    required TextEditingController controller,
    required String label,
    required bool enabled,
    required String? Function(String?) validator,
  }) {
    return AppTextField(
      controller: controller,
      label: label,
      enabled: enabled,
      keyboardType: TextInputType.number,
      inputFormatters: [
        FilteringTextInputFormatter.digitsOnly,
        LengthLimitingTextInputFormatter(4),
      ],
      onChanged: (_) => setState(() {}),
      validator: validator,
    );
  }

  String? _rangeError(
    String? v, {
    required int min,
    required int max,
    bool allowEmpty = false,
  }) {
    final s = (v ?? '').trim();
    if (s.isEmpty) return allowEmpty ? null : 'Enter a value';
    final n = int.tryParse(s);
    if (n == null) return 'Numbers only';
    if (n < min) return 'Must be at least $min';
    if (n > max) return 'Must be $max or less';
    return null;
  }
}

class _AccessBadge extends StatelessWidget {
  const _AccessBadge({required this.label});
  final String label;

  @override
  Widget build(BuildContext context) {
    return AppChip(
      label: label,
      icon: Icons.shield_outlined,
      variant: AppChipVariant.neutral,
    );
  }
}
