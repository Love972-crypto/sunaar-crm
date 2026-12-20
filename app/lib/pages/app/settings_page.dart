import 'package:dio/dio.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb, defaultTargetPlatform;
import 'package:anvatrix_ds/anvatrix_ds.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/managed_user.dart';
import '../../models/notification_prefs.dart';
import '../../models/tenant_settings.dart';
import '../../models/user.dart';
import '../../services/call_log_bridge.dart';
import '../../services/movement_tracker.dart';
import '../../services/notification_api.dart';
import '../../services/office_sim_pref.dart';
import '../../services/settings_api.dart';
import '../../services/user_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_navigation_visual.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/anv_form.dart';
import '../../widgets/app_text_field.dart';
import '../../widgets/app_time_picker_field.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/branding_card.dart';
import '../../widgets/device_sync_setup.dart';
import '../../widgets/image_upload_field.dart';
import '../../widgets/lead_routing_rules_sheet.dart';
import '../../widgets/liquid_glass.dart';
import '../../widgets/movement_phone_readiness.dart';
import '../../widgets/office_sim_sheet.dart';
import '../../widgets/tenant_documents_card.dart';
import 'app_shell.dart';

const List<String> _kTimezones = [
  'Asia/Kolkata',
  'Asia/Dubai',
  'Asia/Karachi',
  'Asia/Dhaka',
  'Asia/Kathmandu',
  'Asia/Colombo',
  'Asia/Singapore',
  'Asia/Bangkok',
  'Asia/Jakarta',
  'UTC',
  'Europe/London',
  'America/New_York',
];

/// Max content width for the SINGLE centered settings column (header + cards) —
/// a comfortable reading measure on phones, tablets and narrow desktop windows.
/// Header and body share it so they line up.
const double _settingsMaxWidth = 760;

/// Max content width once the page splits into TWO columns on a wide desktop.
/// Each column is then ~620px — readable, while reclaiming most of the empty
/// left/right margin the single 760 column left on a big monitor.
const double _settingsWideMaxWidth = 1280;

/// At/above this available width the body lays the cards out in two balanced
/// columns; below it (phones, tablets, split windows) a single column is used.
/// Set above the 900 tablet line so two columns only appear on a genuine PC,
/// each with room for the forms.
const double _twoColumnBreakpoint = 1040;

// 0 = Sunday … 6 = Saturday (matches the backend + branches.weekly_off_days).
const List<String> _dayShort = ['Su', 'Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa'];
const List<String> _dayFull = [
  'Sunday',
  'Monday',
  'Tuesday',
  'Wednesday',
  'Thursday',
  'Friday',
  'Saturday',
];

/// Settings (apptask Day-28 T1+T2) — Workspace (tenant: company name, industry,
/// timezone, working days; admin-editable) + My profile (self: name, mobile).
/// Data: `GET /v1/settings`; saves via `PATCH /v1/settings` + `PATCH /auth/me`.
class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, this.focus});

  final String? focus;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  final _orgName = TextEditingController();
  final _profileName = TextEditingController();
  final _profileMobile = TextEditingController();
  final _recordingPreamble = TextEditingController();
  final _grievanceName =
      TextEditingController(); // DPDP §13.3 grievance officer (Day 142)
  final _grievanceEmail = TextEditingController();
  final _wsKey = GlobalKey<FormState>();
  final _profileKey = GlobalKey<FormState>();
  final _recordingKey = GlobalKey<FormState>();
  final _grievanceKey = GlobalKey<FormState>();
  final _recordingDisclosureFocusKey = GlobalKey();
  final _deviceSyncFocusKey = GlobalKey();
  // Device-sync diagnostics are collapsed by default (Issue 4) — agents almost never need them, so
  // they sit behind a tap; a `?focus=device-sync` deep-link auto-expands + scrolls to them.
  bool _deviceSyncExpanded = false;

  String _timezone = 'Asia/Kolkata';
  final Set<int> _workingDays = {1, 2, 3, 4, 5, 6};
  TenantSettings? _tenant;
  ManagedUser?
  _me; // self record + org hierarchy (Day-49 T5; from GET /v1/users/me)
  bool _meError =
      false; // /v1/users/me failed (provider present) → show retry, not a silent blank (Day-50 UX-G)
  bool _loading = true;
  String? _error;
  bool _savingWs = false;
  bool _savingProfile = false;
  bool _savingDisclosure = false;
  bool _savingGrievance = false;
  bool _savingDpa = false;
  bool _recordingDisclosureRequired = false;
  bool _recordingDisclosureAutoAttest = false;
  final Set<String> _mutedPush = {};
  bool _quietEnabled = false;
  String _quietStart = '22:00';
  String _quietEnd = '07:00';
  bool _savingNotif = false;
  bool _sendingTest = false;
  bool _didInit = false;
  bool _didFocusRequestedCard = false;
  // Office-SIM-only call tracking (Android). _sims = active SIMs for the picker; _officeSim =
  // the agent's saved pick; _officeFilteringEnabled mirrors the tenant master switch (admin).
  CallLogBridge? _officeBridge;
  OfficeSimPref? _officePref;

  // 23-Jul-2026 audit: Android-level push denial made the category toggles look live while
  // NO push could ever arrive — and the owner (super_admin) had no recovery surface at all.
  bool _osPushBlocked = false;
  List<SimInfo> _sims = const [];
  OfficeSimSelection? _officeSim;
  bool _officeSimSupported = false;
  bool _officeFilteringEnabled = true;
  bool _savingOfficeToggle = false;
  // Owner-only menu preference: hide the HR section from the owner's own navigation.
  bool _hrHiddenForOwner = false;
  bool _savingHrHidden = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    final me = context.read<AppState>().currentUser;
    _profileName.text = me?.name ?? '';
    _profileMobile.text = me?.mobile ?? '';
    _fetch();
    // ignore: unawaited_futures
    _checkOsPushBlocked();
  }

  /// Android-only: surface an OS-level push denial inside the Notifications card
  /// (best-effort — widget tests / no-Firebase hosts just leave the row hidden).
  Future<void> _checkOsPushBlocked() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final settings = await FirebaseMessaging.instance
          .getNotificationSettings();
      if (!mounted) return;
      setState(
        () => _osPushBlocked =
            settings.authorizationStatus == AuthorizationStatus.denied,
      );
    } catch (_) {
      // Best-effort only.
    }
  }

  @override
  void dispose() {
    _orgName.dispose();
    _profileName.dispose();
    _profileMobile.dispose();
    _recordingPreamble.dispose();
    _grievanceName.dispose();
    _grievanceEmail.dispose();
    super.dispose();
  }

  Future<void> _fetch() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = context.read<SettingsApi>();
      final appState = context.read<AppState>();
      // Read UserApi up-front (before any await → no ctx gap). Tolerate a missing provider
      // (e.g. a render test) so the page doesn't error — the org card just stays hidden.
      UserApi? userApi;
      try {
        userApi = context.read<UserApi>();
      } catch (_) {
        /* no provider → org card hidden */
      }
      // Office-SIM (Android-only) bridge + per-user store — same optional-provider tolerance,
      // so a render test (no providers) just hides the office-SIM picker instead of erroring.
      try {
        _officeBridge = context.read<CallLogBridge>();
        _officePref = context.read<OfficeSimPref>();
      } catch (_) {
        /* no provider → office-SIM picker hidden */
      }
      final t = await api.getTenant();
      NotificationPrefs? np;
      try {
        np = await api.getNotificationPrefs();
      } catch (_) {
        /* non-critical — fall back to defaults */
      }
      ManagedUser? meRow;
      bool meFailed = false;
      try {
        if (userApi != null) meRow = await userApi.me();
      } catch (_) {
        // A real failure (the provider exists but the call threw) → show an actionable card,
        // not a silently-missing one (Day-50 UX-G). No provider (render tests) → stay hidden.
        if (userApi != null) meFailed = true;
      }
      // Keep the app-wide owner menu preference in step with the workspace value.
      appState.setOwnerHrHidden(t.hrHiddenForOwner);
      if (!mounted) return;
      setState(() {
        _tenant = t;
        _hrHiddenForOwner = t.hrHiddenForOwner;
        _me = meRow;
        _meError = meFailed;
        _orgName.text = t.name;
        _recordingDisclosureRequired = t.recordingDisclosureRequired;
        _recordingDisclosureAutoAttest = t.recordingDisclosureAutoAttest;
        _officeFilteringEnabled = t.officeSimFilteringEnabled;
        _recordingPreamble.text = t.recordingDisclosurePreamble ?? '';
        _grievanceName.text = t.grievanceOfficerName ?? '';
        _grievanceEmail.text = t.grievanceOfficerEmail ?? '';
        _timezone = t.timezone;
        _workingDays
          ..clear()
          ..addAll(t.workingDays);
        if (np != null) {
          _mutedPush
            ..clear()
            ..addAll(np.mutedPushEvents);
          _quietEnabled = np.quietHoursEnabled;
          if (np.quietStart != null && np.quietStart!.isNotEmpty) {
            _quietStart = np.quietStart!;
          }
          if (np.quietEnd != null && np.quietEnd!.isNotEmpty) {
            _quietEnd = np.quietEnd!;
          }
        }
        _loading = false;
      });
      await _loadOfficeSims();
      _focusRequestedCard();
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = _errMsg(e);
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load settings. Please try again.';
      });
    }
  }

  String _errMsg(DioException e) {
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not load settings. Please try again.';
  }

  void _focusRequestedCard() {
    if (_didFocusRequestedCard || !mounted) return;
    final key = switch (widget.focus) {
      'recording-disclosure' => _recordingDisclosureFocusKey,
      'device-sync' => _deviceSyncFocusKey,
      _ => null,
    };
    if (key == null) return;
    _didFocusRequestedCard = true;
    // A deep-link to the (collapsed-by-default) Device-sync section auto-expands it so the user
    // doesn't land on a closed card — e.g. the Call-logs "set up auto-start" hint routes here.
    if (widget.focus == 'device-sync') _deviceSyncExpanded = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = key.currentContext;
      if (!mounted || ctx == null) return;
      Scrollable.ensureVisible(
        ctx,
        duration: const Duration(milliseconds: 420),
        curve: Curves.easeOutCubic,
        alignment: 0.12,
      );
    });
  }

  Future<void> _saveWorkspace() async {
    if (_savingWs) return;
    if (!(_wsKey.currentState?.validate() ?? false)) return;
    if (_workingDays.isEmpty) {
      AppSnack.warning(context, 'Select at least one working day.');
      return;
    }
    setState(() => _savingWs = true);
    try {
      final t = await context.runLoading(
        () => context.read<SettingsApi>().updateTenant(
          name: _orgName.text,
          timezone: _timezone,
          workingDays: _workingDays.toList()..sort(),
        ),
      );
      if (!mounted) return;
      setState(() {
        _tenant = t;
        _savingWs = false;
      });
      AppSnack.success(context, 'Workspace settings saved.', title: 'Saved');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingWs = false);
      AppSnack.error(context, _saveErr(e, 'workspace settings'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingWs = false);
      AppSnack.error(context, 'Could not save workspace settings.');
    }
  }

  Future<void> _saveDisclosure() async {
    if (_savingDisclosure) return;
    if (!(_recordingKey.currentState?.validate() ?? false)) return;
    setState(() => _savingDisclosure = true);
    try {
      final t = await context.runLoading(
        () => context.read<SettingsApi>().updateTenant(
          recordingDisclosureRequired: _recordingDisclosureRequired,
          recordingDisclosurePreamble: _recordingPreamble.text,
          recordingDisclosureAutoAttest: _recordingDisclosureAutoAttest,
        ),
      );
      if (!mounted) return;
      setState(() {
        _tenant = t;
        _recordingDisclosureRequired = t.recordingDisclosureRequired;
        _recordingDisclosureAutoAttest = t.recordingDisclosureAutoAttest;
        _recordingPreamble.text = t.recordingDisclosurePreamble ?? '';
        _savingDisclosure = false;
      });
      AppSnack.success(
        context,
        'Recording disclosure settings saved.',
        title: 'Saved',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingDisclosure = false);
      AppSnack.error(context, _saveErr(e, 'recording disclosure settings'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingDisclosure = false);
      AppSnack.error(context, 'Could not save recording disclosure settings.');
    }
  }

  // Day 142 (DPDP §13.3) — save the published Grievance Officer (admin-only).
  Future<void> _saveGrievance() async {
    if (_savingGrievance) return;
    if (!(_grievanceKey.currentState?.validate() ?? false)) return;
    setState(() => _savingGrievance = true);
    try {
      final t = await context.runLoading(
        () => context.read<SettingsApi>().updateTenant(
          grievanceOfficerName: _grievanceName.text,
          grievanceOfficerEmail: _grievanceEmail.text,
        ),
      );
      if (!mounted) return;
      setState(() {
        _tenant = t;
        _grievanceName.text = t.grievanceOfficerName ?? '';
        _grievanceEmail.text = t.grievanceOfficerEmail ?? '';
        _savingGrievance = false;
      });
      AppSnack.success(context, 'Grievance Officer saved.', title: 'Saved');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingGrievance = false);
      AppSnack.error(context, _saveErr(e, 'grievance officer'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingGrievance = false);
      AppSnack.error(context, 'Could not save the grievance officer.');
    }
  }

  // Day 149 — record acceptance of the current DPA version (admin-only).
  Future<void> _acceptDpa() async {
    if (_savingDpa) return;
    final version = _tenant?.dpaCurrentVersion;
    if (version == null) return;
    setState(() => _savingDpa = true);
    try {
      final t = await context.runLoading(
        () => context.read<SettingsApi>().acceptDpa(version),
      );
      if (!mounted) return;
      setState(() {
        _tenant = t;
        _savingDpa = false;
      });
      AppSnack.success(
        context,
        'Data Processing Agreement accepted.',
        title: 'Thanks',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingDpa = false);
      AppSnack.error(context, _saveErr(e, 'the DPA acceptance'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingDpa = false);
      AppSnack.error(context, 'Could not record acceptance. Please try again.');
    }
  }

  Future<void> _saveProfile() async {
    if (_savingProfile) return;
    if (!(_profileKey.currentState?.validate() ?? false)) return;
    setState(() => _savingProfile = true);
    try {
      final u = await context.runLoading(
        () => context.read<SettingsApi>().updateProfile(
          name: _profileName.text,
          mobile: _profileMobile.text,
        ),
      );
      if (!mounted) return;
      context.read<AppState>().updateCurrentUser(
        u,
      ); // live topbar / avatar update
      setState(() => _savingProfile = false);
      AppSnack.success(context, 'Profile updated.', title: 'Saved');
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingProfile = false);
      AppSnack.error(context, _saveErr(e, 'your profile'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingProfile = false);
      AppSnack.error(context, 'Could not update your profile.');
    }
  }

  String _saveErr(DioException e, String what) {
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    final field = data is Map ? data['field']?.toString() : null;
    if (code == 'duplicate') {
      return 'That ${field == 'mobile' ? 'mobile number' : 'value'} is already in use.';
    }
    if (code == 'invalid_body') {
      return 'Please check the values — something looks invalid.';
    }
    if (code == 'forbidden') {
      return 'You don\'t have permission to change this.';
    }
    if (e.type == DioExceptionType.connectionError ||
        e.type == DioExceptionType.connectionTimeout) {
      return 'Could not reach the backend. Is the server running?';
    }
    return 'Could not save $what.';
  }

  Future<void> _saveNotifications() async {
    if (_savingNotif) return;
    setState(() => _savingNotif = true);
    try {
      final np = await context.runLoading(
        () => context.read<SettingsApi>().updateNotificationPrefs(
          mutedPushEvents: _mutedPush.toList(),
          quietHoursEnabled: _quietEnabled,
          quietStart: _quietEnabled ? _quietStart : null,
          quietEnd: _quietEnabled ? _quietEnd : null,
        ),
      );
      if (!mounted) return;
      setState(() {
        _mutedPush
          ..clear()
          ..addAll(np.mutedPushEvents);
        _savingNotif = false;
      });
      AppSnack.success(
        context,
        'Notification preferences saved.',
        title: 'Saved',
      );
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _savingNotif = false);
      AppSnack.error(context, _saveErr(e, 'notification preferences'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingNotif = false);
      AppSnack.error(context, 'Could not save notification preferences.');
    }
  }

  // Send a push to THIS device only (POST /fcm/test-send) — the quickest way for a user to
  // confirm notifications actually arrive. "No device registered" is the diagnostic signal
  // that this device's FCM token never reached the server (permission denied / app not yet
  // reopened after granting), which is the usual reason a user gets no push at all.
  Future<void> _sendTestPush() async {
    if (_sendingTest) return;
    setState(() => _sendingTest = true);
    try {
      final r = await context.read<NotificationApi>().sendTestPush();
      if (!mounted) return;
      setState(() => _sendingTest = false);
      if (r.noDevices) {
        AppSnack.warning(
          context,
          'This device isn\'t registered for push yet. Allow notifications for Anvatrix, then '
          'close and reopen the app so it can register.',
          title: 'No device registered',
        );
      } else {
        AppSnack.success(
          context,
          'Test push sent to ${r.sent} device${r.sent == 1 ? '' : 's'}. If nothing appears, '
          'check that notifications are enabled for Anvatrix in your device settings.',
          title: 'Test sent',
        );
      }
    } on DioException catch (e) {
      if (!mounted) return;
      setState(() => _sendingTest = false);
      AppSnack.error(context, _saveErr(e, 'test notification'));
    } catch (_) {
      if (!mounted) return;
      setState(() => _sendingTest = false);
      AppSnack.error(context, 'Could not send a test notification.');
    }
  }

  Future<void> _pickQuietTime(bool isStart) async {
    final cur = (isStart ? _quietStart : _quietEnd).split(':');
    // Shared brand-themed 12h picker (§4.7 — AM/PM in UI; storage stays 24h "HH:mm").
    final picked = await showBrandTimePicker(
      context,
      initialTime: TimeOfDay(
        hour: int.tryParse(cur.isNotEmpty ? cur[0] : '') ?? 22,
        minute: int.tryParse(cur.length > 1 ? cur[1] : '') ?? 0,
      ),
      helpText: isStart ? 'Quiet hours start' : 'Quiet hours end',
    );
    if (picked == null || !mounted) return;
    final t =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    setState(() {
      if (isStart) {
        _quietStart = t;
      } else {
        _quietEnd = t;
      }
    });
  }

  /// Display a stored 24h "HH:mm" quiet-hours value as `hh:mm AM/PM` (§4.7 —
  /// no 24-hour time in visible UI; the API/storage format is unchanged).
  String _quietLabel(String hhmm) {
    final p = hhmm.split(':');
    final h = int.tryParse(p.isNotEmpty ? p[0] : '');
    final m = int.tryParse(p.length > 1 ? p[1] : '');
    if (h == null || m == null) return hhmm;
    return formatTimeOfDay12(TimeOfDay(hour: h, minute: m));
  }

  // ── My org placement (Day-49 T5) — read-only self-view of the HR hierarchy. ─────────
  Widget _orgCard() {
    final m = _me!;
    String v(String? s) => (s == null || s.isEmpty) ? 'Not assigned' : s;
    String doj(DateTime? d) => d == null
        ? 'Not assigned'
        : '${d.year}-${d.month.toString().padLeft(2, '0')}-'
              '${d.day.toString().padLeft(2, '0')}';
    return _card(
      title: 'My org placement',
      subtitle: 'Your branch, shift, and reporting line.',
      icon: Icons.account_tree_outlined,
      children: [
        _readOnlyRow(Icons.apartment_outlined, 'Branch', v(m.branchName)),
        _readOnlyRow(
          Icons.account_tree_outlined,
          'Department',
          v(m.departmentName),
        ),
        _readOnlyRow(Icons.badge_outlined, 'Designation', v(m.designationName)),
        _readOnlyRow(Icons.schedule_outlined, 'Shift', v(m.shiftName)),
        _readOnlyRow(
          Icons.supervisor_account_outlined,
          'Reports to',
          v(m.reportingToName),
        ),
        _readOnlyRow(
          Icons.event_available_outlined,
          'Joined',
          doj(m.dateOfJoining),
        ),
      ],
    );
  }

  // GET /v1/users/me failed (not just "no provider") → an actionable card instead of
  // silently hiding the org placement (Day-50 UX-G).
  Widget _orgErrorCard() {
    return _card(
      title: 'My org placement',
      subtitle: 'Your branch, shift, and reporting line.',
      icon: Icons.account_tree_outlined,
      children: [
        Text(
          "Couldn't load your org placement.",
          style: TextStyle(
            color: context.anv.colors.textSecondary,
            fontSize: 13,
            height: 1.4,
          ),
        ),
        const SizedBox(height: AppSpacing.md),
        AppButton(
          label: 'Retry',
          icon: Icons.refresh_rounded,
          variant: AppButtonVariant.secondary,
          onPressed: _fetch,
        ),
      ],
    );
  }

  Widget _notificationsCard() {
    return _card(
      title: 'Notifications',
      subtitle: 'Decide which events deserve a push.',
      icon: Icons.notifications_outlined,
      children: [
        // OS-level denial first (23-Jul-2026 audit): without this the toggles below look
        // live while Android silently drops every push — including for the owner, who has
        // no other in-app recovery surface.
        if (_osPushBlocked) ...[
          Container(
            key: const ValueKey('settings-os-push-blocked'),
            padding: const EdgeInsets.all(AppSpacing.md),
            decoration: BoxDecoration(
              color: context.anv.colors.statusDangerFg.withValues(alpha: 0.06),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: context.anv.colors.statusDangerFg.withValues(
                  alpha: 0.35,
                ),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Push is blocked by Android',
                  style: TextStyle(
                    color: context.anv.colors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  'Notifications are turned off for Anvatrix in Android settings, so no '
                  'push can arrive regardless of the toggles below. Allow notifications '
                  'under App Info.',
                  style: TextStyle(
                    color: context.anv.colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: AppSpacing.sm),
                AppButton(
                  label: 'Open App Info',
                  icon: Icons.info_outline_rounded,
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  onPressed: () =>
                      _officeBridge?.openAppSettings() ??
                      const CallLogBridge().openAppSettings(),
                ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.md),
        ],
        Text(
          'Choose which push notifications you get. In-app alerts always stay in the bell.',
          style: TextStyle(
            color: context.anv.colors.textSecondary,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        for (final cat in kNotifCategories)
          _switchTile(
            value: !cat.events.any(_mutedPush.contains),
            title: cat.label,
            subtitle: 'Push alerts for ${cat.label.toLowerCase()}.',
            onChanged: (on) => setState(() {
              if (on) {
                _mutedPush.removeAll(cat.events);
              } else {
                _mutedPush.addAll(cat.events);
              }
            }),
          ),
        Divider(height: AppSpacing.xl, color: context.anv.colors.borderDefault),
        _switchTile(
          value: _quietEnabled,
          title: 'Quiet hours',
          subtitle:
              'Mute push during a daily window (in-app alerts unaffected).',
          onChanged: (v) => setState(() => _quietEnabled = v),
        ),
        if (_quietEnabled) ...[
          const SizedBox(height: AppSpacing.sm),
          Row(
            children: [
              Expanded(
                child: _quietTimeField(
                  'From',
                  _quietLabel(_quietStart),
                  () => _pickQuietTime(true),
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: _quietTimeField(
                  'To',
                  _quietLabel(_quietEnd),
                  () => _pickQuietTime(false),
                ),
              ),
            ],
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        AppButton(
          label: _savingNotif ? 'Saving…' : 'Save notifications',
          icon: Icons.save_outlined,
          fullWidth: true,
          loading: _savingNotif,
          onPressed: _saveNotifications,
        ),
        const SizedBox(height: AppSpacing.sm),
        AppButton(
          label: _sendingTest ? 'Sending…' : 'Send a test notification',
          icon: Icons.notifications_active_outlined,
          variant: AppButtonVariant.secondary,
          fullWidth: true,
          loading: _sendingTest,
          onPressed: _sendTestPush,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Sends a push to this device only — the quickest way to check notifications work.',
          style: TextStyle(
            color: context.anv.colors.textSecondary,
            fontSize: 11.5,
            height: 1.4,
          ),
        ),
      ],
    );
  }

  // §7.23 — admin entry to the custom-fields manager (the fields on every lead form).
  Widget _recordingDisclosureCard(bool canEdit) {
    final tenant = _tenant;
    final industryRequired = _industryRequiresRecordingDisclosure(tenant);
    final required = _recordingDisclosureRequired || industryRequired;
    final configured =
        tenant?.recordingDisclosureConfigured == true ||
        _recordingPreamble.text.trim().isNotEmpty;
    final accent = required
        ? configured
              ? context.anv.colors.statusSuccessFg
              : context.anv.colors.statusWarningFg
        : context.anv.colors.actionPrimaryBg;
    final statusTitle = required
        ? configured
              ? 'Disclosure ready'
              : 'Preamble required'
        : 'Disclosure optional';
    final statusMessage = industryRequired
        ? 'Required for ${_titleCase(tenant?.industry ?? 'this industry')}. Agents must read or play this preamble before recording.'
        : required
        ? 'This workspace has opted into recording disclosure checks.'
        : 'Enable this if your process records calls or customer contracts require an explicit preamble.';

    final children = <Widget>[
      _disclosureStatusPanel(
        icon: required ? Icons.policy_outlined : Icons.verified_user_outlined,
        title: statusTitle,
        message: statusMessage,
        color: accent,
      ),
    ];

    if (!canEdit) {
      children.addAll([
        const SizedBox(height: AppSpacing.md),
        _readOnlyRow(
          Icons.privacy_tip_outlined,
          'Policy',
          required ? 'Required' : 'Optional',
        ),
        if ((tenant?.recordingDisclosurePreamble ?? '').trim().isNotEmpty)
          _readOnlyRow(
            Icons.record_voice_over_outlined,
            'Preamble',
            tenant!.recordingDisclosurePreamble!,
          )
        else if (required)
          Text(
            'Ask an admin to configure the recording preamble before uploading call recordings.',
            style: TextStyle(
              color: context.anv.colors.textSecondary,
              fontSize: 12.5,
              height: 1.4,
            ),
          ),
      ]);
    } else {
      children.addAll([
        const SizedBox(height: AppSpacing.md),
        if (!industryRequired)
          _switchTile(
            value: _recordingDisclosureRequired,
            title: 'Require recording disclosure',
            subtitle:
                'Block recording uploads until disclosure metadata is present.',
            onChanged: (v) => setState(() => _recordingDisclosureRequired = v),
          )
        else
          _readOnlyRow(
            Icons.privacy_tip_outlined,
            'Requirement',
            'Required for ${_titleCase(tenant?.industry ?? 'this industry')}',
          ),
        const SizedBox(height: AppSpacing.md),
        Form(
          key: _recordingKey,
          child: AppTextField(
            controller: _recordingPreamble,
            label: 'Recording preamble',
            hint:
                tenant?.recordingDisclosureDefaultText ??
                'This call may be recorded for quality and record keeping.',
            helper: required
                ? 'Read or play this before recording. Minimum accepted recording duration is 3 seconds.'
                : 'Leave blank unless you enable disclosure checks.',
            icon: Icons.record_voice_over_outlined,
            maxLines: 4,
            alignLabelWithHint: true,
            textCapitalization: TextCapitalization.sentences,
            inputFormatters: [LengthLimitingTextInputFormatter(800)],
            onChanged: (_) => setState(() {}),
            validator: (value) {
              final text = (value ?? '').trim();
              if ((_recordingDisclosureRequired || industryRequired) &&
                  text.isEmpty) {
                return 'Add the disclosure preamble';
              }
              if (text.length > 800) return 'Keep it under 800 characters';
              return null;
            },
          ),
        ),
        if ((tenant?.recordingDisclosureDefaultText ?? '').isNotEmpty) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            tenant!.recordingDisclosureDefaultText!,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: context.anv.colors.textSecondary,
              fontSize: 12.5,
              height: 1.35,
            ),
          ),
        ],
        if (required && configured) ...[
          const SizedBox(height: AppSpacing.md),
          _switchTile(
            value: _recordingDisclosureAutoAttest,
            title: 'Auto-attest disclosure for all calls',
            subtitle:
                'Set once: agents read the disclosure on every call, and recordings upload '
                'automatically with no per-call action. Turn off to require a manual attest per call.',
            onChanged: (v) =>
                setState(() => _recordingDisclosureAutoAttest = v),
          ),
        ],
        const SizedBox(height: AppSpacing.lg),
        AppButton(
          label: _savingDisclosure ? 'Saving...' : 'Save disclosure',
          icon: Icons.save_outlined,
          fullWidth: true,
          loading: _savingDisclosure,
          onPressed: _saveDisclosure,
        ),
      ]);
    }

    return _card(
      title: 'Recording disclosure',
      subtitle: 'Preamble and upload checks for call recordings.',
      icon: Icons.policy_outlined,
      children: children,
    );
  }

  // Day 149 — DPA re-sign prompt. Only rendered when the tenant's signed version is behind the
  // current published version (dpaNeedsResign). Admins accept inline; members are pointed to an admin.
  Widget _dpaResignCard(bool canEdit) {
    final v = _tenant?.dpaCurrentVersion ?? '';
    final children = <Widget>[
      _disclosureStatusPanel(
        icon: Icons.assignment_late_outlined,
        title: 'Updated agreement needs review',
        message:
            'We\'ve published an updated Data Processing Agreement ($v) with our full '
            'sub-processor list. Please review and accept it to stay compliant.',
        color: context.anv.colors.statusWarningFg,
      ),
      const SizedBox(height: AppSpacing.md),
      Row(
        children: [
          Expanded(
            child: AppButton(
              label: 'Read DPA',
              icon: Icons.open_in_new,
              variant: AppButtonVariant.tertiary,
              onPressed: () => context.push('/dpa'),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: canEdit
                ? AppButton(
                    label: _savingDpa ? 'Saving...' : 'Accept',
                    icon: Icons.check_circle_outline,
                    loading: _savingDpa,
                    onPressed: _acceptDpa,
                  )
                : AppButton(
                    label: 'Admin only',
                    icon: Icons.lock_outline,
                    variant: AppButtonVariant.tertiary,
                    onPressed: null,
                  ),
          ),
        ],
      ),
    ];
    return _card(
      title: 'Data Processing Agreement',
      subtitle: 'Review and accept the latest version.',
      icon: Icons.description_outlined,
      children: children,
    );
  }

  // Day 142 (DPDP §13.3) — the published Grievance Officer. Mandatory at signup; admins can
  // update it here. Members see it read-only (so anyone can find who to escalate to).
  Widget _grievanceCard(bool canEdit) {
    final tenant = _tenant;
    final name = (tenant?.grievanceOfficerName ?? '').trim();
    final email = (tenant?.grievanceOfficerEmail ?? '').trim();
    final configured = name.isNotEmpty && email.isNotEmpty;

    final children = <Widget>[
      _disclosureStatusPanel(
        icon: configured
            ? Icons.verified_user_outlined
            : Icons.warning_amber_outlined,
        title: configured
            ? 'Grievance Officer published'
            : 'Grievance Officer needed',
        message: configured
            ? 'Published in your privacy policy. Customers contact this officer to raise a DPDP grievance.'
            : 'DPDP requires every business to name a Grievance Officer. Add one below.',
        color: configured
            ? context.anv.colors.statusSuccessFg
            : context.anv.colors.statusWarningFg,
      ),
    ];

    if (!canEdit) {
      children.addAll([
        const SizedBox(height: AppSpacing.md),
        _readOnlyRow(
          Icons.person_outline,
          'Officer',
          name.isEmpty ? 'Not set' : name,
        ),
        if (email.isNotEmpty)
          _readOnlyRow(Icons.alternate_email_outlined, 'Email', email),
      ]);
    } else {
      children.addAll([
        const SizedBox(height: AppSpacing.md),
        Form(
          key: _grievanceKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppTextField(
                controller: _grievanceName,
                label: 'Grievance Officer name',
                hint: 'e.g. Priya Sharma',
                icon: Icons.shield_outlined,
                textCapitalization: TextCapitalization.words,
                inputFormatters: [LengthLimitingTextInputFormatter(160)],
                validator: (v) {
                  final s = (v ?? '').trim();
                  if (s.isEmpty) return 'Grievance Officer name is required';
                  return null;
                },
              ),
              const SizedBox(height: AppSpacing.md),
              AppTextField(
                controller: _grievanceEmail,
                label: 'Grievance Officer email',
                hint: 'grievance@company.com',
                icon: Icons.alternate_email_outlined,
                keyboardType: TextInputType.emailAddress,
                inputFormatters: [LengthLimitingTextInputFormatter(254)],
                validator: (v) {
                  final s = (v ?? '').trim();
                  if (s.isEmpty) return 'Grievance Officer email is required';
                  if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(s)) {
                    return 'Enter a valid email';
                  }
                  return null;
                },
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        AppButton(
          label: _savingGrievance ? 'Saving...' : 'Save grievance officer',
          icon: Icons.save_outlined,
          fullWidth: true,
          loading: _savingGrievance,
          onPressed: _saveGrievance,
        ),
      ]);
    }

    return _card(
      title: 'Grievance Officer',
      // Approved W1 copy (Account › Settings · ADMIN). It cites the clause that
      // requires the contact and says who stores it — the shorter line implied
      // Anvatrix publishes it, when publishing is the tenant's own obligation.
      subtitle:
          'Required by DPDP §13.3. Anvatrix stores this contact — '
          'publish it in your own privacy policy.',
      icon: Icons.gavel_outlined,
      children: children,
    );
  }

  Widget _disclosureStatusPanel({
    required IconData icon,
    required String title,
    required String message,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: color.withValues(alpha: 0.20)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            size: 19,
            color: color == context.anv.colors.statusWarningFg
                ? context.anv.colors.textTertiary
                : color == context.anv.colors.statusSuccessFg
                ? context.anv.colors.statusSuccessFg
                : context.anv.colors.actionPrimaryBg,
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: context.anv.colors.textPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: TextStyle(
                    color: context.anv.colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  bool _industryRequiresRecordingDisclosure(TenantSettings? tenant) {
    final industry = (tenant?.industry ?? '').trim().toLowerCase();
    return const {
      'loan_dsa',
      'collection_nbfc',
      'insurance',
    }.contains(industry);
  }

  // Day 44 — in-app reachability for the legal/compliance pages (the EOD "linked
  // from the app" goal; AppShell has no footer, so they live in a Settings card).
  // PUSH so the legal page's back-aware bar returns straight here.
  Widget _legalCard() {
    Widget tile(String label, String route) =>
        _navTile(title: label, onTap: () => context.push(route));
    return _card(
      title: 'Legal & compliance',
      subtitle: 'Policy, security, and grievance links.',
      icon: Icons.policy_outlined,
      children: [
        Text(
          'Read our policies and reach our Grievance Officer.',
          style: TextStyle(
            color: context.anv.colors.textSecondary,
            fontSize: 12.5,
            height: 1.4,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        tile('Privacy Policy', '/app/legal/privacy'),
        tile('Terms of Service', '/app/legal/terms'),
        tile('Security', '/app/legal/security'),
        tile('Data Processing Agreement', '/app/legal/dpa'),
        tile('Grievance Redressal', '/app/legal/grievance'),
      ],
    );
  }

  Widget _quietTimeField(String label, String value, VoidCallback onTap) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            color: context.anv.colors.textSecondary,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 6),
        Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: onTap,
            borderRadius: BorderRadius.circular(AppRadius.md),
            child: Container(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.md,
                vertical: 14,
              ),
              decoration: BoxDecoration(
                color: context.anv.colors.bgSunken,
                borderRadius: BorderRadius.circular(AppRadius.md),
                border: Border.all(color: context.anv.colors.borderDefault),
              ),
              child: Row(
                children: [
                  Icon(
                    Icons.access_time,
                    size: 18,
                    color: context.anv.colors.textTertiary,
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Text(
                    value,
                    style: TextStyle(
                      color: context.anv.colors.textPrimary,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _switchTile({
    required bool value,
    required String title,
    required String subtitle,
    required ValueChanged<bool> onChanged,
  }) {
    // The top gap lives OUTSIDE the InkWell. It used to be the AnimatedContainer's
    // `margin: top`, which sits INSIDE the InkWell — so the hover/ink highlight (rounded
    // to the FULL InkWell box) bled into the gap ABOVE the card, making the tile look like
    // it "lifts up" on hover. An outer Padding keeps the InkWell's bounds == the visible card,
    // so hover stays inside the card.
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.sm),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: () => onChanged(!value),
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: AnimatedContainer(
            duration: AppDuration.hover,
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.md,
            ),
            decoration: BoxDecoration(
              color: value
                  ? context.anv.colors.actionPrimaryBg.withValues(alpha: 0.045)
                  : context.anv.colors.bgSunken,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: value
                    ? context.anv.colors.actionPrimaryBg.withValues(alpha: 0.20)
                    : context.anv.colors.borderSubtle,
              ),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.anv.colors.textPrimary,
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.anv.colors.textSecondary,
                          fontSize: 12.5,
                          height: 1.3,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                // shrinkWrap removes the Switch's 48px phantom tap-target padding —
                // so the toggle sits flush to the box's right padding (symmetric with
                // the title on the left) and no longer inflates the row height.
                Switch(
                  value: value,
                  activeThumbColor: context.anv.colors.actionPrimaryBg,
                  onChanged: onChanged,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final me = context.watch<AppState>().currentUser;
    final canEditWorkspace = const {'super_admin', 'admin'}.contains(me?.role);
    final crmOnly = const {
      'recording-disclosure',
      'device-sync',
    }.contains(widget.focus);
    return AppShell(
      activeNav: crmOnly ? 'crm-settings' : 'settings',
      pageVisualId: switch (widget.focus) {
        'recording-disclosure' => 'crm-recording-disclosure',
        'device-sync' => 'crm-device-sync',
        _ => crmOnly ? 'crm-settings' : 'settings',
      },
      showBack: crmOnly,
      // Non-admin roles reach the crmOnly focus views from the Call-logs header's
      // "Sync settings" button (23-Jul-2026) and cannot open /app/crm-settings —
      // their back must land on Calls, never bounce home off the admin hub guard.
      backFallback: crmOnly
          ? (canEditWorkspace ? '/app/crm-settings' : '/app/calls')
          : null,
      // ONE LayoutBuilder so the pinned header and the scrolling body always
      // agree on the layout mode + content width — they share `maxWidth`, so the
      // header lines up exactly above the column(s) below it.
      // AnvTheme wraps the settings CONTENT, not `AppShell` — the shell is shared
      // by every authenticated route and no sign-off covers it (D-037).
      child: AnvTheme(
        child: LayoutBuilder(
          builder: (context, constraints) {
            final twoColumn = constraints.maxWidth >= _twoColumnBreakpoint;
            final maxWidth = twoColumn
                ? _settingsWideMaxWidth
                : _settingsMaxWidth;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _header(me, canEditWorkspace, maxWidth, crmOnly: crmOnly),
                Expanded(
                  child: _body(
                    canEditWorkspace,
                    me,
                    twoColumn,
                    maxWidth,
                    crmOnly: crmOnly,
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _header(
    AppUser? me,
    bool canEditWorkspace,
    double maxWidth, {
    required bool crmOnly,
  }) {
    // The Company / Timezone / Working-week info cards were dropped — they just
    // duplicated fields already shown in the Workspace card below and ate space.
    // The one useful fact (the active Plan) now sits in the header title.
    return Padding(
      padding: context.pageHeaderPadding,
      child: Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          // On phones/narrow windows use a flat title (like Leads / Users / My
          // tasks) so the header stops reading as a heavy, out-of-place card.
          // Desktop keeps the polished icon-card header.
          child: context.useMobileNav
              ? _headerTitleFlat(canEditWorkspace, crmOnly: crmOnly)
              : _headerTitle(me, canEditWorkspace, crmOnly: crmOnly),
        ),
      ),
    );
  }

  /// Compact phone header — a plain left-aligned title + the access badge, matching
  /// the app's other content pages (no bordered card, no glowing icon, no subtitle).
  Widget _headerTitleFlat(bool canEditWorkspace, {required bool crmOnly}) {
    return AppPageVisualTitle(
      child: Row(
        children: [
          Flexible(
            child: Text(
              crmOnly ? 'CRM settings' : 'Settings',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: context.pageTitleSize,
                fontWeight: FontWeight.w800,
                color: context.anv.colors.textPrimary,
                letterSpacing: 0,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          _AccessBadge(
            label: canEditWorkspace ? 'Admin controls' : 'Personal controls',
          ),
        ],
      ),
    );
  }

  Widget _headerTitle(
    AppUser? me,
    bool canEditWorkspace, {
    required bool crmOnly,
  }) {
    // Flat title on every size (no boxed icon-card, no glowing icon, no plan
    // subtitle) — uniform with Dashboard / Users / Leads. The active plan already
    // lives in the Workspace card below. [me] kept for call-site compatibility.
    return _headerTitleFlat(canEditWorkspace, crmOnly: crmOnly);
  }

  Widget _body(
    bool canEdit,
    AppUser? me,
    bool twoColumn,
    double maxWidth, {
    required bool crmOnly,
  }) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return _errorState(_error!);

    // Each card paired with a rough height "weight" (relative, NOT pixels) used
    // only to balance the two desktop columns — it never affects a card's real
    // size. On a phone/narrow window the page stays a single centered column.
    // Logical top-to-bottom order: workspace/profile/org first, then
    // notifications, compliance, data and legal.
    final entries = <({Widget widget, double weight})>[
      if (crmOnly) ...[
        (
          widget: KeyedSubtree(
            key: _recordingDisclosureFocusKey,
            child: _recordingDisclosureCard(canEdit),
          ),
          weight: canEdit ? 7 : 3,
        ),
        if (_deviceSyncSupported)
          (
            widget: KeyedSubtree(
              key: _deviceSyncFocusKey,
              child: _deviceSyncCard(),
            ),
            weight: 6,
          ),
        if (canEdit) (widget: _officeSimAdminCard(), weight: 5),
      ] else ...[
        if (_tenant?.dpaNeedsResign == true)
          (widget: _dpaResignCard(canEdit), weight: 3),
        (widget: _workspaceCard(canEdit), weight: canEdit ? 9 : 5),
        // Owner-only: hide the HR section from the owner's own menu.
        if (me?.role == 'super_admin') (widget: _ownerMenuCard(), weight: 3),
        // Admin tier: "leads from this source go to these people" (20-Dec-2026).
        if (const {'super_admin', 'admin'}.contains(me?.role) &&
            me?.isCrmUser == true)
          (widget: _leadRoutingCard(), weight: 3),
        // Day 186 — white-label branding (brand color / logo / custom domain). Admin-only.
        if (canEdit) (widget: const BrandingCard(), weight: 8),
        (widget: _profileCard(me), weight: 8),
        if (_movementPhoneReadinessSupported(me))
          (widget: MovementPhoneReadiness(service: _officeBridge), weight: 7),
        if (_me != null)
          (widget: _orgCard(), weight: 5)
        else if (_meError)
          (widget: _orgErrorCard(), weight: 2),
        (widget: _notificationsCard(), weight: 8),
        (widget: _grievanceCard(canEdit), weight: canEdit ? 6 : 3),
        // Day 189 — per-tenant custom legal documents (signed DPA / contract addenda).
        if (canEdit) (widget: const TenantDocumentsCard(), weight: 6),
        (widget: _legalCard(), weight: 5),
      ],
    ];

    return ListView(
      padding: EdgeInsets.fromLTRB(
        context.responsive(mobile: AppSpacing.lg, tablet: AppSpacing.xl),
        0,
        context.responsive(mobile: AppSpacing.lg, tablet: AppSpacing.xl),
        AppSpacing.xl,
      ),
      children: [
        Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: twoColumn
                ? _twoColumnMasonry(entries)
                : _settingsColumn([for (final e in entries) e.widget]),
          ),
        ),
      ],
    );
  }

  Widget _settingsColumn(List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: AppSpacing.lg),
          children[i],
        ],
      ],
    );
  }

  /// Two balanced columns for wide desktop (PC). Cards are assigned greedily to
  /// the currently-shorter column (by the rough weights above), so neither column
  /// runs far past the other — the imbalance that made the OLD two-column layout
  /// read as broken. Each column flows independently (a masonry), so a short card
  /// never leaves a gap beside a tall one; the two columns scroll together.
  Widget _twoColumnMasonry(List<({Widget widget, double weight})> entries) {
    final left = <Widget>[];
    final right = <Widget>[];
    var leftWeight = 0.0;
    var rightWeight = 0.0;
    for (final e in entries) {
      if (leftWeight <= rightWeight) {
        left.add(e.widget);
        leftWeight += e.weight;
      } else {
        right.add(e.widget);
        rightWeight += e.weight;
      }
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: _settingsColumn(left)),
        const SizedBox(width: AppSpacing.lg),
        Expanded(child: _settingsColumn(right)),
      ],
    );
  }

  // ── Workspace ──────────────────────────────────────────────────────────────
  Widget _workspaceCard(bool canEdit) {
    final t = _tenant;
    return _card(
      title: 'Workspace',
      subtitle: canEdit
          ? 'Brand, timezone, and working week defaults.'
          : 'Workspace details shared by your team.',
      icon: Icons.business_outlined,
      children: canEdit
          ? [
              Form(
                key: _wsKey,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _logoField(),
                    const SizedBox(height: AppSpacing.lg),
                    AppTextField(
                      controller: _orgName,
                      label: 'Company name *',
                      hint: 'e.g. Anvatrix Technologies',
                      icon: Icons.apartment_outlined,
                      textCapitalization: TextCapitalization.words,
                      validator: (v) => (v ?? '').trim().isEmpty
                          ? 'Company name is required'
                          : null,
                    ),
                    const SizedBox(height: AppSpacing.lg),
                    _timezoneDropdown(),
                    const SizedBox(height: AppSpacing.lg),
                    _workingDaysEditor(),
                    const SizedBox(height: AppSpacing.md),
                    if (t?.industry != null && t!.industry!.isNotEmpty)
                      _readOnlyRow(
                        Icons.category_outlined,
                        'Industry',
                        _titleCase(t.industry!),
                      ),
                    if (t?.plan != null && t!.plan!.isNotEmpty)
                      _readOnlyRow(
                        Icons.workspace_premium_outlined,
                        'Plan',
                        _titleCase(t.plan!),
                      ),
                    const SizedBox(height: AppSpacing.lg),
                    AppButton(
                      label: _savingWs ? 'Saving…' : 'Save workspace',
                      icon: Icons.save_outlined,
                      fullWidth: true,
                      loading: _savingWs,
                      onPressed: _saveWorkspace,
                    ),
                  ],
                ),
              ),
            ]
          : [
              // Read-only for non-admins (they can SEE the workspace, not edit it).
              if (t?.logoUrl != null) ...[
                _readOnlyLogo(t!.logoUrl!),
                const SizedBox(height: AppSpacing.md),
              ],
              _readOnlyRow(Icons.apartment_outlined, 'Company', t?.name ?? '—'),
              if (t?.industry != null && t!.industry!.isNotEmpty)
                _readOnlyRow(
                  Icons.category_outlined,
                  'Industry',
                  _titleCase(t.industry!),
                ),
              _readOnlyRow(
                Icons.schedule_outlined,
                'Timezone',
                t?.timezone ?? '—',
              ),
              _readOnlyRow(
                Icons.calendar_today_outlined,
                'Working days',
                _workingDaysLabel(_workingDays),
              ),
              Padding(
                padding: const EdgeInsets.only(top: AppSpacing.sm),
                child: Text(
                  'Only an admin can change workspace settings.',
                  style: TextStyle(
                    color: context.anv.colors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
              ),
            ],
    );
  }

  Widget _logoField() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Logo',
          style: TextStyle(
            color: context.anv.colors.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        ImageUploadField(
          imageUrl: _tenant?.logoUrl,
          purpose: 'logo',
          size: 84,
          placeholderIcon: Icons.business_outlined,
          onChanged: (url) async {
            final t = await context.read<SettingsApi>().updateLogo(url);
            if (!mounted) return;
            setState(() => _tenant = t);
            AppSnack.success(
              context,
              url == null ? 'Logo removed.' : 'Logo updated.',
              title: 'Saved',
            );
          },
        ),
      ],
    );
  }

  Widget _readOnlyLogo(String url) {
    return Row(
      children: [
        Container(
          width: 64,
          height: 64,
          clipBehavior: Clip.antiAlias,
          decoration: BoxDecoration(
            color: context.anv.colors.bgSunken,
            borderRadius: BorderRadius.circular(AppRadius.md),
            border: Border.all(color: context.anv.colors.borderDefault),
          ),
          child: Image.network(
            url,
            fit: BoxFit.cover,
            errorBuilder: (_, _, _) => Icon(
              Icons.broken_image_outlined,
              color: context.anv.colors.textSecondary,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.md),
        Text(
          'Company logo',
          style: TextStyle(
            color: context.anv.colors.textSecondary,
            fontSize: 12.5,
          ),
        ),
      ],
    );
  }

  Widget _timezoneDropdown() {
    final items = [..._kTimezones];
    if (!items.contains(_timezone)) items.add(_timezone);
    return AppSearchableSelect<String>(
      value: _timezone,
      label: 'Timezone',
      icon: Icons.schedule_outlined,
      items: [for (final tz in items) AppSearchableItem(tz, tz)],
      onChanged: (v) => setState(() => _timezone = v ?? 'Asia/Kolkata'),
    );
  }

  Widget _workingDaysEditor() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              Icons.calendar_today_outlined,
              size: 18,
              color: context.anv.colors.textTertiary,
            ),
            const SizedBox(width: AppSpacing.sm),
            Text(
              'Working days',
              style: TextStyle(
                color: context.anv.colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: [
            for (int d = 0; d < 7; d++)
              _DayChip(
                label: _dayShort[d],
                tooltip: _dayFull[d],
                selected: _workingDays.contains(d),
                onTap: () => setState(() {
                  if (!_workingDays.remove(d)) _workingDays.add(d);
                }),
              ),
          ],
        ),
      ],
    );
  }

  // ── My profile ─────────────────────────────────────────────────────────────
  Widget _avatarField(AppUser? me) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Photo',
          style: TextStyle(
            color: context.anv.colors.textPrimary,
            fontSize: 13,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        ImageUploadField(
          imageUrl: me?.avatarUrl,
          purpose: 'avatar',
          circle: true,
          size: 84,
          placeholderIcon: Icons.person_outline,
          onChanged: (url) async {
            final u = await context.read<SettingsApi>().updateAvatar(url);
            if (!mounted) return;
            context.read<AppState>().updateCurrentUser(
              u,
            ); // live topbar + avatar
            setState(() {});
            AppSnack.success(
              context,
              url == null ? 'Photo removed.' : 'Photo updated.',
              title: 'Saved',
            );
          },
        ),
      ],
    );
  }

  Widget _profileCard(AppUser? me) {
    return _card(
      title: 'My profile',
      subtitle: 'Your name, phone, photo, and signed-in identity.',
      icon: Icons.person_outline,
      children: [
        Form(
          key: _profileKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _avatarField(me),
              const SizedBox(height: AppSpacing.lg),
              AppTextField(
                controller: _profileName,
                label: 'Full name *',
                hint: 'e.g. Ravi Kumar',
                icon: Icons.badge_outlined,
                textCapitalization: TextCapitalization.words,
                validator: (v) =>
                    (v ?? '').trim().isEmpty ? 'Name is required' : null,
              ),
              const SizedBox(height: AppSpacing.lg),
              AppTextField(
                controller: _profileMobile,
                label: 'Mobile *',
                hint: 'e.g. 9876543210',
                icon: Icons.phone_outlined,
                keyboardType: TextInputType.phone,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp(r'[0-9+ ]')),
                ],
                validator: (v) {
                  final s = (v ?? '').trim();
                  if (s.isEmpty) return 'Mobile is required';
                  final digits = s.replaceAll(RegExp(r'[^0-9]'), '').length;
                  // Match the backend (trim().min(6).max(20)) so an over-long number
                  // fails INLINE, not as a generic server reject.
                  if (digits < 6 || digits > 15 || s.length > 20) {
                    return 'Enter a valid mobile number';
                  }
                  return null;
                },
              ),
              _officeSimRow(),
              const SizedBox(height: AppSpacing.md),
              _readOnlyRow(Icons.mail_outline, 'Email', me?.email ?? '—'),
              _readOnlyRow(
                Icons.shield_outlined,
                'Role',
                _titleCase((me?.role ?? 'user').replaceAll('_', ' ')),
              ),
              const SizedBox(height: AppSpacing.lg),
              AppButton(
                label: _savingProfile ? 'Saving…' : 'Save profile',
                icon: Icons.save_outlined,
                fullWidth: true,
                loading: _savingProfile,
                onPressed: _saveProfile,
              ),
            ],
          ),
        ),
      ],
    );
  }

  // ── Device sync (Android) ────────────────────────────────────────────────────
  /// True on Android with the call-log bridge present (hidden on web/iOS and in render tests).
  bool get _deviceSyncSupported => _officeBridge?.isAndroid ?? false;

  bool _movementPhoneReadinessSupported(AppUser? user) =>
      user != null &&
      user.role != 'super_admin' &&
      (_officeBridge?.isAndroid ?? MovementTracker.isAndroidSupported);

  /// The calm home for call-sync device setup + diagnostics (permissions, battery, OEM Auto-start,
  /// recording folder) — moved off the daily Call-logs view. Collapsed by default (Issue 4): the
  /// header toggles it open; [DeviceSyncSetup] then fetches its own status and owns the actions.
  Widget _deviceSyncCard() {
    final colors = context.colors;
    return Container(
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Material(
            color: Colors.transparent,
            child: InkWell(
              onTap: () =>
                  setState(() => _deviceSyncExpanded = !_deviceSyncExpanded),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  AppSpacing.xl,
                  AppSpacing.xl,
                  AppSpacing.lg,
                ),
                child: Row(
                  children: [
                    Container(
                      width: 38,
                      height: 38,
                      alignment: Alignment.center,
                      decoration: BoxDecoration(
                        color: context.anv.colors.actionPrimaryBg.withValues(
                          alpha: 0.10,
                        ),
                        borderRadius: BorderRadius.circular(AppRadius.md),
                        border: Border.all(
                          color: context.anv.colors.actionPrimaryBg.withValues(
                            alpha: 0.12,
                          ),
                        ),
                      ),
                      child: Icon(
                        Icons.sync_alt_rounded,
                        size: 20,
                        color: context.anv.colors.actionPrimaryBg,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Device sync',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 15,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Call-sync permissions and reliability for this Android phone.',
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: colors.textSecondary,
                              fontSize: 12.5,
                              height: 1.3,
                            ),
                          ),
                        ],
                      ),
                    ),
                    AnimatedRotation(
                      turns: _deviceSyncExpanded ? 0.5 : 0,
                      duration: AppDuration.menuOpen,
                      child: Icon(
                        Icons.keyboard_arrow_down_rounded,
                        color: colors.textTertiary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
          AnimatedCrossFade(
            firstChild: const SizedBox(width: double.infinity),
            secondChild: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Divider(height: 1, color: colors.softBorder),
                Padding(
                  padding: const EdgeInsets.all(AppSpacing.xl),
                  child: DeviceSyncSetup(service: _officeBridge),
                ),
              ],
            ),
            crossFadeState: _deviceSyncExpanded
                ? CrossFadeState.showSecond
                : CrossFadeState.showFirst,
            duration: AppDuration.menuOpen,
          ),
        ],
      ),
    );
  }

  // ── Office-SIM call tracking (Android) ───────────────────────────────────────
  Future<void> _loadOfficeSims() async {
    final bridge = _officeBridge;
    final pref = _officePref;
    if (bridge == null || pref == null || !bridge.isAndroid) return;
    try {
      final sims = await bridge.listSims();
      final sel = await pref.load();
      if (!mounted) return;
      setState(() {
        _sims = sims;
        _officeSim = sel;
        _officeSimSupported = true;
      });
    } catch (_) {
      /* non-critical — the picker just won't show until the next load */
    }
  }

  /// The "Office SIM" picker row inside the profile card. Hidden off-Android, when the
  /// providers are absent (render tests), or when the workspace has office-SIM filtering
  /// off. Its subtitle doubles as the "Tracking:" indicator.
  Widget _officeSimRow() {
    if (!_officeSimSupported || !(_tenant?.officeSimFilteringEnabled ?? true)) {
      return const SizedBox.shrink();
    }
    final sel = _officeSim;
    final single = _sims.length == 1;
    final subtitle = sel != null
        ? 'Tracking: ${sel.label}'
        : single
        ? 'Tracking: ${_sims.first.label} (only SIM)'
        : 'Not set — tap to choose which SIM is tracked';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: AppSpacing.md),
        _navTile(
          leading: _tileBadge(
            Icon(
              Icons.sim_card_outlined,
              size: 18,
              color: context.anv.colors.actionPrimaryBg,
            ),
            context.anv.colors.actionPrimaryBg,
          ),
          title: 'Office SIM',
          subtitle: subtitle,
          onTap: _pickOfficeSim,
        ),
      ],
    );
  }

  Future<void> _pickOfficeSim() async {
    final bridge = _officeBridge;
    final pref = _officePref;
    if (bridge == null || pref == null) return;
    // Shared with the Call-logs prompt (see pickAndSaveOfficeSim) so the two never diverge —
    // it re-enumerates SIMs, persists the pick, and mirrors it to the backend.
    final selection = await pickAndSaveOfficeSim(
      context: context,
      bridge: bridge,
      pref: pref,
      settingsApi: context.read<SettingsApi>(),
      fallbackSims: _sims,
    );
    if (selection == null || !mounted) return;
    setState(() => _officeSim = selection);
    AppSnack.success(context, selection.label, title: 'Office SIM set');
  }

  /// Admin-only card: the tenant master switch for office-SIM tracking + the regulated warning.
  Widget _officeSimAdminCard() {
    final tenant = _tenant;
    final regulated = tenant?.officeSimRegulated ?? false;
    final on = _officeFilteringEnabled;
    final children = <Widget>[
      _disclosureStatusPanel(
        icon: on ? Icons.sim_card_outlined : Icons.all_inclusive,
        title: on ? 'Office-SIM tracking on' : 'Tracking all SIMs',
        message: on
            ? 'Each agent tracks only their chosen office SIM. Personal-SIM calls never leave the device.'
            : 'Every SIM is tracked, as before. Turn this on to let agents track only their office SIM.',
        color: on
            ? context.anv.colors.statusSuccessFg
            : context.anv.colors.actionPrimaryBg,
      ),
      if (regulated) ...[
        const SizedBox(height: AppSpacing.md),
        _disclosureStatusPanel(
          icon: Icons.warning_amber_rounded,
          title: 'Regulated industry',
          message:
              'Business calls made on a personal SIM will NOT be captured. If you are required to record every business call, keep this off.',
          color: context.anv.colors.statusWarningFg,
        ),
      ],
      const SizedBox(height: AppSpacing.md),
      _switchTile(
        value: on,
        title: 'Track only the office SIM',
        subtitle: 'Agents pick one SIM; only its calls and recordings sync.',
        onChanged: (v) => setState(() => _officeFilteringEnabled = v),
      ),
      const SizedBox(height: AppSpacing.lg),
      AppButton(
        label: _savingOfficeToggle ? 'Saving…' : 'Save',
        icon: Icons.save_outlined,
        fullWidth: true,
        loading: _savingOfficeToggle,
        onPressed: _saveOfficeToggle,
      ),
    ];
    return _card(
      title: 'Office-SIM call tracking',
      subtitle: 'Track only each agent’s chosen office SIM.',
      icon: Icons.sim_card_outlined,
      children: children,
    );
  }

  Future<void> _saveOfficeToggle() async {
    if (_savingOfficeToggle) return;
    setState(() => _savingOfficeToggle = true);
    try {
      final t = await context.runLoading(
        () => context.read<SettingsApi>().updateTenant(
          officeSimFilteringEnabled: _officeFilteringEnabled,
        ),
      );
      if (!mounted) return;
      setState(() {
        _tenant = t;
        _officeFilteringEnabled = t.officeSimFilteringEnabled;
        _savingOfficeToggle = false;
      });
      AppSnack.success(context, 'Saved.', title: 'Office-SIM tracking');
    } catch (_) {
      if (!mounted) return;
      setState(() => _savingOfficeToggle = false);
      AppSnack.error(context, 'Could not save. Please try again.');
    }
  }

  /// Owner-only card: hide the HR module (attendance / leave / payroll / HR config /
  /// HR reports) from the OWNER's own navigation. Nothing is deleted or switched off —
  /// staff, admins and managers keep every HR screen; the switch saves immediately.
  Widget _ownerMenuCard() {
    return _card(
      title: 'My menu',
      subtitle: 'Choose what you see in your own menu.',
      icon: Icons.menu_open_rounded,
      children: [
        _switchTile(
          value: _hrHiddenForOwner,
          title: 'Hide the HR section',
          subtitle:
              'Hides attendance, leave, payroll and HR reports from your menu only. '
              'Your team keeps punching in and applying for leave as usual. '
              'Live Tracking, Assets and Employees stay visible.',
          onChanged: _saveHrHidden,
        ),
      ],
    );
  }

  /// Admin-tier card: who receives the new leads from each source (website, Facebook,
  /// WhatsApp…). The rules themselves live in a side sheet; a source with no rule keeps the
  /// normal automatic assignment.
  Widget _leadRoutingCard() {
    return _card(
      title: 'Lead routing',
      subtitle:
          'Send the new leads from a source — your website, Facebook, WhatsApp — '
          'only to the team members you choose.',
      icon: Icons.alt_route_rounded,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: AppButton(
            key: const ValueKey('settings-lead-routing-rules'),
            label: 'Lead routing rules',
            icon: Icons.alt_route_rounded,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: () => showLeadRoutingRulesSheet(context),
          ),
        ),
      ],
    );
  }

  Future<void> _saveHrHidden(bool hidden) async {
    if (_savingHrHidden) return;
    final appState = context.read<AppState>();
    final api = context.read<SettingsApi>();
    setState(() {
      _savingHrHidden = true;
      _hrHiddenForOwner = hidden;
    });
    try {
      final t = await context.runLoading(
        () => api.updateTenant(hrHiddenForOwner: hidden),
      );
      // App-wide: the rail, bottom nav, landing and route guard follow at once.
      appState.setOwnerHrHidden(t.hrHiddenForOwner);
      if (!mounted) return;
      setState(() {
        _tenant = t;
        _hrHiddenForOwner = t.hrHiddenForOwner;
        _savingHrHidden = false;
      });
      AppSnack.success(
        context,
        t.hrHiddenForOwner
            ? 'The HR section is hidden from your menu.'
            : 'The HR section is back in your menu.',
        title: 'My menu',
      );
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _hrHiddenForOwner = !hidden;
        _savingHrHidden = false;
      });
      AppSnack.error(context, 'Could not save. Please try again.');
    }
  }

  // ── shared bits ──────────────────────────────────────────────────────────────
  // A compact tinted icon badge for list-tile leadings — mirrors the polished card-header
  // badge (38px) at a denser 34px, so every settings row reads as one professional system
  // (no bare, inconsistent leading glyphs).
  Widget _tileBadge(Widget glyph, Color tint) => Container(
    width: 34,
    height: 34,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: tint.withValues(alpha: 0.10),
      borderRadius: BorderRadius.circular(AppRadius.md),
      border: Border.all(color: tint.withValues(alpha: 0.12)),
    ),
    child: glyph,
  );

  /// A tappable nav row inside a settings card. The hover/press ink is now a
  /// SOFT, ROUNDED, theme-aware highlight (was a sharp full-bleed `ListTile`
  /// rectangle that read like a stray shadow). Sits inset from the card edges via
  /// the card's own body padding, with the ink rounded to [AppRadius.md].
  Widget _navTile({
    Widget? leading,
    required String title,
    String? subtitle,
    required VoidCallback onTap,
  }) {
    final colors = context.colors;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(AppRadius.md),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(AppRadius.md),
        hoverColor: colors.surfaceMuted,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 10,
          ),
          child: Row(
            children: [
              if (leading != null) ...[
                leading,
                const SizedBox(width: AppSpacing.md),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    if (subtitle != null) ...[
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        style: TextStyle(
                          color: colors.textSecondary,
                          fontSize: 12.5,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              Icon(
                Icons.chevron_right_rounded,
                color: colors.textSecondary,
                size: 20,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _card({
    required String title,
    required IconData icon,
    required List<Widget> children,
    String? subtitle,
  }) {
    return Container(
      decoration: BoxDecoration(
        color: context.anv.colors.bgSurface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: context.anv.colors.borderSubtle),
        boxShadow: context.colors.isDark ? null : AppShadow.sm,
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.xl,
              AppSpacing.xl,
              AppSpacing.xl,
              AppSpacing.lg,
            ),
            child: Row(
              children: [
                Container(
                  width: 38,
                  height: 38,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: context.anv.colors.actionPrimaryBg.withValues(
                      alpha: 0.10,
                    ),
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(
                      color: context.anv.colors.actionPrimaryBg.withValues(
                        alpha: 0.12,
                      ),
                    ),
                  ),
                  child: Icon(
                    icon,
                    size: 20,
                    color: context.anv.colors.actionPrimaryBg,
                  ),
                ),
                const SizedBox(width: AppSpacing.md),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: context.anv.colors.textPrimary,
                          fontSize: 15,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0,
                        ),
                      ),
                      if (subtitle != null) ...[
                        const SizedBox(height: 2),
                        Text(
                          subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: context.anv.colors.textSecondary,
                            fontSize: 12.5,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
          Divider(height: 1, color: context.anv.colors.borderSubtle),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: children,
            ),
          ),
        ],
      ),
    );
  }

  Widget _readOnlyRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.md),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: context.anv.colors.textTertiary),
          const SizedBox(width: AppSpacing.sm),
          SizedBox(
            width: 92,
            child: Text(
              label,
              style: TextStyle(
                color: context.anv.colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: context.anv.colors.textPrimary,
                fontSize: 13.5,
                fontWeight: FontWeight.w500,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _errorState(String message) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(AppSpacing.xxl),
      children: [
        const SizedBox(height: 40),
        Icon(
          Icons.cloud_off_rounded,
          size: 56,
          color: context.anv.colors.statusDangerFg,
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          message,
          textAlign: TextAlign.center,
          style: TextStyle(color: context.anv.colors.textPrimary, height: 1.4),
        ),
        const SizedBox(height: AppSpacing.xl),
        Center(
          child: AppButton(
            label: 'Retry',
            icon: Icons.refresh_rounded,
            onPressed: _fetch,
            keepLabelOnMobile: true,
          ),
        ),
      ],
    );
  }

  static String _workingDaysLabel(Set<int> days) {
    if (days.isEmpty) return 'None set';
    final sorted = days.toList()..sort();
    return sorted.map((d) => _dayFull[d].substring(0, 3)).join(', ');
  }

  static String _titleCase(String s) => s
      .split(RegExp(r'[\s_]+'))
      .where((w) => w.isNotEmpty)
      .map((w) => w[0].toUpperCase() + w.substring(1))
      .join(' ');
}

class _AccessBadge extends StatelessWidget {
  const _AccessBadge({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return LiquidGlassPill(
      label: label,
      accent: context.anv.colors.statusSuccessFg,
      ink: context.anv.colors.statusSuccessFg,
      height: 30,
      horizontalPadding: 11,
      fontSize: 11.5,
    );
  }
}

/// A toggleable day pill for the working-days editor.
class _DayChip extends StatelessWidget {
  const _DayChip({
    required this.label,
    required this.tooltip,
    required this.selected,
    required this.onTap,
  });
  final String label;
  final String tooltip;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(AppRadius.md),
          child: AnimatedContainer(
            duration: AppDuration.hover,
            width: 44,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: selected
                  ? context.anv.colors.actionPrimaryBg.withValues(
                      alpha: context.colors.isDark ? 0.20 : 0.12,
                    )
                  : context.anv.colors.bgSunken,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(
                color: selected
                    ? context.anv.colors.actionPrimaryBg.withValues(alpha: 0.20)
                    : context.anv.colors.borderSubtle,
              ),
            ),
            child: Text(
              label,
              style: TextStyle(
                color: selected
                    ? (context.colors.isDark
                          ? Color.lerp(
                              context.anv.colors.actionPrimaryBg,
                              Colors.white,
                              0.45,
                            )!
                          : context.anv.colors.actionPrimaryBg)
                    : context.anv.colors.textSecondary,
                fontWeight: FontWeight.w700,
                fontSize: 13,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
