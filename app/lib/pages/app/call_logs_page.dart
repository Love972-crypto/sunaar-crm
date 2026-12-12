import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/auto_refresh.dart';
import '../../core/date_format.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/call_log_entry.dart';
import '../../models/device_call_log.dart';
import '../../models/tenant_settings.dart';
import '../../services/call_audio_player.dart';
import '../../services/call_log_api.dart';
import '../../services/call_log_bridge.dart';
import '../../services/office_sim_pref.dart';
import '../../services/call_sync_api.dart';
import '../../services/customer_api.dart';
import '../../services/settings_api.dart';
import '../../state/app_state.dart';
import '../../state/loading_controller.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_paged_data_table.dart';
import '../../widgets/app_searchable_select.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/brand_date_range_picker.dart';
import '../../widgets/device_sync_setup.dart';
import '../../widgets/empty_state.dart';
import '../../widgets/filter_bar.dart';
import '../../widgets/filter_toolbar.dart';
import '../../widgets/in_memory_windowed_list.dart';
import '../../widgets/office_sim_sheet.dart';
import '../../widgets/paged_list_view.dart';
import '../../widgets/stat_grid.dart';
import '../../widgets/stage_chip.dart';
import 'app_shell.dart';
import 'sheets.dart';

enum _CallFilter {
  all,
  incoming,
  outgoing,
  missed,
  rejected,
  blocked,
  voicemail,
  unknown,
}

// (23-Jul-2026) The page is DAY-scoped: one selected IST day (default today) owns the whole
// list/KPI view via the header date pill, replacing the old _CallDateFilter range options.

enum _CallDurationFilter {
  all,
  zero,
  under30,
  thirtySecondsToTwoMinutes,
  twoMinutesPlus,
}

enum _CallRecordingFilter { all, recorded, none }

enum _CallLeadFilter { all, linked, notLinked, unavailable }

/// Backlog size + age at which the failure-driven "enable Auto-start" hint becomes worth showing.
/// Tuned conservatively (validate on a real at-risk OEM before tightening): the background worker
/// cycles every ~15 min, so an unsynced call older than [kBgHintStaleCallAge] means background sync
/// has been dead for hours — not just a fresh burst that this app-open's foreground sync will clear.
const int kBgHintMinBacklog = 5;
const Duration kBgHintStaleCallAge = Duration(hours: 3);

/// Pure decision for the Call-logs background-sync hint, split out so it is unit-testable without
/// the widget (and without a real device). Shows only for an established user (has prior sync
/// history) on an at-risk device (no Auto-start / restricted battery) with a *stale* backlog:
/// at least [kBgHintMinBacklog] unsynced calls AND at least one older than [kBgHintStaleCallAge].
/// A recent burst of calls alone never triggers it — foreground-on-resume sync handles those.
@visibleForTesting
bool backgroundSyncHintDue({
  required bool dismissed,
  required bool canReadCalls,
  required bool atRisk,
  required bool hasSyncHistory,
  required List<int> dueCallDateMs,
  required DateTime now,
}) {
  if (dismissed || !canReadCalls || !atRisk || !hasSyncHistory) return false;
  if (dueCallDateMs.length < kBgHintMinBacklog) return false;
  final cutoffMs = now.subtract(kBgHintStaleCallAge).millisecondsSinceEpoch;
  return dueCallDateMs.any((ms) => ms <= cutoffMs);
}

/// Device-call ids for genuine missed-LIKE calls that still need a callback.
///
/// Missed-like = missed / rejected / voicemail — the same set the server report buckets under
/// "Missed" (owner rule 2026-07-22: "rejected ka bhi same miss call jaisa"). A row is resolved
/// only when the same device user has a LATER connected incoming or outgoing call to the same
/// normalized, dialable number on the same IST day. Blank/private numbers never resolve one
/// another. The audit row remains visible; callers use this set only for the Missed KPI so the
/// local page agrees with the server report contract.
@visibleForTesting
Set<String> unresolvedLocalMissedDeviceIds(Iterable<DeviceCallLog> calls) {
  final callList = calls.toList(growable: false);
  final latestConnected = <String, DateTime>{};

  for (final call in callList) {
    if (call.durationSeconds <= 0 || !_isRecordableDeviceCallType(call.type)) {
      continue;
    }
    final number = _normalizedCallbackNumber(call.number);
    if (number == null) continue;
    final key = '$number|${_istDayKey(call.date)}';
    final current = latestConnected[key];
    if (current == null || call.date.isAfter(current)) {
      latestConnected[key] = call.date;
    }
  }

  return {
    for (final call in callList)
      if (_isMissedLikeDeviceCallType(call.type) &&
          _isUnresolvedLocalMiss(call, latestConnected))
        call.deviceCallId,
  };
}

bool _isRecordableDeviceCallType(DeviceCallType type) =>
    type == DeviceCallType.incoming || type == DeviceCallType.outgoing;

/// The server report's missed bucket: missed / rejected / voicemail (blocked is
/// its own bucket there and never missed-like).
bool _isMissedLikeDeviceCallType(DeviceCallType type) =>
    type == DeviceCallType.missed ||
    type == DeviceCallType.rejected ||
    type == DeviceCallType.voicemail;

bool _isUnresolvedLocalMiss(
  DeviceCallLog missed,
  Map<String, DateTime> latestConnected,
) {
  final number = _normalizedCallbackNumber(missed.number);
  if (number == null) return true;
  final callback = latestConnected['$number|${_istDayKey(missed.date)}'];
  return callback == null || !callback.isAfter(missed.date);
}

String _istDayKey(DateTime value) {
  final ist = value.toUtc().add(const Duration(hours: 5, minutes: 30));
  return '${ist.year.toString().padLeft(4, '0')}-'
      '${ist.month.toString().padLeft(2, '0')}-'
      '${ist.day.toString().padLeft(2, '0')}';
}

String? _normalizedCallbackNumber(String raw) {
  final trimmed = raw.trim().toLowerCase();
  if (trimmed.isEmpty ||
      const {
        '-1',
        '-2',
        '-3',
        'private',
        'unknown',
        'blocked',
        'unavailable',
      }.contains(trimmed)) {
    return null;
  }
  final digits = trimmed.replaceAll(RegExp(r'\D+'), '');
  // One/two-digit Android presentation codes are not real counterpart numbers.
  if (digits.length < 3) return null;
  if (digits.length == 10 && RegExp(r'^[6-9]').hasMatch(digits)) {
    return '+91$digits';
  }
  if (digits.length == 11 &&
      digits.startsWith('0') &&
      RegExp(r'^[6-9]').hasMatch(digits.substring(1))) {
    return '+91${digits.substring(1)}';
  }
  if (digits.length == 12 &&
      digits.startsWith('91') &&
      RegExp(r'^[6-9]').hasMatch(digits.substring(2))) {
    return '+$digits';
  }
  return trimmed.startsWith('+') ? '+$digits' : digits;
}

/// Test handle for the page's Top bar block — the node that carries
/// `context.callHeaderPadding` (`D-400`, frame `76:237`). Keyed so the banded
/// gutter can be asserted without matching on layout-internal widget types.
const Key callLogsHeaderKey = ValueKey<String>('call-logs-header');

class CallLogsPage extends StatefulWidget {
  const CallLogsPage({
    super.key,
    this.service,
    this.syncApi,
    this.settingsApi,
    this.officeSimPref,
    this.customerApi,
    this.reportApi,
    this.audioFactory,
  });

  final CallLogBridge? service;
  final CallSyncApi? syncApi;
  final SettingsApi? settingsApi;
  final OfficeSimPref? officeSimPref;
  final CustomerApi? customerApi;

  /// Injectable for tests — the agent's own server call history for the selected day
  /// (`/v1/calls/report`, self-scoped). Defaults to the app-wide provider.
  final CallLogApi? reportApi;

  /// Injectable for tests — the real just_audio plugin throws off-device. Defaults to
  /// [JustAudioCallPlayer]. Used to play the agent's own LOCAL recording file from this page.
  final CallAudioHandle Function()? audioFactory;

  @override
  State<CallLogsPage> createState() => _CallLogsPageState();
}

class _CallLogsPageState extends State<CallLogsPage>
    with WidgetsBindingObserver, AutoRefreshMixin {
  final _search = TextEditingController();
  final _compactController = InMemoryWindowController();

  bool _loading = true;
  bool _refreshInFlight = false;
  String? _error;
  String? _syncError;
  String? _settingsError;
  TenantSettings? _tenantSettings;
  // Office-SIM-only call tracking: the resolved state for the latest read. Drives the
  // pause-on-absent guard so a manual sync never reads/shows/uploads a personal-SIM call.
  OfficeSimResolution? _officeState;
  // Active SIMs captured on the latest read, ONLY when a pick is needed (drives the picker +
  // the auto-prompt). Empty otherwise.
  List<SimInfo> _officeSims = const [];
  // Auto-open the office-SIM picker at most once per session for a never-picked dual-SIM agent,
  // so we ask which SIM to track instead of silently syncing nothing. The banner stays for re-entry.
  bool _officeSimPromptShown = false;
  bool _promptOfficeSimAfterRefresh = false;
  CallLogPermissionStatus? _status;
  List<DeviceCallLog> _calls = const [];
  // Part B — dialed numbers that are already a lead/customer, keyed by the raw call
  // number (POST /v1/customers/lookup-phones). Drives the per-call "Lead" badge vs the
  // "Add as lead" action. Best-effort: empty until the lookup lands / on any error.
  Map<String, LeadPhoneMatch> _leadMatches = const {};

  // device_call_ids the SERVER holds an active recording for (2026-07-22). The Recordings
  // KPI unions these with local scanner matches so the phone reports what Anvatrix actually
  // HAS — a degraded on-device scan (permission, folder re-pick, budget) can no longer show
  // "Recordings 0" while the web report is already playing the same agent's files.
  Set<String> _serverRecordedIds = const {};
  _CallFilter _filter = _CallFilter.all;
  // Day scope (23-Jul-2026, owner spec): the list shows exactly ONE calendar day — default
  // today — picked via the header date pill. Older days pull the agent's own SERVER history
  // (/v1/calls/report, self-scoped) and merge it under the device rows so a reinstall / new
  // phone / beyond-scan-window day is never blank.
  DateTime _selectedDay = DateTime.now();
  List<DeviceCallLog> _serverDayCalls = const [];
  int _serverDayGeneration = 0;
  bool _serverDayLoading = false;
  bool _serverDayFailed = false;

  /// The agent's earliest server-synced call (from /sync-status) — cached so the server-day
  /// merge can complete the reinstall heal when it finds a same-device witness.
  DateTime? _serverFirstCallAt;
  _CallDurationFilter _durationFilter = _CallDurationFilter.all;
  _CallRecordingFilter _recordingFilter = _CallRecordingFilter.all;
  _CallLeadFilter _leadFilter = _CallLeadFilter.all;
  String _query = '';
  bool _syncing = false;
  CallSyncSnapshot _syncSnapshot = CallSyncSnapshot.empty;
  // Install-date cutoff (epoch ms): on a fresh install, calls before this are pre-install history
  // and are never synced to the CRM. 0 = no cutoff. Resolved in [_loadSyncSnapshot].
  int _installCutoffMs = 0;
  Timer? _retryTimer;
  DateTime? _lastLoadedAt;
  // Session-only dismiss for the failure-driven background-sync hint (Phase 4). Re-evaluates on the
  // next app launch — a persisted "never show" would hide a genuinely worsening backlog.
  bool _bgHintDismissed = false;
  // DPDP §10.4 — device_call_ids the agent has attested the recording-disclosure for. Loaded from
  // the local attestation store so the recording rows + paused banner can render the attested vs
  // needs-attestation state synchronously; refreshed after each attestation.
  Set<String> _attestedDeviceCallIds = {};
  bool _savingAttestation = false;
  // The recording-disclosure preamble is collapsed by default so the reminder stays a slim strip
  // (it used to render the full preamble inline, eating a third of a phone screen). Expanding keeps
  // the wording one tap away for the agent to read to the customer mid-call.
  bool _disclosureExpanded = false;

  // ── Local recording playback (the agent's own un-uploaded OEM file on THIS device) ──────────
  // Created lazily on the first Play tap (just_audio throws off-device, so tests that never tap
  // play never instantiate it). One handle → at most one recording plays at a time.
  CallAudioHandle? _recPlayer;
  StreamSubscription<CallPlayerState>? _recStateSub;
  StreamSubscription<Duration>? _recPosSub;
  StreamSubscription<Duration?>? _recDurSub;
  String? _activeRecId; // deviceCallId of the call whose recording is loaded
  CallPlayerState _recState = CallPlayerState.idle;
  Duration _recPos = Duration.zero;
  Duration _recDur = Duration.zero;
  bool _recLoading = false;
  String? _recErrorId;

  CallLogBridge get _service => widget.service ?? context.read<CallLogBridge>();
  CallSyncApi get _syncApi => widget.syncApi ?? context.read<CallSyncApi>();
  SettingsApi get _settingsApi =>
      widget.settingsApi ?? context.read<SettingsApi>();
  OfficeSimPref get _officeSimPref =>
      widget.officeSimPref ?? context.read<OfficeSimPref>();
  CustomerApi get _customerApi =>
      widget.customerApi ?? context.read<CustomerApi>();

  String? _syncSessionKey(AppState appState) {
    final user = appState.currentUser;
    return user == null ? null : '${user.tenantId}:${user.id}';
  }

  // Full-width, left-aligned 24px gutters (no centred cap) so the page matches the
  // manager Call report and the rest of the app — was capped/centred at 1180.
  static const double _maxContentWidth = double.infinity;
  static const Duration _maxDeviceClockSkew = Duration(minutes: 5);
  static const Duration _syncOverlapWindow = Duration(days: 7);

  @override
  void initState() {
    super.initState();
    startAutoRefresh();
    _load();
    _loadSyncSnapshot();
    _loadTenantSettings();
    _loadAttestations();
  }

  @override
  void dispose() {
    stopAutoRefresh();
    _retryTimer?.cancel();
    _recStateSub?.cancel();
    _recPosSub?.cancel();
    _recDurSub?.cancel();
    _recPlayer?.dispose();
    _search.dispose();
    _compactController.dispose();
    super.dispose();
  }

  @override
  Duration get autoRefreshInterval => const Duration(seconds: 30);

  @override
  Future<void> onAutoRefresh() async {
    // On resume, CallSyncScheduler (wired in main.dart) does the actual foreground sync
    // app-wide; here we only REFRESH what the open page DISPLAYS — the snapshot (pending
    // count, last-synced) and the device call list.
    final promptOfficeSim = _promptOfficeSimAfterRefresh;
    _promptOfficeSimAfterRefresh = false;
    unawaited(_loadSyncSnapshot());
    await _load(silent: true, allowAutoPrompt: false);
    if (promptOfficeSim && mounted) _maybePromptOfficeSim();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _officeSimPromptShown = false;
      _promptOfficeSimAfterRefresh = true;
    }
    // AutoRefreshMixin owns the single resume refresh. Calling _load() again here used to bypass
    // its in-flight guard and launch two expensive six-month call/recording scans in parallel.
    super.didChangeAppLifecycleState(state);
  }

  /// Device rows + server-history rows for the selected day, newest first. Server rows are
  /// deduped against the device by device_call_id at fetch time AND here (the device list can
  /// refresh after the server fetch), so one call never renders twice.
  List<DeviceCallLog> get _mergedCalls {
    if (_serverDayCalls.isEmpty) return _calls;
    final localIds = {for (final c in _calls) c.deviceCallId};
    final merged = [
      ..._calls,
      ..._serverDayCalls.where((c) => !localIds.contains(c.deviceCallId)),
    ]..sort((a, b) => b.dateMs.compareTo(a.dateMs));
    return merged;
  }

  bool _onSelectedDay(DeviceCallLog call) {
    final local = call.date.toLocal();
    return local.year == _selectedDay.year &&
        local.month == _selectedDay.month &&
        local.day == _selectedDay.day;
  }

  List<DeviceCallLog> get _filteredCalls {
    final q = _query.trim().toLowerCase();
    return _mergedCalls.where((call) {
      // Start the visible history on the app-install day (mirrors the sync cutoff in
      // [_callsDueForSync]): on a fresh install pre-install device calls are never shown or
      // counted in the stats; an existing agent (cutoff == 0) keeps their full synced history.
      // Server-history rows are exempt — they are already-synced work data by definition.
      if (!call.isServerHistory &&
          _installCutoffMs > 0 &&
          call.dateMs < _installCutoffMs) {
        return false;
      }
      if (!_onSelectedDay(call)) return false;
      final typeOk = switch (_filter) {
        _CallFilter.all => true,
        _CallFilter.incoming => call.type == DeviceCallType.incoming,
        _CallFilter.outgoing => call.type == DeviceCallType.outgoing,
        _CallFilter.missed => call.type == DeviceCallType.missed,
        _CallFilter.rejected => call.type == DeviceCallType.rejected,
        _CallFilter.blocked => call.type == DeviceCallType.blocked,
        _CallFilter.voicemail => call.type == DeviceCallType.voicemail,
        _CallFilter.unknown => call.type == DeviceCallType.unknown,
      };
      if (!typeOk) return false;
      final durationOk = switch (_durationFilter) {
        _CallDurationFilter.all => true,
        _CallDurationFilter.zero => call.durationSeconds <= 0,
        _CallDurationFilter.under30 =>
          call.durationSeconds > 0 && call.durationSeconds < 30,
        _CallDurationFilter.thirtySecondsToTwoMinutes =>
          call.durationSeconds >= 30 && call.durationSeconds < 120,
        _CallDurationFilter.twoMinutesPlus => call.durationSeconds >= 120,
      };
      if (!durationOk) return false;
      final recordingOk = switch (_recordingFilter) {
        _CallRecordingFilter.all => true,
        _CallRecordingFilter.recorded =>
          call.recording != null || call.hasServerRecording,
        _CallRecordingFilter.none =>
          call.recording == null && !call.hasServerRecording,
      };
      if (!recordingOk) return false;
      final number = call.number.trim();
      final leadMatch = number.isEmpty ? null : _leadMatches[number];
      final leadOk = switch (_leadFilter) {
        _CallLeadFilter.all => true,
        _CallLeadFilter.linked => leadMatch != null,
        _CallLeadFilter.notLinked => number.isNotEmpty && leadMatch == null,
        _CallLeadFilter.unavailable => number.isEmpty,
      };
      if (!leadOk) return false;
      if (q.isEmpty) return true;
      final contact = _contactLabel(call).toLowerCase();
      final displayNumber = call.number.isEmpty
          ? 'private or unavailable'
          : call.number.toLowerCase();
      final recording = call.recording;
      return call.number.toLowerCase().contains(q) ||
          contact.contains(q) ||
          displayNumber.contains(q) ||
          call.typeLabel.toLowerCase().contains(q) ||
          (recording != null &&
              (recording.fileName.toLowerCase().contains(q) ||
                  recording.counterpartNumber.toLowerCase().contains(q) ||
                  recording.mimeType.toLowerCase().contains(q)));
    }).toList();
  }

  List<DeviceCallLog> get _callsDueForSync {
    // Combine BOTH dedup gates. The synced-id set is capped at 5000 (call_sync_api), so once
    // it overflows the OLDEST ids drop — but those old calls are below the high-water mark,
    // so the high-water gate still excludes them. Using the set ALONE (the old behaviour)
    // made dropped-old calls re-appear as "due" forever → a re-send storm.
    final synced = _syncSnapshot.syncedDeviceCallIds.toSet();
    final uploadedRecordings = _syncSnapshot.uploadedRecordingDeviceIds.toSet();
    final highWater = _syncSnapshot.highWaterDateMs;
    final floor = highWater == null
        ? null
        : highWater - _syncOverlapWindow.inMilliseconds;
    return _calls.where((call) {
      // Pre-install history is NEVER uploaded (checked FIRST so it overrides even the recording
      // re-offer below — a pre-install recording must not sync either).
      if (_installCutoffMs > 0 && call.dateMs < _installCutoffMs) return false;
      // Always (re-)offer a call whose MATCHED recording hasn't been uploaded yet — even when
      // the call metadata already synced. OEM call-recorders finalise the audio file seconds-to-
      // minutes AFTER the call ends, so a call routinely syncs (entering the synced-id set)
      // BEFORE its recording is matched. Without this bypass, that later-matched recording would
      // never be re-sent → never offered by /sync → never uploaded (silent recording loss).
      // The server re-dedupes the metadata and skips already-active recordings, so the re-send is
      // cheap; `uploadedRecordingDeviceIds` stops it once the upload lands.
      final hasPendingRecording =
          _isRecordableDeviceCallType(call.type) &&
          call.recording != null &&
          !uploadedRecordings.contains(call.deviceCallId);
      if (hasPendingRecording) return true;
      if (synced.contains(call.deviceCallId)) return false;
      if (floor != null && call.dateMs <= floor) return false;
      return true;
    }).toList();
  }

  int get _pendingSyncCount => _callsDueForSync.length;

  bool get _hasActiveFilters =>
      _query.trim().isNotEmpty ||
      _filter != _CallFilter.all ||
      _durationFilter != _CallDurationFilter.all ||
      _recordingFilter != _CallRecordingFilter.all ||
      _leadFilter != _CallLeadFilter.all;

  /// Reads device calls THROUGH the office-SIM gate. The native layer drops every
  /// non-office SIM's calls (incl. their recordings) before scanning, and a paused state
  /// (office SIM removed, or never picked) returns NO calls — so nothing personal is ever
  /// shown, counted as pending, or synced from this page. Sets [_officeState] for the UI.
  Future<List<DeviceCallLog>> _readOfficeCalls(
    CallLogPermissionStatus status,
  ) async {
    if (!status.canReadCalls) return const [];
    final gate = OfficeSimGate(_service, _officeSimPref);
    // Resolve filtering against the REAL tenant setting, not the default — fetch it now if
    // the separate _loadTenantSettings() hasn't landed yet, otherwise a first load could
    // briefly default to "filtering on" and show nothing.
    var tenant = _tenantSettings;
    if (tenant == null) {
      try {
        tenant = await _settingsApi.getTenant();
        _tenantSettings = tenant;
      } catch (_) {
        // Leave null; the default below stays privacy-safe (filtering treated as on).
      }
    }
    final filteringEnabled = tenant?.officeSimFilteringEnabled ?? true;
    final hasHistory =
        _syncSnapshot.lastSuccessAt != null ||
        _syncSnapshot.highWaterDateMs != null ||
        _syncSnapshot.syncedDeviceCallIds.isNotEmpty;
    final office = await gate.resolve(
      filteringEnabled: filteringEnabled,
      phoneStateGranted: status.phoneStateGranted,
      hasSyncHistory: hasHistory,
    );
    _officeState = office;
    // Remember the active SIMs only when a pick is needed — feeds the banner button + auto-prompt.
    // (One cheap native re-read on the needsPicker path; cleared otherwise so a resolved state
    // never leaves a stale picker list behind.)
    if (office.state.needsPicker) {
      try {
        _officeSims = await _service.listSims();
      } catch (_) {
        _officeSims = const [];
      }
    } else {
      _officeSims = const [];
    }
    if (!office.state.canSync) return const [];
    final calls = await _service.getRecentCalls(
      officeSubscriptionId: office.officeSubscriptionId,
    );
    return gate.filterToOffice(calls, office.officeSubscriptionId);
  }

  /// First time this session we resolve a "never picked" state on a multi-SIM phone, auto-open
  /// the picker so the agent is actually asked which SIM to track. Only the never-picked states
  /// auto-open — [OfficeSimState.selectedAbsent] shows the banner instead, since its real fix is
  /// re-inserting the SIM, not popping a picker over it. The persistent banner covers re-entry.
  void _maybePromptOfficeSim() {
    if (_officeSimPromptShown) return;
    if (!(_officeState?.state.needsAutoPick ?? false) ||
        _officeSims.length < 2) {
      return;
    }
    _officeSimPromptShown = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _pickOfficeSim();
    });
  }

  /// Opens the shared office-SIM picker (see [pickAndSaveOfficeSim]), then re-reads — so the
  /// chosen SIM's calls load and sync un-pauses immediately. The pick + persist + backend mirror
  /// is shared with the Settings "Office SIM" row so the two never diverge.
  Future<void> _pickOfficeSim() async {
    final selection = await pickAndSaveOfficeSim(
      context: context,
      bridge: _service,
      pref: _officeSimPref,
      settingsApi: _settingsApi,
      fallbackSims: _officeSims,
    );
    if (selection == null) {
      // Dismissed without picking (or no SIMs) → re-arm the auto-prompt so a never-picked agent
      // is asked again on the next load/resume, rather than being left with only the banner.
      _officeSimPromptShown = false;
      return;
    }
    if (!mounted) return;
    AppSnack.success(context, selection.label, title: 'Office SIM set');
    await _load();
  }

  /// Non-dismissible prompt shown on the Call-logs page when the agent must pick an office SIM
  /// (a multi-SIM phone with no pick yet, or the chosen SIM is currently absent). Without a pick
  /// the gate pauses and nothing syncs — this banner is the visible, actionable call-to-action
  /// that replaces that silent pause. Returns null when no pick is needed.
  Widget? _officeSimBanner() {
    if (!(_status?.canReadCalls ?? false)) return null;
    final state = _officeState?.state;
    if (state == null || !state.needsPicker) return null;

    final colors = context.colors;
    const accent = AppColors.warning;
    final label = _officeState?.label;
    final (String title, String message, String action) = switch (state) {
      OfficeSimState.selectedAbsent => (
        'Office SIM not found',
        label != null
            ? 'Your office SIM ($label) isn’t in this phone right now. Re-insert it, or pick a different SIM to track.'
            : 'Your office SIM isn’t in this phone right now. Re-insert it, or pick a different SIM to track.',
        'Pick a SIM',
      ),
      OfficeSimState.unsetLegacy => (
        'Pick your office SIM',
        'You’ve been tracking every SIM on this phone. Choose the one office SIM to track — personal-SIM calls will stop syncing.',
        'Choose SIM',
      ),
      _ => (
        'Choose your office SIM',
        'This phone has more than one SIM. Pick which SIM’s calls are tracked — only that SIM syncs; personal-SIM calls stay on your phone.',
        'Choose SIM',
      ),
    };

    return Container(
      key: const ValueKey('office-sim-banner'),
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: accent.withValues(alpha: 0.26)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 720;
          final content = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: accent.withValues(alpha: 0.18)),
                ),
                child: const Icon(
                  Icons.sim_card_outlined,
                  color: AppColors.tertiaryInk,
                  size: 20,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      message,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final button = AppButton(
            key: const ValueKey('office-sim-banner-button'),
            label: action,
            icon: Icons.sim_card_outlined,
            keepLabelOnMobile: true,
            onPressed: _pickOfficeSim,
          );
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                content,
                const SizedBox(height: AppSpacing.md),
                button,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: content),
              const SizedBox(width: AppSpacing.md),
              button,
            ],
          );
        },
      ),
    );
  }

  Future<void> _load({bool silent = false, bool allowAutoPrompt = true}) async {
    if (silent && (_refreshInFlight || _loading)) return;
    _compactController.reset();
    if (silent) {
      _refreshInFlight = true;
    } else {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    CallLogPermissionStatus? status;
    try {
      status = await _service.permissionStatus();
      final loadedStatus = status;
      final calls = loadedStatus.canReadCalls
          ? await _readOfficeCalls(loadedStatus)
          : const <DeviceCallLog>[];
      if (!mounted) return;
      setState(() {
        _status = loadedStatus;
        _calls = calls;
        _error = null;
        _loading = false;
        _refreshInFlight = false;
        _lastLoadedAt = DateTime.now();
      });
      // Best-effort, non-blocking: annotate which dialed numbers are already leads so
      // each tile can show a "Lead" badge vs an "Add as lead" action.
      // ignore: unawaited_futures
      _refreshLeadMatches();
      // ignore: unawaited_futures
      _refreshServerRecordings();
      // ignore: unawaited_futures
      _refreshServerDay();
      // Ask a never-picked dual-SIM agent which SIM to track (once per session). Without this
      // the gate just pauses and nothing syncs — the original "no SIM popup" report.
      if (allowAutoPrompt) _maybePromptOfficeSim();
    } on PlatformException catch (e) {
      if (!mounted) return;
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _error = e.code == 'permission_denied'
            ? 'Call log permission is required before this device can show calls.'
            : 'Could not read calls from this device.';
        _status = status;
        _calls = const [];
        _loading = false;
        _refreshInFlight = false;
      });
    } catch (_) {
      if (!mounted) return;
      if (silent) {
        setState(() => _refreshInFlight = false);
        return;
      }
      setState(() {
        _error = 'Could not read calls from this device.';
        _status = status;
        _calls = const [];
        _loading = false;
        _refreshInFlight = false;
      });
    }
  }

  /// Part B — ask the backend which dialed numbers are already a lead/customer so the
  /// list can flag them (and offer "Add as lead" for the rest). Best-effort: never
  /// blocks the call list; any error leaves the map empty (everything shows "Add as
  /// lead", and the dedup-by-phone backend still prevents duplicates on tap).
  Future<void> _refreshLeadMatches() async {
    // Merged feed (device + server-history) so a reinstall day's server-only rows still show
    // honest Lead/Not-linked badges — server numbers are E.164 and lookupPhones normalizes
    // server-side, so they key back exactly to call.number.
    final numbers = _mergedCalls
        .map((c) => c.number.trim())
        .where((n) => n.isNotEmpty)
        .toSet();
    if (numbers.isEmpty) {
      if (_leadMatches.isNotEmpty && mounted) {
        setState(() => _leadMatches = const {});
      }
      return;
    }
    try {
      final matches = await _customerApi.lookupPhones(numbers);
      if (!mounted) return;
      setState(() => _leadMatches = matches);
    } catch (_) {
      // Best-effort: a missing provider (widget tests) or transport error just leaves
      // the badges off — the call list still renders fully.
    }
  }

  /// Server truth for the Recordings KPI (2026-07-22): which of this agent's calls own an
  /// ACTIVE uploaded recording. Data-only — no card, no toast ("quiet when healthy"); any
  /// error just leaves the set as-is and the KPI falls back to local matches.
  ///
  /// 23-Jul-2026: the same response also heals a reinstall-locked install cutoff (see
  /// [CallSyncApi.healInstallCutoffMs]) — when the server proves this agent's history predates
  /// the cutoff day, pre-install device rows reappear AND become sync-eligible again (calls
  /// made during the uninstall gap finally upload; server dedupes re-sent ones).
  Future<void> _refreshServerRecordings() async {
    final oldestMs = _calls.isEmpty
        ? null
        : _calls.map((c) => c.dateMs).reduce((a, b) => a < b ? a : b);
    try {
      final status = await _syncApi.fetchSyncStatus(sinceMs: oldestMs);
      if (!mounted || status == null) return;
      _serverFirstCallAt = status.firstCallAt;
      // Same-device reinstall witness: a LOCAL pre-cutoff call the server already has a
      // recording for proves this physical phone produced the agent's history (a different
      // phone's pre-install personal calls can never intersect). The server-day merge adds a
      // second witness path in [_refreshServerDay] for agents with no recent recordings.
      final witness = _hasPreCutoffIntersection(status.recordedDeviceCallIds);
      final healed = await _syncApi.healInstallCutoffMs(
        serverFirstCallAt: status.firstCallAt,
        sameDeviceWitness: witness,
      );
      if (!mounted) return;
      setState(() {
        _serverRecordedIds = status.recordedDeviceCallIds;
        if (healed != null) _installCutoffMs = healed;
      });
      if (healed != null) {
        // The native envelope still carries the old cutoff — republish now so freshly-revealed
        // gap calls upload promptly instead of waiting for the next resume-driven pass.
        // ignore: unawaited_futures
        _syncApi.reconcileNativeCallSync();
      }
    } catch (_) {
      // Best-effort only.
    }
  }

  /// True when any LOCAL call older than the stored cutoff appears in [serverKnownIds] —
  /// the device-level proof required before a reinstall heal may lift the privacy cutoff.
  bool _hasPreCutoffIntersection(Set<String> serverKnownIds) {
    if (_installCutoffMs <= 0 || serverKnownIds.isEmpty) return false;
    return _calls.any(
      (c) =>
          c.dateMs < _installCutoffMs &&
          serverKnownIds.contains(c.deviceCallId),
    );
  }

  Future<void> _loadSyncSnapshot() async {
    final snapshot = await _syncApi.loadSnapshot();
    // Resolve (set-once) the install-date cutoff against this snapshot: a fresh install (no
    // history) collects from today forward; an existing agent keeps 0 (no cutoff).
    final hasHistory =
        snapshot.lastSuccessAt != null ||
        snapshot.highWaterDateMs != null ||
        snapshot.syncedDeviceCallIds.isNotEmpty;
    final cutoff = await _syncApi.ensureInstallCutoffMs(hasHistory: hasHistory);
    if (!mounted) return;
    setState(() {
      _applySyncSnapshot(snapshot);
      _installCutoffMs = cutoff;
    });
    _armRetryTimer();
  }

  Future<void> _loadTenantSettings() async {
    try {
      final settings = await _settingsApi.getTenant();
      if (!mounted) return;
      setState(() {
        _tenantSettings = settings;
        _settingsError = null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _settingsError = 'Could not load recording disclosure policy.';
      });
    }
  }

  void _applySyncSnapshot(CallSyncSnapshot snapshot) {
    _syncSnapshot = snapshot;
    _syncError = _cleanSnapshotError(snapshot.lastError);
  }

  String? _cleanSnapshotError(String? message) {
    final clean = message?.trim();
    if (clean == null || clean.isEmpty) return null;
    if (clean.startsWith('Battery is ') && clean.contains('Sync will resume')) {
      return null;
    }
    return clean;
  }

  /// Turn a `/sync` failure into an accurate, actionable message. The OLD handler said "Please try
  /// again" for EVERY error — even permanent ones (a 400/403 never succeeds on retry) — which both
  /// misled the agent and hid the real cause. Each branch now names the actual failure class, and
  /// that same text is persisted via [recordFailure] so the sync-status panel shows the real reason
  /// instead of a generic line. (Mirrors the DioException-mapping pattern in lead_form_page.)
  String _syncErrorMessage(DioException e) {
    if (e.response?.statusCode == 429) {
      return 'Too many sync requests. Please wait a minute and try again.';
    }
    final data = e.response?.data;
    final code = data is Map ? data['error']?.toString() : null;
    switch (code) {
      case 'not_migrated':
        return 'Call sync is not enabled on this backend yet.';
      case 'owner_not_tracked':
        return 'Call sync is off for the owner account. Sign in with a staff '
            'account to sync calls.';
      case 'invalid_body':
        return "Some calls on this device couldn't be prepared for sync. "
            'Tap Refresh, then try again.';
      case 'missing_token':
      case 'invalid_token':
        return 'Your session has expired. Please sign in again, then sync.';
    }
    switch (e.type) {
      case DioExceptionType.connectionError:
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
        return "Couldn't reach the server. Check your internet and try again.";
      default:
        break;
    }
    final status = e.response?.statusCode ?? 0;
    if (status >= 500) {
      return 'The server hit an error while syncing. Please try again shortly.';
    }
    return 'Could not sync calls right now. Please try again.';
  }

  void _armRetryTimer() {
    _retryTimer?.cancel();
    final next = _syncSnapshot.nextRetryAt;
    if (next == null) return;
    final remaining = next.difference(DateTime.now());
    if (remaining <= Duration.zero) return;
    _retryTimer = Timer(remaining + const Duration(milliseconds: 80), () {
      if (mounted) setState(() {});
    });
  }

  Future<void> _requestPermissions() async {
    late final CallLogPermissionStatus next;
    try {
      next = await context.runLoading(_service.requestPermissions);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open the permission request.');
      return;
    }

    var calls = const <DeviceCallLog>[];
    Object? readError;
    if (next.canReadCalls) {
      if (!mounted) return;
      try {
        calls = await context.runLoading(() => _readOfficeCalls(next));
      } catch (e) {
        readError = e;
      }
    }
    if (!mounted) return;
    setState(() {
      _status = next;
      _calls = readError == null ? calls : const [];
      _error = readError == null
          ? null
          : 'Could not read calls from this device.';
    });
    if (readError != null) {
      AppSnack.error(
        context,
        'Access was updated, but calls could not be loaded. Pull to refresh or try Retry.',
      );
    } else if (next.canReadCalls) {
      AppSnack.success(
        context,
        'Call logs loaded from this device.',
        title: 'Ready',
      );
    } else {
      // Denied / permanently denied → don't dead-end: open App Info so the agent can grant it there
      // (owner ask). Mirrors the recording-access recovery. Always snacks, so a denied tap is never
      // a silent no-op.
      final opened = await _service.openAppSettings();
      if (!mounted) return;
      AppSnack.info(
        context,
        opened
            ? 'Allow “Call logs” for Anvatrix under Permissions, then return here.'
            : 'Open Settings → Apps → Anvatrix → Permissions and allow call-log access.',
        title: 'Allow call access',
      );
    }
  }

  /// Day 108 — grant the access call RECORDINGS need (calls already read fine). The media-read
  /// runtime dialog is enough on every supported version (recordings are found via MediaStore). If
  /// it was denied / permanently denied we send the agent to the per-app Permissions screen. After
  /// granting we re-read calls so newly-accessible recordings get matched + uploaded on the next sync.
  Future<void> _requestRecordingAccess() async {
    late final CallLogPermissionStatus next;
    try {
      next = await context.runLoading(_service.requestPermissions);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not open the permission request.');
      return;
    }
    if (next.canReadCalls && !next.recordingAccessGranted) {
      // The media-audio runtime dialog didn't grant it (denied / permanently denied). Send the agent
      // to the per-app Permissions screen — the lightweight, correct recovery on every version — not
      // the heavyweight all-files screen (only an optional power path, wrong target on 13+). Always
      // snacks, so a denied tap is never a silent no-op.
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

    var calls = const <DeviceCallLog>[];
    Object? readError;
    if (next.canReadCalls) {
      if (!mounted) return;
      try {
        calls = await context.runLoading(() => _readOfficeCalls(next));
      } catch (e) {
        readError = e;
      }
    }
    if (!mounted) return;
    setState(() {
      _status = next;
      if (readError == null) {
        _calls = calls;
        _error = null;
      }
    });
    if (next.recordingAccessGranted) {
      AppSnack.success(
        context,
        'Call recordings can now be found on this phone.',
        title: 'Recording access on',
      );
    }
  }

  Future<void> _syncCalls() async {
    // Freeze the tenant:user that owns this tap. A delayed response from an account that logged out
    // must never update the next account's snapshot, upload its files, or paint stale success UI.
    final syncAppState = context.read<AppState>();
    final syncSession = _syncSessionKey(syncAppState);
    if (syncSession == null) {
      AppSnack.warning(
        context,
        'Sign in again before syncing calls.',
        title: 'Session ended',
      );
      return;
    }
    // Office-SIM gate: never sync when paused (office SIM removed, or never picked). The
    // PRIMARY guarantee is that `_calls` is read-gated — `_readOfficeCalls` only ever
    // assigns office-filtered calls (or an empty list when paused), so `_callsDueForSync`
    // can never contain a personal-SIM call regardless of this check. This guard is
    // defence-in-depth + a clear prompt instead of a silent "no new calls".
    final office = _officeState;
    if (office != null && !office.state.canSync) {
      AppSnack.info(
        context,
        office.state == OfficeSimState.selectedAbsent
            ? "Your office SIM isn't in this phone right now — calls won't sync until it's back in."
            : "Choose your office SIM first. Only that SIM's calls are tracked.",
        title: 'Office SIM',
      );
      return;
    }
    setState(() {
      _syncing = true;
      _syncError = null;
    });
    final nativeReconcile = await _syncApi.reconcileNativeCallSync();
    if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
    setState(() => _syncing = false);
    if (nativeReconcile.succeeded) {
      AppSnack.success(context, 'Syncing your calls…');
      return;
    }
    if (!nativeReconcile.canUseLegacyFallback) {
      AppSnack.error(
        context,
        'Phone sync could not be requested. Check the connection and phone settings, then tap Sync again.',
        title: 'Phone sync needs attention',
      );
      return;
    }
    // Compatibility fallback for an older Android build that does not expose
    // the native coordinator yet. Current builds always return above, keeping
    // one writer; this path can be removed after the minimum-version cutover.
    if (_calls.isEmpty) {
      AppSnack.info(context, 'There are no readable calls to sync yet.');
      return;
    }
    final callsToSync = _callsDueForSync;
    if (callsToSync.isEmpty) {
      AppSnack.info(
        context,
        'All readable calls on this device are already synced.',
        title: 'No new calls',
      );
      return;
    }
    if (_retryBlocked) {
      AppSnack.info(
        context,
        'Retry opens in ${_formatRetryDelay(_syncSnapshot.nextRetryAt!)}.',
        title: 'Sync retry scheduled',
      );
      return;
    }
    setState(() {
      _syncing = true;
      _syncError = null;
    });
    try {
      final result = await context.runLoading(
        () => _syncApi.syncCalls(
          callsToSync,
          recordingDisclosureRequired:
              _tenantSettings?.recordingDisclosureRequired ?? false,
          autoAttestProof: CallSyncApi.autoAttestProofFor(_tenantSettings),
        ),
      );
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      final snapshot = await _syncApi.recordSuccess(
        result,
        highWaterDateMs: _syncHighWaterFor(callsToSync),
        syncedDeviceCallIds: _syncedDeviceCallIdsFor(callsToSync),
      );
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      setState(() {
        _applySyncSnapshot(snapshot);
        _syncing = false;
      });
      _armRetryTimer();
      // The persistent "last sync result" card was removed (it ate the screen); the breakdown —
      // logged · deduped · matched · any disclosure skips — now rides this one-time snackbar.
      final parts = <String>[
        '${result.inserted} calls logged',
        '${result.deduped} already synced',
        if (result.matchedCustomers > 0) '${result.matchedCustomers} matched',
        if (result.skippedDisclosureShort > 0)
          '${result.skippedDisclosureShort} too short for disclosure',
        if (result.skippedDisclosureMetadata > 0)
          '${result.skippedDisclosureMetadata} missing disclosure proof',
      ];
      AppSnack.success(
        context,
        '${parts.join(' · ')}.',
        title: 'Call sync complete',
      );
      // Best-effort, non-blocking: upload any matched recording files to R2. The snapshot
      // dedupes already-uploaded recordings and per-file failures retry on the next sync.
      if (_batteryBlocksSync) {
        AppSnack.info(
          context,
          'Call metadata is synced. Large recording uploads will retry when the battery is above $deviceSyncLowBatteryThreshold%.',
          title: 'Recordings deferred',
        );
      } else {
        // ignore: unawaited_futures
        _uploadPendingRecordings(
          callsToSync,
          result,
          syncSession,
          syncAppState,
        );
      }
    } on DioException catch (e) {
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      final message = _syncErrorMessage(e);
      setState(() {
        _syncing = false;
      });
      final snapshot = await _syncApi.recordFailure(message);
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      setState(() => _applySyncSnapshot(snapshot));
      _armRetryTimer();
      AppSnack.error(context, message);
    } catch (_) {
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      const message = 'Something went wrong while syncing. Please try again.';
      setState(() {
        _syncing = false;
      });
      final snapshot = await _syncApi.recordFailure(message);
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      setState(() => _applySyncSnapshot(snapshot));
      _armRetryTimer();
      AppSnack.error(context, message);
    }
  }

  /// Best-effort upload of recording files the server flagged in [result.pendingRecordings].
  /// Runs after a successful sync, off the critical path; surfaces a quiet follow-up snackbar
  /// only when something actually uploaded. Failures stay silent — they retry on the next sync.
  Future<void> _uploadPendingRecordings(
    List<DeviceCallLog> calls,
    CallSyncResult result,
    String syncSession,
    AppState syncAppState,
  ) async {
    if (result.pendingRecordings.isEmpty ||
        !mounted ||
        _syncSessionKey(syncAppState) != syncSession) {
      return;
    }
    try {
      final summary = await _syncApi.uploadPendingRecordings(
        calls,
        result,
        autoAttestProof: CallSyncApi.autoAttestProofFor(_tenantSettings),
      );
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      if (summary.failed > 0 || summary.skipped > 0) {
        final parts = <String>[
          if (summary.uploaded > 0) '${summary.uploaded} uploaded',
          if (summary.failed > 0) '${summary.failed} failed',
          if (summary.skipped > 0) '${summary.skipped} skipped',
        ];
        final message =
            '${parts.join(' / ')}. Anvatrix will retry pending files automatically. '
            'If this repeats, check Recording access in Settings.';
        if (summary.failed > 0) {
          AppSnack.warning(
            context,
            message,
            title: 'Recording upload needs attention',
          );
        } else {
          AppSnack.info(context, message, title: 'Recording upload pending');
        }
        return;
      }
      if (summary.uploaded > 0) {
        AppSnack.success(
          context,
          '${summary.uploaded} call recording${summary.uploaded == 1 ? '' : 's'} uploaded.',
          title: 'Recordings synced',
        );
      }
    } catch (_) {
      if (!mounted || _syncSessionKey(syncAppState) != syncSession) return;
      AppSnack.warning(
        context,
        'Anvatrix could not upload the recording yet and will retry automatically. '
        'If this repeats, check Recording access in Settings.',
        title: 'Recording upload pending',
      );
    }
  }

  // ── DPDP §10.4 disclosure attestation ───────────────────────────────────────

  /// Load the local disclosure attestations into [_attestedDeviceCallIds] so recording rows and
  /// the paused banner render the attested vs needs-attestation state. Called on init + after each
  /// attestation (the proof itself lives in the CallSyncApi store, keyed by device_call_id).
  Future<void> _loadAttestations() async {
    final attestations = await _syncApi.loadAttestations();
    if (!mounted) return;
    setState(() => _attestedDeviceCallIds = attestations.keys.toSet());
  }

  /// Visible calls whose matched recording still needs a disclosure attestation before it can
  /// upload: a regulated + preamble-configured tenant, a long-enough recording (the <3s floor is a
  /// hard block attestation can't lift), a non-missed call, and not already attested.
  List<DeviceCallLog> get _callsNeedingAttestation {
    final settings = _tenantSettings;
    final required = settings?.recordingDisclosureRequired ?? false;
    final configured = settings?.recordingDisclosureConfigured ?? false;
    if (!required || !configured) return const [];
    return _filteredCalls
        .where(_recordingNeedsAttestation)
        .toList(growable: false);
  }

  bool _recordingNeedsAttestation(DeviceCallLog call) {
    // Auto-attest (admin opt-in) stamps the proof automatically at sync time → nothing to attest
    // by hand, so no per-call action is ever surfaced.
    if (_tenantSettings?.recordingDisclosureAutoAttest ?? false) return false;
    final recording = call.recording;
    if (recording == null || !_isRecordableDeviceCallType(call.type)) {
      return false;
    }
    if (_attestedDeviceCallIds.contains(call.deviceCallId)) return false;
    final durationMs = recording.durationMs;
    return durationMs != null && durationMs >= 3000;
  }

  /// Capture a per-call disclosure attestation for every call in [calls] that still needs one.
  /// Opens the disclosure sheet once (the preamble is shared), then stamps the chosen language +
  /// the active preamble version against each call. The recordings upload on the next sync pass.
  Future<void> _attestDisclosure(List<DeviceCallLog> calls) async {
    if (_savingAttestation) return;
    final settings = _tenantSettings;
    final preamble = settings?.recordingDisclosurePreamble?.trim();
    final preambleVersion = CallSyncApi.preambleVersionFor(preamble);
    if (preamble == null || preamble.isEmpty || preambleVersion.isEmpty) {
      AppSnack.warning(
        context,
        'Add the disclosure preamble in Settings before attesting.',
      );
      return;
    }
    final targets = calls.where(_recordingNeedsAttestation).toList();
    if (targets.isEmpty) {
      AppSnack.info(context, 'Nothing here needs attestation.');
      return;
    }
    // Lock BEFORE opening the sheet: this disables every other attest button (per-row + bulk) for
    // the duration, so two sheets can never run concurrently and race on the SharedPreferences
    // store (load → mutate → write). The finally guarantees the lock clears on confirm, cancel, or
    // a thrown write — without it a failed write would leave the whole attest UI inert.
    setState(() => _savingAttestation = true);
    try {
      final language = await _showDisclosureAttestSheet(
        preamble: preamble,
        defaultText: settings?.recordingDisclosureDefaultText,
        count: targets.length,
      );
      if (language == null) return; // dismissed without confirming
      final proof = CallDisclosureProof(
        preambleVersion: preambleVersion,
        acceptedAt: DateTime.now(),
        language: language,
      );
      for (final call in targets) {
        await _syncApi.recordAttestation(call.deviceCallId, proof);
      }
      await _loadAttestations();
      if (!mounted) return;
      AppSnack.success(
        context,
        targets.length == 1
            ? 'Disclosure attested. The recording uploads on the next sync.'
            : '${targets.length} recordings attested. They upload on the next sync.',
        title: 'Disclosure recorded',
      );
    } finally {
      if (mounted) setState(() => _savingAttestation = false);
    }
  }

  /// The attestation sheet: shows the exact preamble the agent must have read, a language choice
  /// (defaulting to Hindi for this Hindi-first ICP), and a required confirmation tick. Returns the
  /// chosen language ('en' | 'hi') on confirm, or null if dismissed.
  Future<String?> _showDisclosureAttestSheet({
    required String preamble,
    String? defaultText,
    required int count,
  }) {
    final scope = count == 1 ? 'this call' : 'these calls';
    return showAppFormDialog<String>(
      context,
      child: StatefulBuilder(
        builder: (dialogContext, setDialogState) {
          final colors = dialogContext.colors;
          var language = 'hi';
          var confirmed = false;
          return SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.xl),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(
                      Icons.verified_user_outlined,
                      color: AppColors.primary,
                      size: 22,
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    Expanded(
                      child: Text(
                        count == 1
                            ? 'Attest recording disclosure'
                            : 'Attest $count recordings',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(dialogContext).pop(),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Confirm you read this disclosure to the customer on $scope. '
                  'This is logged as your DPDP compliance proof and lets the '
                  'recording upload.',
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: colors.surfaceMuted,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: colors.softBorder),
                  ),
                  child: Text(
                    preamble,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 13,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (defaultText != null && defaultText.trim().isNotEmpty) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Suggested wording: ${defaultText.trim()}',
                    style: TextStyle(
                      color: colors.textTertiary,
                      fontSize: 11.5,
                      height: 1.3,
                    ),
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                AppSearchableSelect<String>(
                  value: language,
                  label: 'Language read',
                  items: const [
                    AppSearchableItem<String>('hi', 'हिन्दी'),
                    AppSearchableItem<String>('en', 'English'),
                  ],
                  onChanged: (value) {
                    if (value != null) {
                      setDialogState(() => language = value);
                    }
                  },
                ),
                const SizedBox(height: AppSpacing.sm),
                InkWell(
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  onTap: () => setDialogState(() => confirmed = !confirmed),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Checkbox(
                          value: confirmed,
                          onChanged: (value) =>
                              setDialogState(() => confirmed = value ?? false),
                        ),
                        Expanded(
                          child: Text(
                            'I read this disclosure to the customer on $scope.',
                            style: TextStyle(
                              color: colors.textPrimary,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: AppSpacing.md),
                Row(
                  children: [
                    Expanded(
                      child: AppButton(
                        label: 'Cancel',
                        variant: AppButtonVariant.secondary,
                        keepLabelOnMobile: true,
                        onPressed: () => Navigator.of(dialogContext).pop(),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      child: AppButton(
                        label: 'Confirm & attest',
                        icon: Icons.check_rounded,
                        keepLabelOnMobile: true,
                        onPressed: confirmed
                            ? () => Navigator.of(dialogContext).pop(language)
                            : null,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  int? _syncHighWaterFor(List<DeviceCallLog> calls) {
    final acceptedThrough = DateTime.now()
        .add(_maxDeviceClockSkew)
        .millisecondsSinceEpoch;
    final validDates = calls
        .map((call) => call.dateMs)
        .where((dateMs) => dateMs <= acceptedThrough);
    if (validDates.isEmpty) return _syncSnapshot.highWaterDateMs;
    return validDates.reduce((a, b) => a > b ? a : b);
  }

  Iterable<String> _syncedDeviceCallIdsFor(List<DeviceCallLog> calls) {
    final acceptedThrough = DateTime.now()
        .add(_maxDeviceClockSkew)
        .millisecondsSinceEpoch;
    return calls
        .where((call) => call.dateMs <= acceptedThrough)
        .map((call) => call.deviceCallId);
  }

  bool get _batteryBlocksSync {
    final pct = _status?.batteryLevelPercent;
    return pct != null && pct < deviceSyncLowBatteryThreshold;
  }

  bool get _retryBlocked => _syncSnapshot.retryBlocked(DateTime.now());

  bool get _canAttemptSync =>
      !_syncing &&
      (_status?.canReadCalls ?? false) &&
      _pendingSyncCount > 0 &&
      !_retryBlocked;

  String get _syncButtonLabel {
    if (_syncing) return 'Syncing';
    if (_retryBlocked) return 'Retry later';
    if ((_status?.canReadCalls ?? false) &&
        _calls.isNotEmpty &&
        _pendingSyncCount == 0) {
      return 'Synced';
    }
    return 'Sync calls';
  }

  IconData get _syncButtonIcon {
    if (_retryBlocked) return Icons.schedule_rounded;
    if ((_status?.canReadCalls ?? false) &&
        _calls.isNotEmpty &&
        _pendingSyncCount == 0) {
      return Icons.cloud_done_outlined;
    }
    return Icons.cloud_sync_outlined;
  }

  void _clearFilters() {
    _search.clear();
    setState(() {
      _query = '';
      _filter = _CallFilter.all;
      _durationFilter = _CallDurationFilter.all;
      _recordingFilter = _CallRecordingFilter.all;
      _leadFilter = _CallLeadFilter.all;
    });
  }

  @override
  Widget build(BuildContext context) {
    final canFilterCalls =
        !_loading &&
        _error == null &&
        (_status?.supported ?? false) &&
        (_status?.canReadCalls ?? false);
    return AppShell(
      activeNav: 'calls',
      floatingActionButton: context.useCompactDataFilters && canFilterCalls
          ? FilterFab(
              filters: _callFilterSpecs(),
              heroTag: 'call-logs-filter-fab',
            )
          : null,
      child: SafeArea(child: _body()),
    );
  }

  /// One canonical set feeds both the desktop atomic headers and the single compact [FilterFab].
  /// The source is the complete local call list, so every filter runs before exact local paging.
  List<FilterSpec> _callFilterSpecs() => [
    FilterSpec(
      label: 'Call type',
      allLabel: 'All call types',
      icon: Icons.filter_list_rounded,
      value: _filter == _CallFilter.all ? null : _filter.name,
      options: const [
        AppSearchableItem<String?>(
          'incoming',
          'Incoming',
          key: ValueKey('call-filter-incoming'),
        ),
        AppSearchableItem<String?>(
          'outgoing',
          'Outgoing',
          key: ValueKey('call-filter-outgoing'),
        ),
        AppSearchableItem<String?>(
          'missed',
          'Missed',
          key: ValueKey('call-filter-missed'),
        ),
        AppSearchableItem<String?>(
          'rejected',
          'Rejected',
          key: ValueKey('call-filter-rejected'),
        ),
        AppSearchableItem<String?>(
          'blocked',
          'Blocked',
          key: ValueKey('call-filter-blocked'),
        ),
        AppSearchableItem<String?>(
          'voicemail',
          'Voicemail',
          key: ValueKey('call-filter-voicemail'),
        ),
        AppSearchableItem<String?>(
          'unknown',
          'Unknown',
          key: ValueKey('call-filter-unknown'),
        ),
      ],
      onChanged: (v) => setState(
        () => _filter = switch (v) {
          'incoming' => _CallFilter.incoming,
          'outgoing' => _CallFilter.outgoing,
          'missed' => _CallFilter.missed,
          'rejected' => _CallFilter.rejected,
          'blocked' => _CallFilter.blocked,
          'voicemail' => _CallFilter.voicemail,
          'unknown' => _CallFilter.unknown,
          _ => _CallFilter.all,
        },
      ),
    ),
    FilterSpec(
      label: 'Duration',
      allLabel: 'Any duration',
      icon: Icons.timer_outlined,
      value: _durationFilter == _CallDurationFilter.all
          ? null
          : _durationFilter.name,
      options: const [
        AppSearchableItem<String?>(
          'zero',
          '0 seconds',
          key: ValueKey('call-duration-zero'),
        ),
        AppSearchableItem<String?>(
          'under30',
          '1–29 seconds',
          key: ValueKey('call-duration-under-30'),
        ),
        AppSearchableItem<String?>(
          'thirtySecondsToTwoMinutes',
          '30 seconds–1:59',
          key: ValueKey('call-duration-30-to-119'),
        ),
        AppSearchableItem<String?>(
          'twoMinutesPlus',
          '2 minutes or more',
          key: ValueKey('call-duration-2-minutes-plus'),
        ),
      ],
      onChanged: (value) => setState(
        () => _durationFilter = switch (value) {
          'zero' => _CallDurationFilter.zero,
          'under30' => _CallDurationFilter.under30,
          'thirtySecondsToTwoMinutes' =>
            _CallDurationFilter.thirtySecondsToTwoMinutes,
          'twoMinutesPlus' => _CallDurationFilter.twoMinutesPlus,
          _ => _CallDurationFilter.all,
        },
      ),
    ),
    FilterSpec(
      label: 'Recording',
      allLabel: 'Any recording state',
      icon: Icons.mic_none_rounded,
      value: _recordingFilter == _CallRecordingFilter.all
          ? null
          : _recordingFilter.name,
      options: const [
        AppSearchableItem<String?>(
          'recorded',
          'Recorded',
          key: ValueKey('call-recording-recorded'),
        ),
        AppSearchableItem<String?>(
          'none',
          'No recording',
          key: ValueKey('call-recording-none'),
        ),
      ],
      onChanged: (value) => setState(
        () => _recordingFilter = switch (value) {
          'recorded' => _CallRecordingFilter.recorded,
          'none' => _CallRecordingFilter.none,
          _ => _CallRecordingFilter.all,
        },
      ),
    ),
    FilterSpec(
      label: 'Lead',
      allLabel: 'Any lead state',
      icon: Icons.person_search_outlined,
      value: _leadFilter == _CallLeadFilter.all ? null : _leadFilter.name,
      options: const [
        AppSearchableItem<String?>(
          'linked',
          'Linked lead',
          key: ValueKey('call-lead-linked'),
        ),
        AppSearchableItem<String?>(
          'notLinked',
          'Not linked',
          key: ValueKey('call-lead-not-linked'),
        ),
        AppSearchableItem<String?>(
          'unavailable',
          'Unavailable number',
          key: ValueKey('call-lead-unavailable'),
        ),
      ],
      onChanged: (value) => setState(
        () => _leadFilter = switch (value) {
          'linked' => _CallLeadFilter.linked,
          'notLinked' => _CallLeadFilter.notLinked,
          'unavailable' => _CallLeadFilter.unavailable,
          _ => _CallLeadFilter.all,
        },
      ),
    ),
  ];

  bool get _selectedDayIsToday {
    final now = DateTime.now();
    return _selectedDay.year == now.year &&
        _selectedDay.month == now.month &&
        _selectedDay.day == now.day;
  }

  String get _selectedDayYmd =>
      '${_selectedDay.year.toString().padLeft(4, '0')}-'
      '${_selectedDay.month.toString().padLeft(2, '0')}-'
      '${_selectedDay.day.toString().padLeft(2, '0')}';

  /// The page's day scope (owner spec 23-Jul-2026): one calendar day, default today, picked
  /// via the shared brand single-date picker.
  Future<void> _pickDay() async {
    final now = DateTime.now();
    final picked = await showBrandDatePicker(
      context,
      initial: _selectedDay,
      firstDate: DateTime(now.year - 2, now.month, now.day),
      lastDate: DateTime(now.year, now.month, now.day),
      title: 'Show calls for',
    );
    if (picked == null || !mounted) return;
    setState(() {
      _selectedDay = picked;
      _serverDayCalls = const [];
    });
    // ignore: unawaited_futures
    _refreshServerDay();
  }

  /// Pull the agent's OWN server history for the selected day and stage the rows the device
  /// does not hold (reinstall / new phone / beyond the native scan window). agent_id is always
  /// pinned to SELF: /report is tenant-wide for admin and branch-wide for manager, and this
  /// page must only ever show the signed-in user's phone activity (review 23-Jul-2026, HIGH).
  Future<void> _refreshServerDay() async {
    final generation = ++_serverDayGeneration;
    final ymd = _selectedDayYmd;
    final selfId = context.read<AppState>().currentUser?.id;
    setState(() {
      _serverDayLoading = true;
      _serverDayFailed = false;
    });
    try {
      final api = widget.reportApi ?? context.read<CallLogApi>();
      final localIds = {for (final c in _calls) c.deviceCallId};
      final serverIds = <String>{};
      final rows = <DeviceCallLog>[];
      String? before;
      String? beforeId;
      // limit 200 (the schema max) makes one round trip cover almost any day; the cursor walk
      // stays as a defensive cap for pathological dialer days.
      for (var page = 0; page < 10; page += 1) {
        final result = await api.fetchReport(
          agentId: selfId,
          from: ymd,
          to: ymd,
          limit: 200,
          before: before,
          beforeId: beforeId,
        );
        for (final entry in result.entries) {
          final id = entry.deviceCallId;
          if (id != null) serverIds.add(id);
          if (id != null && localIds.contains(id)) continue;
          rows.add(_serverHistoryCall(entry));
        }
        final cursor = result.nextCursor;
        if (!result.hasMore || cursor == null) break;
        before = cursor.before;
        beforeId = cursor.beforeId;
      }
      if (!mounted || generation != _serverDayGeneration) return;
      setState(() {
        _serverDayCalls = rows;
        _serverDayLoading = false;
      });
      // ignore: unawaited_futures
      _refreshLeadMatches();
      // Second heal path: the fetched day proves a same-device witness when a LOCAL pre-cutoff
      // call's id is among the server-known ids (covers agents without recent recordings).
      if (_installCutoffMs > 0) {
        final healed = await _syncApi.healInstallCutoffMs(
          serverFirstCallAt: _serverFirstCallAt,
          sameDeviceWitness: _hasPreCutoffIntersection(serverIds),
        );
        if (healed != null && mounted) {
          setState(() => _installCutoffMs = healed);
          // ignore: unawaited_futures
          _syncApi.reconcileNativeCallSync();
        }
      }
    } catch (_) {
      if (!mounted || generation != _serverDayGeneration) return;
      // Older days lean on the server as the PRIMARY source — surface the failure honestly
      // instead of letting it masquerade as an empty day.
      setState(() {
        _serverDayLoading = false;
        _serverDayFailed = true;
      });
    }
  }

  /// A read-only [DeviceCallLog] rebuilt from the agent's own server history row.
  static DeviceCallLog _serverHistoryCall(CoachingQueueEntry entry) =>
      DeviceCallLog(
        number: entry.phone ?? '',
        type: _deviceTypeOf(entry.callType),
        durationSeconds: entry.durationSeconds,
        date: entry.occurredAt,
        cachedName:
            _nonEmptyText(entry.customerName) ??
            _nonEmptyText(entry.cachedName),
        serverCallId: entry.id,
        serverRecordingStatus: entry.recordingStatus,
        serverDeviceCallId: entry.deviceCallId,
        startedAt: entry.startedAt,
        endedAt: entry.endedAt,
      );

  static DeviceCallType _deviceTypeOf(CallType type) => switch (type) {
    CallType.incoming => DeviceCallType.incoming,
    CallType.outgoing => DeviceCallType.outgoing,
    CallType.missed => DeviceCallType.missed,
    CallType.rejected => DeviceCallType.rejected,
    CallType.blocked => DeviceCallType.blocked,
    CallType.voicemail => DeviceCallType.voicemail,
    CallType.unknown => DeviceCallType.unknown,
  };

  Widget _body() {
    final status = _status;
    if (_loading) {
      return CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: _pageBlock(_header(), padding: EdgeInsets.zero),
          ),
          SliverToBoxAdapter(
            child: _pageBlock(
              const BrandLoadingView(message: 'Checking call access...'),
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.xl),
            ),
          ),
        ],
      );
    }
    if (status == null) {
      return RefreshIndicator(
        onRefresh: _load,
        child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverToBoxAdapter(
              child: _pageBlock(_header(), padding: EdgeInsets.zero),
            ),
            SliverToBoxAdapter(
              child: _pageBlock(
                _fullState(
                  EmptyState(
                    icon: Icons.phone_disabled_outlined,
                    title: 'Could not check call-log access',
                    message:
                        _error ?? 'Please try again from an Android device.',
                    actionLabel: 'Retry',
                    onAction: _load,
                  ),
                ),
                padding: EdgeInsets.zero,
              ),
            ),
          ],
        ),
      );
    }

    final disclosureBanner = _recordingDisclosureBanner();
    final officeSimBanner = _officeSimBanner();
    return RefreshIndicator(
      onRefresh: _load,
      child: CustomScrollView(
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverToBoxAdapter(
            child: _pageBlock(_header(), padding: EdgeInsets.zero),
          ),
          if (officeSimBanner != null)
            SliverToBoxAdapter(
              child: _pageBlock(
                officeSimBanner,
                padding: EdgeInsets.fromLTRB(
                  context.callGutterX,
                  0,
                  context.callGutterX,
                  AppSpacing.lg,
                ),
              ),
            ),
          if (disclosureBanner != null)
            SliverToBoxAdapter(
              child: _pageBlock(
                disclosureBanner,
                padding: EdgeInsets.fromLTRB(
                  context.callGutterX,
                  0,
                  context.callGutterX,
                  AppSpacing.lg,
                ),
              ),
            ),
          if (!status.supported)
            SliverToBoxAdapter(
              child: _pageBlock(
                _fullState(
                  const EmptyState(
                    icon: Icons.android_outlined,
                    title: 'Android device required',
                    message:
                        'Call-log reads are available only in the Android app.',
                  ),
                ),
                padding: EdgeInsets.zero,
              ),
            )
          else ...[
            if (_permissionCard(status) case final deviceCard?)
              SliverToBoxAdapter(
                child: _pageBlock(
                  deviceCard,
                  padding: EdgeInsets.fromLTRB(
                    context.callGutterX,
                    0,
                    context.callGutterX,
                    AppSpacing.lg,
                  ),
                ),
              ),
            if (!status.canReadCalls)
              const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.xxl))
            else if (_error != null)
              SliverToBoxAdapter(
                child: _pageBlock(
                  _fullState(
                    EmptyState(
                      icon: Icons.error_outline_rounded,
                      title: 'Could not load calls',
                      message: _error,
                      actionLabel: 'Retry',
                      onAction: _load,
                    ),
                  ),
                  padding: EdgeInsets.zero,
                ),
              )
            else ...[
              if (_recordingAccessBanner() case final recBanner?)
                SliverToBoxAdapter(
                  child: _pageBlock(
                    recBanner,
                    padding: EdgeInsets.fromLTRB(
                      context.callGutterX,
                      0,
                      context.callGutterX,
                      AppSpacing.lg,
                    ),
                  ),
                ),
              if (_backgroundSyncHint() case final hint?)
                SliverToBoxAdapter(
                  child: _pageBlock(
                    hint,
                    padding: EdgeInsets.fromLTRB(
                      context.callGutterX,
                      0,
                      context.callGutterX,
                      AppSpacing.lg,
                    ),
                  ),
                ),
              SliverToBoxAdapter(
                child: _pageBlock(
                  _controlsAndStats(
                    includeTableControls: !context.useDataTable,
                  ),
                  padding: EdgeInsets.symmetric(
                    horizontal: context.callGutterX,
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: AppSpacing.lg)),
              if (context.useDataTable)
                SliverToBoxAdapter(child: _callTable())
              else
                _callSliver(),
            ],
          ],
        ],
      ),
    );
  }

  Widget _pageBlock(Widget child, {EdgeInsetsGeometry? padding}) {
    // `76:237` is the ONLY frame for this screen — it is Android-only, and its
    // Top bar pads 16 where this page defaulted to 24 (`D-400`). Every block
    // that passes no padding inherits the banded gutter from here.
    final EdgeInsetsGeometry pad =
        padding ?? EdgeInsets.symmetric(horizontal: context.callGutterX);
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: _maxContentWidth),
        child: Padding(padding: pad, child: child),
      ),
    );
  }

  Widget _header() {
    final colors = context.colors;
    final updated = _lastLoadedAt;
    final titleBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Call logs',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(
            color: colors.textPrimary,
            fontSize: context.pageTitleSize,
            fontWeight: FontWeight.w800,
          ),
        ),
        if (updated != null && (_status?.canReadCalls ?? false)) ...[
          const SizedBox(height: 3),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.update_rounded, size: 14, color: colors.textTertiary),
              const SizedBox(width: AppSpacing.xs),
              Flexible(
                child: Text(
                  'Updated ${_formatRelativeTime(updated)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textTertiary, fontSize: 12),
                ),
              ),
            ],
          ),
        ],
      ],
    );
    // Sync + Refresh ride IN the title row (icon-only on a phone, like every other list page),
    // not stacked onto a second row below the title.
    final actions = Wrap(
      spacing: AppSpacing.sm,
      runSpacing: AppSpacing.sm,
      alignment: WrapAlignment.end,
      children: [
        AppButton(
          key: const ValueKey('call-logs-sync-button'),
          label: _syncButtonLabel,
          icon: _syncButtonIcon,
          loading: _syncing,
          onPressed: _canAttemptSync ? _syncCalls : null,
        ),
        AppButton(
          label: 'Refresh',
          icon: Icons.refresh_rounded,
          variant: AppButtonVariant.secondary,
          onPressed: _load,
        ),
        // Always-visible device-sync settings entry (owner 23-Jul-2026): the E1 disclosure
        // card used to carry the only Settings path but auto-hides once tenant auto-attest
        // is ON — orphaning the recording-folder / battery / Auto-start setup surface.
        AppButton(
          key: const ValueKey('call-logs-settings-button'),
          label: 'Sync settings',
          icon: Icons.settings_outlined,
          variant: AppButtonVariant.secondary,
          onPressed: () => context.push('/app/settings?focus=device-sync'),
        ),
      ],
    );
    return Padding(
      key: callLogsHeaderKey,
      // `76:237`'s Top bar pads 16, not the app-wide 24 (`D-400`).
      padding: context.callHeaderPadding,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: titleBlock),
          const SizedBox(width: AppSpacing.md),
          // `actions` USED TO BE UNFLEXED, and a `Wrap` that is not given a
          // bounded width takes its full single-run natural width — three
          // buttons' worth. At 600-700 that left `Expanded(titleBlock)` **2
          // pixels**, and the "Updated ..." line inside it overflowed by 16:
          // its leading icon (14) and gap (4) cannot shrink, `Flexible` on the
          // text notwithstanding.
          //
          // Bounding the Wrap is the fix rather than shrinking the title,
          // because a Wrap given a narrower box does the thing it exists to do
          // — it puts the buttons on a second run. Wide bands are unaffected:
          // `Flexible` is loose, so at 1024+ the Wrap still takes its natural
          // width and stays on one line.
          //
          // Found by widening this screen's band test past 599 (`D-400`). The
          // defect predates that change — at the old 16 gutter the title block
          // got 10px, still under the 18 it needs — so it was reachable the
          // whole time and simply never measured.
          Flexible(child: actions),
        ],
      ),
    );
  }

  /// Day 108 — shown when the agent CAN read calls but recordings can't be scanned yet: calls sync
  /// fine, the audio just won't appear until access is allowed. The embedded DeviceSyncSetup card
  /// (in [_permissionCard]) only renders while call-log access itself is missing, so without this
  /// banner an agent who already granted call access gets NO nudge to switch recordings on.
  Widget? _recordingAccessBanner() {
    final status = _status;
    if (status == null ||
        !status.canReadCalls ||
        !status.needsRecordingSettings) {
      return null;
    }
    final colors = context.colors;
    const accent = AppColors.warning;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: accent.withValues(alpha: 0.26)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 720;
          final text = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 38,
                height: 38,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: accent.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: accent.withValues(alpha: 0.18)),
                ),
                child: const Icon(
                  Icons.mic_off_outlined,
                  color: AppColors.tertiaryInk,
                  size: 20,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Turn on call recordings',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Your calls are syncing, but their recordings aren’t — Anvatrix needs access to '
                      'this phone’s audio files to find and upload them. One tap allows it.',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final button = AppButton(
            key: const ValueKey('call-logs-allow-recording-access'),
            label: 'Allow recording access',
            icon: Icons.mic_none_rounded,
            fullWidth: compact,
            keepLabelOnMobile: true,
            onPressed: _requestRecordingAccess,
          );
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                text,
                const SizedBox(height: AppSpacing.md),
                button,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: text),
              const SizedBox(width: AppSpacing.md),
              button,
            ],
          );
        },
      ),
    );
  }

  Widget? _recordingDisclosureBanner() {
    final settings = _tenantSettings;
    final hasSettingsError = _settingsError != null;
    final required = settings?.recordingDisclosureRequired ?? false;
    final configured = settings?.recordingDisclosureConfigured ?? false;
    // Show whenever the policy errored OR disclosure is required (even once configured — see E1).
    if (!hasSettingsError && !required) return null;

    final autoAttest = settings?.recordingDisclosureAutoAttest ?? false;
    // "Quiet when healthy": when the admin has turned auto-attest ON, recordings carry the standing
    // disclosure proof automatically — there is nothing for the agent to read or do per call. The old
    // green "auto-attest ON" reassurance banner was therefore pure noise on every Call-logs visit, so
    // suppress it. (The admin still manages the policy in Settings.) Only genuinely actionable
    // states — a policy error, or a missing/required preamble — fall through and render below.
    if (autoAttest && configured && !hasSettingsError) return null;

    final colors = context.colors;
    // E1: disclosure required + configured with MANUAL attest — the only state where the agent
    // captures per-call proof here. The missing-preamble and policy-error states route to Settings.
    final isE1 = !hasSettingsError && required && configured;

    final String title;
    final String message;
    if (hasSettingsError) {
      title = 'Recording disclosure policy unavailable';
      message =
          'Calls still sync. Refresh to re-check the tenant policy before uploading recordings.';
    } else if (!configured) {
      title = 'Recording disclosure needs a preamble';
      message =
          'Add the disclosure preamble in Settings before call recordings can upload.';
    } else {
      title = 'Recording disclosure required';
      message =
          'Read the disclosure to the customer, then attest each call to upload its recording.';
    }

    final accent = hasSettingsError ? AppColors.error : AppColors.warning;
    // Only the E1 state can attest visible recordings in bulk; the other states route to Settings.
    final attestTargets = isE1
        ? _callsNeedingAttestation
        : const <DeviceCallLog>[];
    final preamble = settings?.recordingDisclosurePreamble?.trim();
    final hasPreamble = isE1 && preamble != null && preamble.isNotEmpty;

    AppButton attestButton({required bool fullWidth}) => AppButton(
      label: 'Attest all visible (${attestTargets.length})',
      icon: Icons.verified_user_outlined,
      keepLabelOnMobile: true,
      fullWidth: fullWidth,
      onPressed: _savingAttestation
          ? null
          : () => _attestDisclosure(attestTargets),
    );
    AppButton settingsButton({required bool fullWidth}) => AppButton(
      label: hasSettingsError ? 'Refresh policy' : 'Open Settings',
      icon: hasSettingsError ? Icons.refresh_rounded : Icons.settings_outlined,
      variant: AppButtonVariant.secondary,
      keepLabelOnMobile: true,
      fullWidth: fullWidth,
      onPressed: hasSettingsError
          ? _loadTenantSettings
          : () => context.push('/app/settings?focus=recording-disclosure'),
    );

    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: accent.withValues(alpha: 0.26)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 720;
          final badge = Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: accent.withValues(alpha: 0.18)),
            ),
            child: Icon(
              hasSettingsError
                  ? Icons.error_outline_rounded
                  : Icons.policy_outlined,
              color: hasSettingsError
                  ? AppColors.errorInk
                  : AppColors.tertiaryInk,
              size: 18,
            ),
          );
          final titleText = Text(
            title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 14,
              fontWeight: FontWeight.w800,
            ),
          );
          final messageText = Text(
            message,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12.5,
              height: 1.3,
            ),
          );

          // Every action lives in ONE button row below the title (owner ask: keep Settings next to
          // the other buttons, not a separate top-right icon). E1 = [Attest] [Settings]; the other
          // states = just [Settings]/[Refresh]. Stacks full-width on a phone, right-aligned Wrap on
          // wider screens (a Wrap can never overflow horizontally).
          final actionButtons = <Widget>[
            if (attestTargets.isNotEmpty) attestButton(fullWidth: compact),
            settingsButton(fullWidth: compact),
          ];
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  badge,
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        titleText,
                        const SizedBox(height: 3),
                        messageText,
                      ],
                    ),
                  ),
                ],
              ),
              if (actionButtons.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.md),
                if (compact)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = 0; i < actionButtons.length; i++) ...[
                        if (i > 0) const SizedBox(height: AppSpacing.sm),
                        actionButtons[i],
                      ],
                    ],
                  )
                else
                  Wrap(
                    alignment: WrapAlignment.end,
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: actionButtons,
                  ),
              ],
              if (hasPreamble) _disclosurePreambleExpander(preamble),
            ],
          );
        },
      ),
    );
  }

  /// Collapsible preamble under the disclosure strip. Collapsed by default (keeps the reminder
  /// slim); expanding reveals the exact wording the agent must read to the customer. Non-null,
  /// non-empty [preamble] is guaranteed by the caller (E1 state only).
  Widget _disclosurePreambleExpander(String preamble) {
    final colors = context.colors;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: AppSpacing.sm),
        InkWell(
          borderRadius: BorderRadius.circular(AppRadius.sm),
          onTap: () =>
              setState(() => _disclosureExpanded = !_disclosureExpanded),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: [
                Icon(
                  Icons.menu_book_outlined,
                  size: 15,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: Text(
                    _disclosureExpanded
                        ? 'Hide preamble'
                        : 'Read the disclosure preamble',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textSecondary,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: 2),
                AnimatedRotation(
                  turns: _disclosureExpanded ? 0.5 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: Icon(
                    Icons.expand_more_rounded,
                    size: 18,
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 180),
          curve: Curves.easeInOut,
          alignment: Alignment.topCenter,
          child: _disclosureExpanded
              ? Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: AppSpacing.sm),
                  padding: const EdgeInsets.all(AppSpacing.md),
                  decoration: BoxDecoration(
                    color: colors.surfaceMuted,
                    borderRadius: BorderRadius.circular(AppRadius.md),
                    border: Border.all(color: colors.softBorder),
                  ),
                  child: Text(
                    preamble,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 12.5,
                      height: 1.4,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                )
              : const SizedBox(width: double.infinity),
        ),
      ],
    );
  }

  /// The call-log permission card: the "Phone sync setup" grant CTA shown until access is
  /// granted. Returns null once permissions are granted — the device-health / "needs attention"
  /// details now live in Settings → Device sync, so the Call-logs page stays quiet when granted.
  Widget? _permissionCard(CallLogPermissionStatus status) {
    if (status.callMetadataPermissionsGranted) return null;

    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.border),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final compact = constraints.maxWidth < 820;
              final title = Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: AppColors.primary.withValues(alpha: 0.10),
                      borderRadius: BorderRadius.circular(AppRadius.md),
                      border: Border.all(
                        color: AppColors.primary.withValues(alpha: 0.16),
                      ),
                    ),
                    child: const Icon(
                      Icons.privacy_tip_outlined,
                      color: AppColors.primary,
                      size: 21,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Phone sync setup',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textPrimary,
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          'Grant Android call-log access, then keep battery and OEM settings ready for reliable phone sync.',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12.5,
                            height: 1.3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
              // One primary action: grant access. The bridge's requestPermissions() asks for the
              // whole set (call-log, phone-state, audio), and the per-setting fixes (battery,
              // storage, OEM auto-start) live in the embedded DeviceSyncSetup below — no duplicate
              // buttons here.
              final actions = <Widget>[
                AppButton(
                  label: 'Allow access',
                  icon: Icons.lock_open_rounded,
                  fullWidth: compact,
                  keepLabelOnMobile: true,
                  onPressed: _requestPermissions,
                ),
              ];
              final actionWrap = Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                alignment: compact ? WrapAlignment.start : WrapAlignment.end,
                children: actions,
              );
              if (compact) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    title,
                    const SizedBox(height: AppSpacing.sm),
                    for (var i = 0; i < actions.length; i++) ...[
                      if (i > 0) const SizedBox(height: AppSpacing.sm),
                      actions[i],
                    ],
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: title),
                  const SizedBox(width: AppSpacing.md),
                  Flexible(child: actionWrap),
                ],
              );
            },
          ),
          if (!status.canReadCalls) ...[
            const SizedBox(height: AppSpacing.lg),
            _permissionDeniedNotice(),
          ],
          const SizedBox(height: AppSpacing.lg),
          DeviceSyncSetup(
            status: status,
            service: widget.service,
            onReload: _load,
          ),
        ],
      ),
    );
  }

  Widget _permissionDeniedNotice() {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.warning.withValues(alpha: 0.24)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 560;
          final text = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.lock_open_rounded,
                color: AppColors.tertiaryInk,
                size: 21,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      // Approved W3 copy (Call log · OS PERMISSION DENIED). It
                      // names the state rather than the request: the user is not
                      // being asked a question, they are being told what is off.
                      'Call log access is off',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 14.5,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Android will show the permission prompt. If it was denied before, grant it from app settings and refresh this page.',
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                    // W3-2 closed this state by having it "state the consequences
                    // rather than only asking for the grant". Without these three
                    // lines the card says how to fix it and never says why it matters.
                    const SizedBox(height: AppSpacing.sm),
                    Text(
                      'Until this is on:',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w700,
                        fontSize: 12.5,
                      ),
                    ),
                    const SizedBox(height: 2),
                    for (final line in const [
                      'Your calls do not appear in the call report, so your numbers look lower than they are.',
                      'Your manager sees your device flagged "Permission denied" on the sync-health screen until you allow access.',
                      'Until you allow access, no calls are logged — and there is no way to add one by hand.',
                    ])
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          '• $line',
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 12.5,
                            height: 1.35,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          );
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [text],
            );
          }
          return text;
        },
      ),
    );
  }

  /// True when there is real evidence the BACKGROUND sync is falling behind: the device is at risk
  /// of OEM background-kills (no Auto-start / restricted battery) AND a real backlog has built up
  /// since the agent last synced. Foreground-on-resume sync works without Auto-start, so we never
  /// nag in the happy path — only when the numbers say the background path isn't keeping up.
  bool get _showBackgroundSyncHint {
    final status = _status;
    if (status == null) return false;
    return backgroundSyncHintDue(
      dismissed: _bgHintDismissed,
      canReadCalls: status.canReadCalls,
      atRisk: status.needsOemAutostart || status.needsBatterySettings,
      hasSyncHistory: _syncSnapshot.lastSuccessAt != null,
      dueCallDateMs: _callsDueForSync
          .map((c) => c.dateMs)
          .toList(growable: false),
      now: DateTime.now(),
    );
  }

  /// A single, calm, dismissible nudge to enable Auto-start/battery for reliable BACKGROUND sync,
  /// deep-linking to Settings → Device sync. Returns null unless [_showBackgroundSyncHint] holds.
  Widget? _backgroundSyncHint() {
    if (!_showBackgroundSyncHint) return null;
    final colors = context.colors;
    final status = _status!;
    // Tailor the copy + action to what THIS phone actually exposes: Auto-start where it has an
    // Auto-start manager, else the battery-unrestricted route (e.g. Samsung One UI has no
    // Auto-start screen, so "turn on Auto-start" would be a dead instruction there).
    final autostart = status.needsOemAutostart;
    final body = autostart
        ? '$_pendingSyncCount calls are waiting. Your phone may be pausing Anvatrix in the '
              'background — turn on Auto-start so calls sync without opening the app.'
        : '$_pendingSyncCount calls are waiting. Your phone may be restricting Anvatrix in the '
              'background — allow unrestricted battery so calls sync without opening the app.';
    return Container(
      padding: const EdgeInsets.all(AppSpacing.md),
      decoration: BoxDecoration(
        color: AppColors.primary.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: AppColors.primary.withValues(alpha: 0.20)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 560;
          final dismiss = IconButton(
            tooltip: 'Dismiss',
            visualDensity: VisualDensity.compact,
            icon: Icon(
              Icons.close_rounded,
              size: 18,
              color: colors.textTertiary,
            ),
            onPressed: () => setState(() => _bgHintDismissed = true),
          );
          final text = Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Icon(
                Icons.bolt_rounded,
                color: AppColors.primary,
                size: 21,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Calls are piling up between app opens',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      body,
                      style: TextStyle(
                        color: colors.textSecondary,
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          );
          final action = AppButton(
            label: autostart ? 'Set up auto-start' : 'Fix background sync',
            icon: Icons.settings_applications_outlined,
            variant: AppButtonVariant.secondary,
            keepLabelOnMobile: true,
            onPressed: () => context.push('/app/settings?focus=device-sync'),
          );
          if (compact) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: text),
                    dismiss,
                  ],
                ),
                const SizedBox(height: AppSpacing.sm),
                action,
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: text),
              const SizedBox(width: AppSpacing.md),
              action,
              dismiss,
            ],
          );
        },
      ),
    );
  }

  Widget _controlsAndStats({required bool includeTableControls}) {
    final syncStatus = _syncStatusPanel();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (syncStatus != null) ...[
          syncStatus,
          const SizedBox(height: AppSpacing.md),
        ],
        _dayPill(),
        const SizedBox(height: AppSpacing.md),
        if (includeTableControls) ...[
          _searchAndFilter(),
          const SizedBox(height: AppSpacing.lg),
        ],
        if (_hasActiveFilters) ...[
          _filteredStatsNotice(),
          const SizedBox(height: AppSpacing.sm),
        ],
        _stats(),
      ],
    );
  }

  /// The page's day scope (owner spec 23-Jul-2026): a tappable pill showing the selected
  /// calendar day — default today — that opens the shared brand single-date picker. Older
  /// days merge the agent's own server history under the device rows.
  Widget _dayPill() {
    final colors = context.colors;
    final label = _selectedDayIsToday
        ? 'Today · ${formatDate(_selectedDay)}'
        : formatDate(_selectedDay);
    return Align(
      alignment: Alignment.centerLeft,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('call-logs-day-pill'),
          borderRadius: BorderRadius.circular(AppRadius.pill),
          onTap: _pickDay,
          child: Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.md,
              vertical: AppSpacing.sm,
            ),
            decoration: BoxDecoration(
              color: colors.surface,
              borderRadius: BorderRadius.circular(AppRadius.pill),
              border: Border.all(color: colors.border),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Icons.calendar_today_outlined,
                  size: 16,
                  color: colors.textSecondary,
                ),
                const SizedBox(width: AppSpacing.xs),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: colors.textPrimary,
                      fontSize: 13,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.xs),
                Icon(
                  Icons.arrow_drop_down_rounded,
                  size: 20,
                  color: colors.textSecondary,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// Search remains inline. Desktop filters move into their matching atomic headers; below 1024
  /// the exact same set is owned by the one floating Filters button from [build].
  Widget _searchAndFilter() => FilterToolbar(
    searchController: _search,
    searchHint: 'Search calls or recordings',
    onSearchChanged: (v) => setState(() => _query = v),
    filters: _callFilterSpecs(),
    externalCompactFilterTrigger: true,
  );

  Widget _filteredStatsNotice() {
    final colors = context.colors;
    return Row(
      children: [
        Icon(Icons.filter_alt_outlined, size: 16, color: colors.textSecondary),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            'Stats reflect the active search and filters.',
            style: TextStyle(
              color: colors.textSecondary,
              fontSize: 12,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }

  Widget _stats() {
    final visible = _filteredCalls;
    // The unresolved-missed rule runs over the FULL merged feed (device + server history) so
    // a callback the phone no longer holds still resolves a server-history miss and vice versa.
    final unresolvedMissedIds = unresolvedLocalMissedDeviceIds([
      ..._calls.where(
        (call) => _installCutoffMs <= 0 || call.dateMs >= _installCutoffMs,
      ),
      ..._serverDayCalls,
    ]);
    final incoming = visible
        .where((c) => c.type == DeviceCallType.incoming)
        .length;
    final outgoing = visible
        .where((c) => c.type == DeviceCallType.outgoing)
        .length;
    final missed = visible
        .where(
          (c) =>
              _isMissedLikeDeviceCallType(c.type) &&
              unresolvedMissedIds.contains(c.deviceCallId),
        )
        .length;
    // Talk time counts only real in/out conversations — some OEMs store RING
    // time in DURATION for missed/rejected rows (mirrors the server report).
    final duration = visible
        .where((c) => _isRecordableDeviceCallType(c.type))
        .fold<int>(0, (sum, c) => sum + c.durationSeconds);
    // Local scanner match ∪ server-confirmed upload ∪ server-history active recording — the
    // KPI answers "how many of these calls does Anvatrix have a recording for", not "what did
    // this phone's scan find".
    final recordings = visible
        .where(
          (c) =>
              _isRecordableDeviceCallType(c.type) &&
              (c.recording != null ||
                  c.hasServerRecording ||
                  _serverRecordedIds.contains(c.deviceCallId)),
        )
        .length;
    // 2-up on a phone, 3-up tablet, 6-up desktop — the shared StatGrid density (was a custom
    // LayoutBuilder that collapsed to ONE column below 620px, eating the whole mobile screen).
    return StatGrid(
      spacing: AppSpacing.md,
      mobileCols: 2,
      tabletCols: 3,
      desktopCols: 6,
      children: [
        StatTile(
          label: _hasActiveFilters ? 'Visible calls' : 'Total calls',
          value: '${visible.length}',
          icon: Icons.phone_outlined,
          color: AppColors.primary,
        ),
        StatTile(
          label: 'Incoming',
          value: '$incoming',
          icon: Icons.call_received_rounded,
          color: AppColors.success,
        ),
        StatTile(
          label: 'Outgoing',
          value: '$outgoing',
          icon: Icons.call_made_rounded,
          color: AppColors.accentBlue,
        ),
        StatTile(
          label: 'Missed',
          value: '$missed',
          icon: Icons.call_missed_rounded,
          color: AppColors.error,
        ),
        StatTile(
          // Owner rule (2026-07-22): talk-time figures render as hh:mm:ss.
          label: 'Talk time',
          value: formatDurationHms(duration),
          icon: Icons.timer_outlined,
          color: AppColors.tertiary,
        ),
        StatTile(
          label: 'Recordings',
          value: '$recordings',
          icon: Icons.graphic_eq_rounded,
          color: AppColors.secondary,
        ),
      ],
    );
  }

  /// A SLIM sync-status line (the old multi-chip "Last sync result" card ate the screen for low
  /// value). Returns null in the calm, freshly-installed case (nothing to show); a tiny caption
  /// once there's a sync history; and a compact warning line for the actionable states (low
  /// battery, scheduled retry, error, reinstall reassurance). The per-sync logged/deduped/skip
  /// counts now live in the post-sync snackbar, not a persistent card.
  Widget? _syncStatusPanel() {
    final now = DateTime.now();
    final batteryBlocked = _batteryBlocksSync;
    final retryBlocked = _syncSnapshot.retryBlocked(now);
    final hasError = _syncError != null;
    final pending = _pendingSyncCount;

    if (_syncing) {
      return _syncLine(
        Icons.sync_rounded,
        AppColors.primary,
        'Syncing…',
        'Checking $pending pending ${pending == 1 ? 'call' : 'calls'} against the backend.',
      );
    }
    if (batteryBlocked) {
      final pct = _status?.batteryLevelPercent ?? 0;
      return _syncLine(
        Icons.battery_alert_outlined,
        AppColors.warning,
        'Recording uploads may wait',
        'Battery is $pct%. Call metadata still syncs; large audio retries above $deviceSyncLowBatteryThreshold%.',
      );
    }
    if (retryBlocked) {
      return _syncLine(
        Icons.schedule_rounded,
        AppColors.warning,
        'Retry scheduled',
        'Last attempt failed. Try again in ${_formatRetryDelay(_syncSnapshot.nextRetryAt!)}.',
      );
    }
    if (hasError) {
      return _syncLine(
        Icons.sync_problem_rounded,
        AppColors.error,
        'Sync needs attention',
        _syncError!,
      );
    }
    // Calm: a single muted caption once a sync has happened; nothing at all before the first one.
    final lastSync = _syncSnapshot.lastSuccessAt;
    if (lastSync == null) return null;
    final colors = context.colors;
    return Row(
      children: [
        Icon(Icons.cloud_done_outlined, size: 14, color: colors.textTertiary),
        const SizedBox(width: AppSpacing.xs),
        Expanded(
          child: Text(
            pending == 0
                ? 'All calls synced · ${_formatRelativeTime(lastSync)}'
                : '$pending pending · last synced ${_formatRelativeTime(lastSync)}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(color: colors.textTertiary, fontSize: 12),
          ),
        ),
      ],
    );
  }

  /// The compact, single-block warning/info line used for the actionable sync states.
  Widget _syncLine(IconData icon, Color accent, String title, String message) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: accent.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppRadius.md),
        border: Border.all(color: accent.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: accent),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  message,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 12,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Day-aware empty state (23-Jul-2026): with the page scoped to one selected day, an empty
  /// list usually means "no calls on this day" — offer the date picker, not a scary blank.
  /// With filters/search active, the classic no-results copy + Clear filters applies instead.
  /// For an OLDER day the server IS the primary source, so an in-flight fetch shows a loader
  /// and a failed fetch shows an honest Retry — never a false "empty day".
  Widget _emptyDayState({bool embedded = false}) {
    if (_hasActiveFilters) {
      return EmptyState(
        embedded: embedded,
        title: 'No matching calls',
        message: 'Try another search term or filter.',
        actionLabel: 'Clear filters',
        onAction: _clearFilters,
      );
    }
    if (!_selectedDayIsToday && _serverDayLoading) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: AppSpacing.xl),
        child: BrandLoadingView(message: 'Loading your call history...'),
      );
    }
    if (!_selectedDayIsToday && _serverDayFailed) {
      return EmptyState(
        embedded: embedded,
        icon: Icons.cloud_off_outlined,
        title: 'Could not load this day',
        message:
            'Your synced history for ${formatDate(_selectedDay)} could not be '
            'loaded. Check your connection and retry.',
        actionLabel: 'Retry',
        onAction: _refreshServerDay,
      );
    }
    return EmptyState(
      embedded: embedded,
      title: 'No calls on this day',
      message: _selectedDayIsToday
          ? 'Calls you make or receive today will appear here.'
          : 'No calls were found for ${formatDate(_selectedDay)}. '
                'Pick another date to browse your history.',
      actionLabel: 'Choose date',
      onAction: _pickDay,
    );
  }

  Future<PagedResult<DeviceCallLog>> _fetchLocalCallPage(
    int page,
    int limit,
  ) async {
    final calls = _filteredCalls;
    final start = (page - 1) * limit;
    if (start >= calls.length) {
      return PagedResult(const [], calls.length);
    }
    final end = (start + limit).clamp(0, calls.length);
    return PagedResult(calls.sublist(start, end), calls.length);
  }

  Widget _callTable() {
    final filters = {
      for (final filter in _callFilterSpecs()) filter.label: filter,
    };
    return AppPagedDataTable<DeviceCallLog>(
      fetch: _fetchLocalCallPage,
      refreshKey: (
        _calls,
        _serverDayCalls.length,
        _selectedDay,
        _leadMatches,
        _query,
        _filter,
        _durationFilter,
        _recordingFilter,
        _leadFilter,
      ),
      pageSize: 50,
      naturalHeight: true,
      minTableWidth: 1180,
      controlBand: _searchAndFilter(),
      // The day scope lives in the page-level date pill (23-Jul-2026), not a column filter.
      columnFilters: {
        2: filters['Call type']!,
        3: filters['Duration']!,
        5: filters['Recording']!,
        6: filters['Lead']!,
      },
      emptyBuilder: (_) => Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
        child: _emptyDayState(embedded: true),
      ),
      columns: const [
        DataColumn(label: Text('CONTACT')),
        DataColumn(label: Text('PHONE')),
        DataColumn(label: Text('TYPE')),
        DataColumn(label: Text('DURATION'), numeric: true),
        DataColumn(label: Text('DATE')),
        DataColumn(label: Text('RECORDING')),
        DataColumn(label: Text('LEAD')),
        DataColumn(label: Text('ACTION')),
      ],
      cellsBuilder: (context, call, index) => [
        DataCell(_tableText(_contactLabel(call), maxWidth: 170)),
        DataCell(
          _tableText(
            call.number.isEmpty ? 'Private or unavailable' : call.number,
            maxWidth: 170,
          ),
        ),
        DataCell(_callTypeChip(call)),
        DataCell(
          Align(
            alignment: Alignment.centerRight,
            child: Text(_formatDuration(call.durationSeconds)),
          ),
        ),
        DataCell(Text(_formatCallWhen(call))),
        DataCell(_recordingTableCell(call)),
        DataCell(_leadTableCell(call)),
        DataCell(_callTableActions(call)),
      ],
    );
  }

  Widget _tableText(String value, {required double maxWidth}) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
    );
  }

  Widget _callTypeChip(DeviceCallLog call) {
    final variant = switch (call.type) {
      DeviceCallType.incoming => AppChipVariant.success,
      DeviceCallType.outgoing => AppChipVariant.info,
      DeviceCallType.missed ||
      DeviceCallType.rejected ||
      DeviceCallType.blocked => AppChipVariant.danger,
      DeviceCallType.voicemail ||
      DeviceCallType.unknown => AppChipVariant.neutral,
    };
    return AppChip(
      // Decision 26-Aug-2026 (P3-19): the raw Android CallLog TYPE integer is no longer shown to
      // the agent — it is a technical diagnostic with no user value, and 100/101 are now mapped.
      // It survives where it belongs: the rate-limited AnvatrixCallType log on the device.
      label: call.typeLabel,
      variant: variant,
      icon: _typeIcon(call.type),
      dense: true,
    );
  }

  Widget _recordingTableCell(DeviceCallLog call) {
    final recording = call.recording;
    // A server-history row's uploaded recording is playable via the ACTION column — the cell,
    // filter, KPI and action must agree about the same row (review 23-Jul-2026).
    if (recording == null && call.hasServerRecording) {
      return const AppChip(
        label: 'Synced',
        variant: AppChipVariant.success,
        icon: Icons.cloud_done_outlined,
        dense: true,
      );
    }
    if (recording == null) {
      return const AppChip(
        label: 'None',
        variant: AppChipVariant.neutral,
        icon: Icons.mic_off_outlined,
        dense: true,
      );
    }
    return Tooltip(
      message: _recordingTooltip(recording),
      child: const AppChip(
        label: 'Recorded',
        variant: AppChipVariant.success,
        icon: Icons.graphic_eq_rounded,
        dense: true,
      ),
    );
  }

  Widget _leadTableCell(DeviceCallLog call) {
    if (call.number.trim().isEmpty) {
      return const AppChip(
        label: 'Unavailable',
        variant: AppChipVariant.neutral,
        icon: Icons.phone_disabled_outlined,
        dense: true,
      );
    }
    final match = _leadMatches[call.number];
    if (match != null) return StageChip(match.lifecycleStage);
    return const AppChip(
      label: 'Not linked',
      variant: AppChipVariant.warning,
      icon: Icons.person_add_alt_1_outlined,
      dense: true,
    );
  }

  Widget _callTableActions(DeviceCallLog call) {
    final match = _leadMatches[call.number];
    final isPlaying =
        _activeRecId == call.deviceCallId &&
        _recState == CallPlayerState.playing;
    return Wrap(
      spacing: 0,
      children: [
        if (call.number.trim().isNotEmpty)
          IconButton(
            tooltip: match == null ? 'Add lead' : 'Open lead',
            icon: Icon(
              match == null
                  ? Icons.person_add_alt_1_outlined
                  : Icons.open_in_new_rounded,
              size: 19,
            ),
            onPressed: () =>
                match == null ? _addAsLead(call) : _openExistingLead(match.id),
          ),
        if (call.recording != null || call.hasServerRecording)
          IconButton(
            tooltip: isPlaying ? 'Pause recording' : 'Play recording',
            icon: Icon(
              isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              size: 20,
            ),
            onPressed: () => _onRecPlay(call),
          ),
        if (call.recording != null)
          IconButton(
            tooltip: 'Recording details',
            icon: const Icon(Icons.policy_outlined, size: 19),
            onPressed: () => _openRecordingDetails(call),
          ),
      ],
    );
  }

  Future<void> _openRecordingDetails(DeviceCallLog call) async {
    await showAppSideSheet<void>(
      context,
      child: Builder(
        builder: (sheetContext) => AppSideSheetScaffold(
          title: 'Recording details',
          onClose: () => Navigator.of(sheetContext).pop(),
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  _contactLabel(call),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: sheetContext.colors.textSecondary,
                    fontSize: 12.5,
                  ),
                ),
                const SizedBox(height: AppSpacing.lg),
                _recordingDetails(call),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _callSliver() {
    final visible = _filteredCalls;
    if (visible.isEmpty) {
      return SliverToBoxAdapter(
        child: _pageBlock(_fullState(_emptyDayState())),
      );
    }

    return InMemoryWindowedSliverList<DeviceCallLog>(
      controller: _compactController,
      refreshKey: Object.hashAll([
        _calls,
        _serverDayCalls.length,
        _selectedDay,
        _leadMatches,
        _query,
        _filter,
        _durationFilter,
        _recordingFilter,
        _leadFilter,
        _installCutoffMs,
      ]),
      items: visible,
      separatorHeight: AppSpacing.sm,
      itemBuilder: (_, call, _) => _pageBlock(_callTile(call)),
    );
  }

  Widget _callTile(DeviceCallLog call) {
    final colors = context.colors;
    final accent = _typeColor(call.type);
    final recording = _isRecordableDeviceCallType(call.type)
        ? call.recording
        : null;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.lg),
      decoration: BoxDecoration(
        color: colors.surface,
        borderRadius: BorderRadius.circular(AppRadius.lg),
        border: Border.all(color: colors.softBorder),
        boxShadow: colors.isDark ? null : AppShadow.sm,
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final narrow = constraints.maxWidth < 620;
          final leading = Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(AppRadius.md),
            ),
            child: Icon(_typeIcon(call.type), color: accent, size: 21),
          );
          final identity = Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _contactLabel(call),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  call.number.isEmpty ? 'Private or unavailable' : call.number,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: colors.textSecondary, fontSize: 13),
                ),
              ],
            ),
          );
          final meta = Wrap(
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            alignment: narrow ? WrapAlignment.start : WrapAlignment.end,
            children: [
              _TypeChip(call: call),
              _MetaChip(
                icon: Icons.timer_outlined,
                label: _formatDuration(call.durationSeconds),
              ),
              _MetaChip(
                icon: Icons.event_outlined,
                label: _formatCallWhen(call),
              ),
              if (recording != null)
                _MetaChip(
                  icon: Icons.graphic_eq_rounded,
                  label: _recordingLabel(recording),
                  color: AppColors.secondary,
                  tooltip: _recordingTooltip(recording),
                ),
              if (call.isServerHistory)
                const _MetaChip(
                  icon: Icons.cloud_done_outlined,
                  label: 'Synced',
                  color: AppColors.secondary,
                  tooltip:
                      'From your synced history — this call is no longer on this phone.',
                ),
            ],
          );
          final content = narrow
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        leading,
                        const SizedBox(width: AppSpacing.md),
                        identity,
                      ],
                    ),
                    const SizedBox(height: AppSpacing.md),
                    meta,
                  ],
                )
              : Row(
                  children: [
                    leading,
                    const SizedBox(width: AppSpacing.md),
                    identity,
                    const SizedBox(width: AppSpacing.md),
                    Expanded(
                      flex: 2,
                      child: Align(
                        alignment: Alignment.centerRight,
                        child: meta,
                      ),
                    ),
                  ],
                );
          final leadAction = _leadActionRow(call);
          if (recording == null &&
              leadAction == null &&
              !call.hasServerRecording) {
            return content;
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              content,
              if (leadAction != null) ...[
                const SizedBox(height: AppSpacing.md),
                leadAction,
              ],
              if (recording != null) ...[
                const SizedBox(height: AppSpacing.md),
                Divider(height: 1, color: colors.softBorder),
                const SizedBox(height: AppSpacing.md),
                _recordingDetails(call),
              ] else if (call.hasServerRecording) ...[
                const SizedBox(height: AppSpacing.md),
                Divider(height: 1, color: colors.softBorder),
                const SizedBox(height: AppSpacing.md),
                _recPlayerControl(call),
              ],
            ],
          );
        },
      ),
    );
  }

  /// Part B — the per-call lead affordance: an "Already a lead" flag (tap → open the
  /// 360° profile) when the dialed number is an existing customer, or an "Add as lead"
  /// button for an unknown number. Returns null for a private/blank number (nothing to
  /// flag or create) so the tile stays compact.
  Widget? _leadActionRow(DeviceCallLog call) {
    final colors = context.colors;
    final number = call.number.trim();
    if (number.isEmpty) return null;
    final match = _leadMatches[number];
    if (match != null) {
      return InkWell(
        onTap: () => _openExistingLead(match.id),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Row(
            children: [
              Icon(
                Icons.how_to_reg_rounded,
                size: 18,
                color: stageInk(match.lifecycleStage),
              ),
              const SizedBox(width: AppSpacing.sm),
              Flexible(
                child: Text(
                  'Already a lead',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textSecondary,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              const SizedBox(width: AppSpacing.sm),
              StageChip(match.lifecycleStage),
              const Spacer(),
              Icon(
                Icons.chevron_right_rounded,
                size: 20,
                color: colors.textSecondary,
              ),
            ],
          ),
        ),
      );
    }
    // A small, left-aligned text action (not a full-width button) so it sits tidily on its own
    // row and never overlaps the meta chips — tap the text to open the prefilled Add-lead sheet.
    return Align(
      alignment: Alignment.centerLeft,
      child: InkWell(
        onTap: () => _addAsLead(call),
        borderRadius: BorderRadius.circular(AppRadius.md),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: AppSpacing.sm,
            vertical: 6,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.person_add_alt_1_rounded,
                size: 16,
                color: AppColors.primary,
              ),
              const SizedBox(width: AppSpacing.xs),
              Text(
                'Add lead',
                style: TextStyle(
                  color: AppColors.primary,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Open an existing lead's 360° profile; refresh the badges on return in case the
  /// lifecycle stage changed inside the sheet.
  Future<void> _openExistingLead(String id) async {
    await openCustomerSheet(context, id);
    if (mounted) await _refreshLeadMatches();
  }

  /// Promote an unknown dialed number to a lead — opens the Add-lead sheet prefilled
  /// with the number + device contact name. On save, re-run the lookup so this tile
  /// flips to the "Already a lead" flag.
  Future<void> _addAsLead(DeviceCallLog call) async {
    final saved = await openAddLeadSheet(
      context,
      seedPhone: call.number.trim(),
      seedName: call.cachedName?.trim(),
    );
    if (saved == true && mounted) await _refreshLeadMatches();
  }

  CallAudioHandle _ensureRecPlayer() {
    final existing = _recPlayer;
    if (existing != null) return existing;
    final p = (widget.audioFactory ?? JustAudioCallPlayer.new)();
    _recStateSub = p.stateStream.listen((s) {
      if (mounted) setState(() => _recState = s);
    });
    _recPosSub = p.positionStream.listen((pos) {
      if (mounted) setState(() => _recPos = pos);
    });
    _recDurSub = p.durationStream.listen((d) {
      if (mounted) setState(() => _recDur = d ?? Duration.zero);
    });
    _recPlayer = p;
    return p;
  }

  /// Play (or toggle) the agent's OWN local OEM recording file straight from the device — no upload
  /// or presigned URL needed. Switching calls stops the current one first so two never overlap.
  /// Server-history rows (23-Jul-2026 merge) stream their uploaded recording instead via a fresh
  /// presigned URL — same player, same states, so the two sources can never overlap either.
  Future<void> _onRecPlay(DeviceCallLog call) async {
    if (call.isServerHistory) return _onServerRecPlay(call);
    final recording = call.recording;
    if (recording == null || !_isRecordableDeviceCallType(call.type)) return;
    final id = call.deviceCallId;
    final player = _ensureRecPlayer();
    if (_activeRecId == id && _recErrorId == null) {
      if (_recState == CallPlayerState.playing) {
        await player.pause();
      } else if (_recState == CallPlayerState.completed) {
        await player.seek(Duration.zero);
        unawaited(player.play());
      } else {
        unawaited(player.play());
      }
      return;
    }
    await player.stop();
    if (!mounted) return;
    setState(() {
      _activeRecId = id;
      _recErrorId = null;
      _recLoading = true;
      _recPos = Duration.zero;
      _recDur = Duration.zero;
    });
    try {
      final contentUri = recording.contentUri;
      if (contentUri != null && contentUri.isNotEmpty) {
        await player.setUrl(contentUri);
      } else {
        await player.setFilePath(recording.path);
      }
      if (!mounted || _activeRecId != id) return;
      setState(() => _recLoading = false);
      unawaited(player.play());
    } catch (_) {
      if (!mounted || _activeRecId != id) return;
      setState(() {
        _recLoading = false;
        _recErrorId = id;
      });
    }
  }

  /// Stream a SERVER-history row's uploaded recording (fresh presigned URL on every tap —
  /// mirrors the web report player). Reuses the one page player + state machine.
  Future<void> _onServerRecPlay(DeviceCallLog call) async {
    final serverId = call.serverCallId;
    if (serverId == null || !call.hasServerRecording) return;
    final id = call.deviceCallId;
    final player = _ensureRecPlayer();
    if (_activeRecId == id && _recErrorId == null) {
      if (_recState == CallPlayerState.playing) {
        await player.pause();
      } else if (_recState == CallPlayerState.completed) {
        await player.seek(Duration.zero);
        unawaited(player.play());
      } else {
        unawaited(player.play());
      }
      return;
    }
    await player.stop();
    if (!mounted) return;
    setState(() {
      _activeRecId = id;
      _recErrorId = null;
      _recLoading = true;
      _recPos = Duration.zero;
      _recDur = Duration.zero;
    });
    try {
      final api = widget.reportApi ?? context.read<CallLogApi>();
      final url = await api.fetchRecordingUrl(serverId);
      if (!mounted || _activeRecId != id) return;
      await player.setUrl(url);
      if (!mounted || _activeRecId != id) return;
      setState(() => _recLoading = false);
      unawaited(player.play());
    } catch (_) {
      if (!mounted || _activeRecId != id) return;
      setState(() {
        _recLoading = false;
        _recErrorId = id;
      });
    }
  }

  String _clock(int ms) {
    final s = (ms / 1000).round();
    return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
  }

  /// The compact play/pause + scrubber row for an agent's local recording, shown atop
  /// [_recordingDetails]. Falls back to a Retry row if the local file can't be decoded/found.
  Widget _recPlayerControl(DeviceCallLog call) {
    final colors = context.colors;
    final id = call.deviceCallId;
    final isActive = _activeRecId == id;
    if (_recErrorId == id) {
      return Row(
        children: [
          const Icon(
            Icons.error_outline_rounded,
            size: 16,
            color: AppColors.error,
          ),
          const SizedBox(width: AppSpacing.sm),
          const Expanded(
            child: Text(
              "Couldn't play this recording file.",
              style: TextStyle(color: AppColors.errorInk, fontSize: 12.5),
            ),
          ),
          TextButton(
            onPressed: () => _onRecPlay(call),
            child: const Text('Retry'),
          ),
        ],
      );
    }
    final loading = isActive && _recLoading;
    final buffering = isActive && _recState == CallPlayerState.loading;
    final playing = isActive && _recState == CallPlayerState.playing;
    final durMs = isActive && _recDur.inMilliseconds > 0
        ? _recDur.inMilliseconds
        : (call.recording?.durationMs ?? 0);
    final posMs = isActive
        ? _recPos.inMilliseconds.clamp(0, durMs == 0 ? 0 : durMs)
        : 0;
    return Row(
      children: [
        IconButton(
          key: ValueKey('call-rec-play-$id'),
          tooltip: playing ? 'Pause' : 'Play recording',
          visualDensity: VisualDensity.compact,
          onPressed: (loading || buffering) ? null : () => _onRecPlay(call),
          icon: (loading || buffering)
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : Icon(
                  playing ? Icons.pause_circle_filled : Icons.play_circle_fill,
                  color: AppColors.primary,
                  size: 30,
                ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 12),
            ),
            child: Slider(
              value: posMs.toDouble(),
              max: durMs <= 0 ? 1 : durMs.toDouble(),
              onChanged: (isActive && durMs > 0)
                  ? (v) => _recPlayer?.seek(Duration(milliseconds: v.round()))
                  : null,
            ),
          ),
        ),
        const SizedBox(width: AppSpacing.sm),
        Text(
          isActive && durMs > 0
              ? '${_clock(posMs)} / ${_clock(durMs)}'
              : _clock(call.recording?.durationMs ?? 0),
          style: TextStyle(color: colors.textSecondary, fontSize: 12),
        ),
      ],
    );
  }

  Widget _recordingDetails(DeviceCallLog call) {
    final colors = context.colors;
    final recording = call.recording!;
    final disclosureRequired =
        _tenantSettings?.recordingDisclosureRequired ?? false;
    final durationMs = recording.durationMs;
    final tooShort =
        disclosureRequired && (durationMs == null || durationMs < 3000);
    final disclosureConfigured =
        _tenantSettings?.recordingDisclosureConfigured ?? false;
    final autoAttest = _tenantSettings?.recordingDisclosureAutoAttest ?? false;
    final attested = _attestedDeviceCallIds.contains(call.deviceCallId);
    // A regulated + preamble-configured recording uploads only once it carries proof. With
    // auto-attest ON the app stamps that proof for the agent, so nothing is "needed"; otherwise we
    // surface "Attestation needed" (with an inline action) until they attest. Too-short recordings
    // are a hard block neither path can lift, and missed calls have no recording to upload.
    final needsAttestation =
        disclosureRequired &&
        disclosureConfigured &&
        !tooShort &&
        !attested &&
        !autoAttest &&
        _isRecordableDeviceCallType(call.type);
    final String statusLabel;
    final Color? statusColor;
    if (!disclosureRequired) {
      statusLabel = 'Disclosure optional';
      statusColor = null;
    } else if (tooShort) {
      statusLabel = 'Too short for disclosure';
      statusColor = AppColors.warning;
    } else if (!disclosureConfigured) {
      statusLabel = 'Preamble missing';
      statusColor = AppColors.warning;
    } else if (autoAttest) {
      statusLabel = 'Disclosure auto';
      statusColor = AppColors.success;
    } else if (attested) {
      statusLabel = 'Disclosure attested';
      statusColor = AppColors.success;
    } else {
      statusLabel = 'Attestation needed';
      statusColor = AppColors.warning;
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final narrow = constraints.maxWidth < 640;
        final name = Row(
          children: [
            Icon(
              Icons.audio_file_outlined,
              size: 18,
              color: colors.textTertiary,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                recording.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 13,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        );
        final chips = Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          alignment: narrow ? WrapAlignment.start : WrapAlignment.end,
          children: [
            _MetaChip(
              icon: Icons.sd_storage_outlined,
              label: _formatBytes(recording.sizeBytes),
            ),
            _MetaChip(
              icon: Icons.sync_alt_rounded,
              label: 'Matched ${_formatDurationMs(recording.matchedDeltaMs)}',
            ),
            _MetaChip(
              icon: Icons.policy_outlined,
              label: statusLabel,
              color: statusColor,
            ),
          ],
        );
        final header = narrow
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  name,
                  const SizedBox(height: AppSpacing.sm),
                  chips,
                ],
              )
            : Row(
                children: [
                  Expanded(child: name),
                  const SizedBox(width: AppSpacing.md),
                  Flexible(child: chips),
                ],
              );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Play the agent's own local recording right here (no upload needed).
            _recPlayerControl(call),
            const SizedBox(height: AppSpacing.xs),
            header,
            if (needsAttestation) ...[
              const SizedBox(height: AppSpacing.sm),
              Align(
                alignment: Alignment.centerLeft,
                child: AppButton(
                  label: 'Attest & enable upload',
                  icon: Icons.verified_user_outlined,
                  variant: AppButtonVariant.secondary,
                  keepLabelOnMobile: true,
                  onPressed: _savingAttestation
                      ? null
                      : () => _attestDisclosure([call]),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _fullState(Widget child) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xl),
        child: child,
      ),
    );
  }

  Color _typeColor(DeviceCallType type) => switch (type) {
    DeviceCallType.incoming => AppColors.success,
    DeviceCallType.outgoing => AppColors.accentBlue,
    DeviceCallType.missed => AppColors.error,
    DeviceCallType.rejected => AppColors.warning,
    DeviceCallType.blocked => AppColors.secondary,
    DeviceCallType.voicemail => AppColors.accentViolet,
    DeviceCallType.unknown => AppColors.tertiary,
  };

  IconData _typeIcon(DeviceCallType type) => switch (type) {
    DeviceCallType.incoming => Icons.call_received_rounded,
    DeviceCallType.outgoing => Icons.call_made_rounded,
    DeviceCallType.missed => Icons.call_missed_rounded,
    DeviceCallType.rejected => Icons.phone_disabled_rounded,
    DeviceCallType.blocked => Icons.block_rounded,
    DeviceCallType.voicemail => Icons.voicemail_rounded,
    DeviceCallType.unknown => Icons.help_outline_rounded,
  };

  String _recordingLabel(DeviceRecordingMatch recording) {
    final duration = recording.durationMs;
    if (duration == null) return 'Recording matched';
    return 'Recording ${_formatDurationMs(duration)}';
  }

  String _recordingTooltip(DeviceRecordingMatch recording) {
    final lines = [
      recording.fileName,
      '${_formatBytes(recording.sizeBytes)} - ${recording.mimeType}',
      'Matched ${_formatDurationMs(recording.matchedDeltaMs)} from call time',
      if (recording.counterpartNumber.isNotEmpty)
        'Number: ${recording.counterpartNumber}',
      'Recorded: ${_formatDate(recording.timestamp)}',
    ];
    return lines.join('\n');
  }

  String _formatDuration(int totalSeconds) {
    if (totalSeconds <= 0) return '0s';
    final hours = totalSeconds ~/ 3600;
    final minutes = (totalSeconds % 3600) ~/ 60;
    final seconds = totalSeconds % 60;
    if (hours > 0) return '${hours}h ${minutes}m';
    if (minutes > 0) return '${minutes}m ${seconds}s';
    return '${seconds}s';
  }

  String _formatDurationMs(int milliseconds) {
    if (milliseconds <= 0) return '0s';
    final seconds = (milliseconds / 1000).round();
    return _formatDuration(seconds);
  }

  String _formatBytes(int bytes) {
    if (bytes <= 0) return '0 B';
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB';
    final mb = kb / 1024;
    return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
  }

  String _formatRelativeTime(DateTime? value) {
    if (value == null) return 'not yet';
    final diff = DateTime.now().difference(value);
    if (diff.isNegative || diff.inSeconds < 45) return 'just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes} min ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';
    return _formatDate(value);
  }

  String _formatRetryDelay(DateTime nextRetryAt) {
    final remaining = nextRetryAt.difference(DateTime.now());
    if (remaining <= Duration.zero) return 'now';
    if (remaining.inMinutes < 1) return '${remaining.inSeconds + 1}s';
    if (remaining.inHours < 1) return '${remaining.inMinutes + 1} min';
    return '${remaining.inHours + 1}h';
  }

  LeadPhoneMatch? _leadFor(DeviceCallLog call) {
    final number = call.number.trim();
    if (number.isEmpty) return null;
    return _leadMatches[number];
  }

  static String? _nonEmptyText(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return null;
    return trimmed;
  }

  /// CONTACT label: the CRM lead name first, then the device's cached name,
  /// then 'Unknown number' (the number keeps its own column). Matches the
  /// backend CSV export's CRM-name-first rule.
  String _contactLabel(DeviceCallLog call) {
    return _nonEmptyText(_leadFor(call)?.name) ??
        _nonEmptyText(call.cachedName) ??
        'Unknown number';
  }

  // Canonical dd-MMM-yyyy + hh:mm AM/PM, keeping the friendly
  // Today/Yesterday prefix for the two most common cases.
  String _formatDate(DateTime value) {
    final local = value.toLocal();
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final day = DateTime(local.year, local.month, local.day);
    if (day == today) return 'Today ${formatTime(local)}';
    if (day == today.subtract(const Duration(days: 1))) {
      return 'Yesterday ${formatTime(local)}';
    }
    return formatDateTime(local);
  }

  /// DATE label from the hangup clock: the start (falling back to the
  /// Android DATE when no native timing exists), plus ' – end' when the end
  /// differs by at least one minute (time only when on the same day).
  String _formatCallWhen(DeviceCallLog call) {
    final startLabel = _formatDate(call.displayStartedAt);
    final endedAt = call.endedAt;
    if (endedAt == null) return startLabel;
    final start = call.displayStartedAt.toLocal();
    final end = endedAt.toLocal();
    if (start.year == end.year &&
        start.month == end.month &&
        start.day == end.day &&
        start.hour == end.hour &&
        start.minute == end.minute) {
      return startLabel;
    }
    final sameDay =
        start.year == end.year &&
        start.month == end.month &&
        start.day == end.day;
    final endLabel = sameDay ? formatTime(end) : _formatDate(endedAt);
    return '$startLabel – $endLabel';
  }
}

class _TypeChip extends StatelessWidget {
  const _TypeChip({required this.call});

  final DeviceCallLog call;

  @override
  Widget build(BuildContext context) {
    final color = switch (call.type) {
      DeviceCallType.incoming => AppColors.success,
      DeviceCallType.outgoing => AppColors.accentBlue,
      DeviceCallType.missed => AppColors.error,
      DeviceCallType.rejected => AppColors.warning,
      DeviceCallType.blocked => AppColors.secondary,
      DeviceCallType.voicemail => AppColors.accentViolet,
      DeviceCallType.unknown => AppColors.tertiary,
    };
    return _MetaChip(
      icon: switch (call.type) {
        DeviceCallType.incoming => Icons.call_received_rounded,
        DeviceCallType.outgoing => Icons.call_made_rounded,
        DeviceCallType.missed => Icons.call_missed_rounded,
        DeviceCallType.rejected => Icons.phone_disabled_rounded,
        DeviceCallType.blocked => Icons.block_rounded,
        DeviceCallType.voicemail => Icons.voicemail_rounded,
        DeviceCallType.unknown => Icons.help_outline_rounded,
      },
      // Decision 26-Aug-2026 (P3-19): the raw Android CallLog TYPE integer is no longer shown to
      // the agent — it is a technical diagnostic with no user value, and 100/101 are now mapped.
      // It survives where it belongs: the rate-limited AnvatrixCallType log on the device.
      label: call.typeLabel,
      color: color,
    );
  }
}

class _MetaChip extends StatelessWidget {
  const _MetaChip({
    required this.icon,
    required this.label,
    this.color,
    this.tooltip,
  });

  final IconData icon;
  final String label;
  final Color? color;
  final String? tooltip;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final rawColor = color;
    final accent = rawColor == null ? colors.textSecondary : _inkFor(rawColor);
    final chip = Container(
      constraints: const BoxConstraints(maxWidth: 220),
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.sm,
        vertical: 4,
      ),
      decoration: BoxDecoration(
        color: (rawColor ?? colors.surfaceMuted).withValues(
          alpha: rawColor == null ? 1 : 0.10,
        ),
        borderRadius: BorderRadius.circular(AppRadius.pill),
        border: Border.all(
          color: rawColor == null
              ? colors.softBorder
              : rawColor.withValues(alpha: 0.24),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: accent),
          const SizedBox(width: AppSpacing.xs),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: rawColor == null ? colors.textSecondary : accent,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
    final message = tooltip?.trim();
    if (message == null || message.isEmpty) return chip;
    return Tooltip(message: message, child: chip);
  }

  Color _inkFor(Color raw) {
    if (raw == AppColors.success) return AppColors.successInk;
    if (raw == AppColors.warning || raw == AppColors.tertiary) {
      return AppColors.tertiaryInk;
    }
    if (raw == AppColors.error || raw == AppColors.accentPink) {
      return AppColors.errorInk;
    }
    if (raw == AppColors.secondary) return AppColors.secondaryInk;
    if (raw == AppColors.accentBlue) return AppColors.primary;
    return raw;
  }
}
