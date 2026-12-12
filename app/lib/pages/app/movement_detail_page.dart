import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:provider/provider.dart';

import '../../core/date_format.dart';
import '../../core/duration_format.dart';
import '../../core/hrms_clay.dart';
import '../../core/nav_source.dart';
import '../../core/responsive.dart';
import '../../core/snackbars.dart';
import '../../core/theme.dart';
import '../../models/movement_request.dart';
import '../../models/movement_route_geometry.dart';
import '../../models/punch_result.dart';
import '../../services/api_client.dart';
import '../../services/attendance_api.dart';
import '../../services/call_log_bridge.dart';
import '../../services/movement_api.dart';
import '../../services/movement_lifecycle_coordinator.dart';
import '../../services/movement_tracker.dart';
import '../../state/app_state.dart';
import '../../widgets/app_action_row.dart';
import '../../widgets/app_button.dart';
import '../../widgets/app_chip.dart';
import '../../widgets/app_confirm.dart';
import '../../widgets/app_error_state.dart';
import '../../widgets/app_side_sheet.dart';
import '../../widgets/brand_loading_view.dart';
import '../../widgets/employee_label.dart';
import '../../widgets/movement_timeline.dart';
import '../../widgets/movement_trail_map.dart';
import '../../widgets/movement_ui.dart';
import '../../widgets/stat_grid.dart';
import 'app_shell.dart';

/// The page header that carries the W4 workforce body inset
/// (`context.workforceHeaderPadding`, `D-401`, frames Trip detail `505:2548` /
/// DARK `505:2672`, both at 390). Keyed so the banded gutter is measurable from
/// a test rather than inferred from a screenshot.
const Key movementDetailHeaderKey = ValueKey<String>('movement-detail-header');

/// Everything under that header — the workspace nav, the workflow strip, the
/// request card, the trail map and the timeline — at
/// `context.workforceBodyPadding`. Keyed separately so a body that kept the old
/// `EdgeInsets.all(AppSpacing.lg)` cannot hide behind a correct header.
const Key movementDetailBodyKey = ValueKey<String>('movement-detail-body');

/// The movement request detail + live trail (GPStacking Phase 2). Role-OPEN route
/// (`/app/movement/:id`): the requester sees their own; an approver sees what they can act on; the
/// backend 404s an out-of-scope id (so this is defence-in-depth, not the gate). Shows the request,
/// the trip session + stats, the breadcrumb [MovementTrailMap], and the applicable action —
/// Start (owner, approved, not yet started) · Complete (owner, active) · Force-stop (manager, active,
/// someone else's) · Mark reviewed (manager, ended, unreviewed).
class MovementDetailPage extends StatefulWidget {
  const MovementDetailPage({
    super.key,
    required this.id,
    this.inSheet = false,
    this.onChanged,
  });
  final String id;

  /// True when opened as a right side-sheet (row tap on a board) rather than a full route (deep link).
  final bool inSheet;

  /// Fires the instant an in-sheet action (start / complete / force-stop / review) succeeds, so the
  /// opener board can refresh immediately.
  final VoidCallback? onChanged;

  @override
  State<MovementDetailPage> createState() => _MovementDetailPageState();
}

class _MovementDetailPageState extends State<MovementDetailPage>
    with WidgetsBindingObserver {
  MovementRequest? _request;
  MovementTrail? _trail;
  bool _loading = true;
  String? _error;
  bool _busy = false;
  bool _didInit = false;
  bool _changed = false;
  bool _fetching = false;
  bool _reconnectNeeded = false;
  bool _foreground = true;
  MovementCollectorStatusResult? _collectorHealth;
  Duration? _serverClockOffset;
  Timer? _durationTicker;
  Timer? _activeRefreshTimer;

  // Start-readiness (owner + approved + not started): the three facts the
  // employee needs BEFORE Start can succeed — on duty, consent, phone.
  TodayStatus? _dutyToday;
  ({bool consented, bool available})? _consent;
  MovementTrackingPreflightResult? _phonePreflight;
  bool _readinessAttempted = false;
  bool _readinessLoading = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _durationTicker?.cancel();
    _activeRefreshTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _foreground = true;
      // Unlock/resume only reconciles the server trail and native health. It
      // must never mint a token or call `/start` merely because the screen woke.
      _configureDurationTicker(_trail?.session);
      _configureActiveRefresh(_trail);
      unawaited(_fetch(silent: true));
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive ||
        state == AppLifecycleState.detached) {
      _foreground = false;
      _durationTicker?.cancel();
      _durationTicker = null;
      _activeRefreshTimer?.cancel();
      _activeRefreshTimer = null;
    }
  }

  // A mutation happened → the opener (list/board) must refresh. We notify LIVE via [onChanged] and
  // again via the popped result on close (scrim / back / ESC drop the popped value, so we do both).
  void _markChanged() {
    _changed = true;
    widget.onChanged?.call();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_didInit) return;
    _didInit = true;
    _fetch();
  }

  Future<void> _fetch({bool silent = false}) async {
    if (_fetching || !mounted) return;
    _fetching = true;
    if (!silent || _request == null) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final api = context.read<MovementApi>();
      final req = await api.requestById(widget.id);
      // The trail is only meaningful once started; a 404/older request still shows the header.
      final trail = await api.trail(widget.id);
      if (!mounted) return;
      setState(() {
        _request = req;
        _trail = trail;
        _loading = false;
        _error = null;
        _syncServerClock(trail.serverTime);
      });
      _configureDurationTicker(trail.session);
      _configureActiveRefresh(trail);
      unawaited(_reconcileCollectorStatus(req, trail.session));
      unawaited(_loadStartReadiness(req, trail.session));
    } on DioException catch (e) {
      if (!mounted) return;
      if (!silent || _request == null) {
        setState(() {
          _loading = false;
          _error = e.response?.statusCode == 404
              ? 'This movement request is not available.'
              : (e.type == DioExceptionType.connectionError
                    ? 'Could not reach the server. Check your connection and retry.'
                    : 'Could not load this movement. Please try again.');
        });
      }
    } catch (_) {
      if (!mounted) return;
      if (!silent || _request == null) {
        setState(() {
          _loading = false;
          _error = 'Could not load this movement. Please try again.';
        });
      }
    } finally {
      _fetching = false;
    }
  }

  void _syncServerClock(DateTime? serverTime) {
    if (serverTime == null) return;
    _serverClockOffset = serverTime.toUtc().difference(DateTime.now().toUtc());
  }

  DateTime get _serverNow =>
      DateTime.now().toUtc().add(_serverClockOffset ?? Duration.zero);

  void _configureDurationTicker(MovementSession? session) {
    _durationTicker?.cancel();
    _durationTicker = null;
    if (session?.isActive != true || !mounted || !_foreground) return;
    _durationTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  void _configureActiveRefresh(MovementTrail? trail) {
    _activeRefreshTimer?.cancel();
    _activeRefreshTimer = null;
    if (trail?.session?.isActive != true || !mounted || !_foreground) return;
    final seconds = trail!.expectedIntervalS.clamp(5, 15);
    _activeRefreshTimer = Timer.periodic(Duration(seconds: seconds), (_) {
      unawaited(_fetch(silent: true));
    });
  }

  Future<void> _reconcileCollectorStatus(
    MovementRequest request,
    MovementSession? session,
  ) async {
    final me = context.read<AppState>().currentUser;
    final ownsActiveSession =
        request.requestedByUserId == me?.id && session?.isActive == true;
    if (!ownsActiveSession || session == null) {
      if (mounted && (_reconnectNeeded || _collectorHealth != null)) {
        setState(() {
          _reconnectNeeded = false;
          _collectorHealth = null;
        });
      }
      return;
    }
    final health = await MovementTracker.status(sessionId: session.id);
    if (!mounted || _trail?.session?.id != session.id) return;
    setState(() {
      _collectorHealth = health;
      _reconnectNeeded = health.canReconnect;
    });
  }

  /// Best-effort probes for the pre-start readiness section. Read-only: no
  /// permission prompts, no server mutation. A failed probe renders as
  /// "Could not check", never as a fake healthy state.
  Future<void> _loadStartReadiness(
    MovementRequest request,
    MovementSession? session,
  ) async {
    final me = context.read<AppState>().currentUser;
    final canStart =
        request.requestedByUserId == me?.id &&
        request.status == 'approved' &&
        session == null;
    if (!canStart) {
      if (mounted && _readinessAttempted) {
        setState(() {
          _readinessAttempted = false;
          _dutyToday = null;
          _consent = null;
          _phonePreflight = null;
        });
      }
      return;
    }
    if (_readinessLoading) return;
    _readinessLoading = true;
    try {
      TodayStatus? today;
      ({bool consented, bool available})? consent;
      try {
        today = await context.read<AttendanceApi>().today();
      } catch (_) {
        /* row shows "Could not check" */
      }
      if (!mounted) return;
      try {
        consent = await context.read<MovementApi>().getConsent();
      } catch (_) {
        /* row shows "Could not check" */
      }
      final phone = MovementTracker.isAndroidSupported
          ? await MovementTracker.preflight()
          : null;
      if (!mounted || _trail?.session != null) return;
      setState(() {
        _dutyToday = today;
        _consent = consent;
        _phonePreflight = phone;
        _readinessAttempted = true;
      });
    } finally {
      _readinessLoading = false;
    }
  }

  Future<void> _run(
    Future<void> Function(MovementApi api) action,
    String okMsg,
  ) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action(context.read<MovementApi>());
      if (!mounted) return;
      _markChanged();
      AppSnack.success(context, okMsg);
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(context, _friendly(code, e));
      // 409 = raced, 404 = the session/request is gone (e.g. out of review
      // scope) — both messages promise a resync, so actually resync.
      if (e.response?.statusCode == 409 || e.response?.statusCode == 404) {
        await _fetch();
      }
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(
        context,
        'Could not complete that action. Please try again.',
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _friendly(String? code, DioException e) {
    switch (code) {
      case 'not_on_duty':
        return 'Punch in at your branch first, then start the movement.';
      case 'not_approved':
        return 'This request is not approved.';
      case 'already_tracking':
        return 'You already have a movement in progress.';
      case 'no_active_session':
        return 'This trip is no longer active — refreshing.';
      case 'consent_not_available':
        return 'Tracking setup is incomplete. Ask an admin to finish the DPDP consent migration.';
      case 'movement_device_not_enrolled':
        return 'This phone could not refresh its tracking credential. Check your internet and tap Start again.';
      case 'collector_device_mismatch':
        return 'Another installation of the app is tracking this trip (after a reinstall or on a second phone). Tap Complete to end it, or ask a manager to force-stop it.';
      case 'not_migrated':
        return 'Tracking setup is incomplete on the server. Ask an admin to run the pending migrations.';
      case 'owner_cannot_track':
        return 'The owner account is never tracked, so it cannot start trips.';
      case 'too_many_requests':
        return 'Too many attempts — wait a moment and try again.';
      case 'request_not_found':
        return 'This movement request is not available.';
      case 'session_not_found':
        return 'This trip session is not available — refreshing.';
      case 'invalid_id':
      case 'invalid_body':
        return 'This app version sent an unexpected request. Update the Anvatrix app and try again.';
      default:
        return e.type == DioExceptionType.connectionError
            ? 'No connection — check your network and try again.'
            : 'Could not complete that action. Please try again.';
    }
  }

  Future<void> _start() async {
    if (_busy) return;
    // Latch BEFORE the async preflight: a double-tap during the preflight
    // await must never run two concurrent start + self-heal cycles.
    setState(() => _busy = true);
    try {
      if (!await _ensurePhoneReady()) return;
      if (!mounted) return;
      final api = context.read<MovementApi>();
      final baseUrl = context.read<ApiClient>().dio.options.baseUrl;
      final r = await api.start(widget.id);
      // Hand the session's upload token + cadence to the native Android foreground collector. No-op on
      // web (the trip exists server-side; the employee's PHONE does the collecting).
      final native = await MovementTracker.start(
        sessionId: r.sessionId,
        baseUrl: baseUrl,
        token: r.movementToken,
        intervalMs: r.intervalMs,
        batchMax: r.batchMax,
        purpose: _request?.purpose ?? 'Field movement',
      );
      if (!mounted) return;
      if (!native.accepted) {
        await _reportCollectorStartFailure(api, r.sessionId, native);
        if (!mounted) return;
        setState(() => _reconnectNeeded = true);
        AppSnack.error(
          context,
          native.message ??
              'The trip is ready, but phone tracking did not start. Fix the phone setting and tap Reconnect phone tracking.',
        );
        await _fetch();
        return;
      }
      _reconnectNeeded = false;
      _markChanged();
      AppSnack.success(
        context,
        'Movement started. Your Android phone is now sharing this trip.',
      );
      await _fetch();
    } on DioException catch (e) {
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      if (e.response?.statusCode == 403 && code == 'consent_required') {
        // Guard BEFORE _consentThenStart — it opens a dialog on `context` synchronously (no await first),
        // so if the field employee backed out of the page while start() was in flight, calling it would
        // touch a disposed context. mounted-false → just drop (the trip wasn't started).
        if (!mounted) return;
        setState(() => _busy = false);
        return _consentThenStart();
      }
      if (!mounted) return;
      AppSnack.error(context, _friendly(code, e));
      if (e.response?.statusCode == 409) await _fetch();
    } on StateError catch (e) {
      // Pre-flight guards throw StateError with a user-grade actionable
      // message (installation identity, pending drain, account switch) —
      // never bury it under a generic toast.
      if (!mounted) return;
      AppSnack.error(context, e.message);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not start. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  // DPDP consent — if the server says consent is required, get it here then start (Phase 5).
  Future<void> _consentThenStart() async {
    final r = await showAppConfirm(
      context,
      title: 'Consent to movement tracking',
      message:
          'Starting this trip records your live GPS location as a trail so your manager can confirm '
          'the visit.\n\n'
          '• Only for this approved trip while you are on duty.\n'
          '• Collection continues if the app is backgrounded; Android keeps a persistent notification visible.\n'
          '• Visible only to you and authorized managers.\n'
          '• Location points are deleted after your employer\'s retention window (180 days by default).\n'
          '• You can withdraw consent; new server uploads are blocked immediately and the phone collector stops in-app or on its next sync.\n\n'
          'Full details are in the Privacy Policy (section 12).',
      confirmLabel: 'I agree — start',
    );
    if (!r.confirmed) return;
    if (!mounted) return;
    if (_busy) return;
    // Same latch-first rule as _start(): no concurrent preflight double-fire.
    setState(() => _busy = true);
    try {
      if (!await _ensurePhoneReady(prominentDisclosureAccepted: true)) return;
      if (!mounted) return;
      final api = context.read<MovementApi>();
      final baseUrl = context.read<ApiClient>().dio.options.baseUrl;
      await api.setConsent(true);
      final r = await api.start(widget.id);
      final native = await MovementTracker.start(
        sessionId: r.sessionId,
        baseUrl: baseUrl,
        token: r.movementToken,
        intervalMs: r.intervalMs,
        batchMax: r.batchMax,
        purpose: _request?.purpose ?? 'Field movement',
      );
      if (!mounted) return;
      if (!native.accepted) {
        await _reportCollectorStartFailure(api, r.sessionId, native);
        if (!mounted) return;
        setState(() => _reconnectNeeded = true);
        AppSnack.error(
          context,
          native.message ??
              'The trip is ready, but phone tracking did not start. Fix the phone setting and tap Reconnect phone tracking.',
        );
        await _fetch();
        return;
      }
      _reconnectNeeded = false;
      _markChanged();
      AppSnack.success(
        context,
        'Movement started. Your Android phone is now sharing this trip.',
      );
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(context, _friendly(code, e));
    } on StateError catch (e) {
      if (!mounted) return;
      AppSnack.error(context, e.message);
    } catch (_) {
      if (!mounted) return;
      AppSnack.error(context, 'Could not start. Please try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _complete() async {
    final r = await showAppConfirm(
      context,
      title: 'Complete this movement?',
      message: 'This ends the trip and stops tracking.',
      confirmLabel: 'Complete',
    );
    if (!mounted) return;
    final sessionId = _trail?.session?.id;
    if (r.confirmed && sessionId != null) {
      if (_busy) return;
      setState(() => _busy = true);
      try {
        final result = await context
            .read<MovementLifecycleCoordinator>()
            .completeActiveMovement(requestId: widget.id, sessionId: sessionId);
        if (!mounted) return;
        if (!result.allowed) {
          AppSnack.error(
            context,
            result.message ??
                'The movement could not be ended safely. Please try again.',
          );
          return;
        }
        if (!result.serverRecorded) {
          AppSnack.warning(
            context,
            result.message ??
                'Phone tracking stopped safely. The movement will finish when the phone reconnects.',
            title: 'Completion saved',
          );
          return;
        }
        _markChanged();
        AppSnack.success(
          context,
          result.drainPending
              ? 'Movement completed. Saved points are finishing their final upload.'
              : 'Movement completed',
        );
        await _fetch();
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    }
  }

  Future<bool> _ensurePhoneReady({
    bool prominentDisclosureAccepted = false,
  }) async {
    if (!MovementTracker.isAndroidSupported) {
      // Not a failure — this browser simply cannot run the GPS collector.
      if (mounted) {
        AppSnack.warning(
          context,
          'Open the Anvatrix app on your Android phone, go to My trips → this '
          'trip, and tap Start trip on phone.',
          title: 'Start from your phone',
        );
      }
      return false;
    }
    var readiness = await MovementTracker.preflight();
    if (!mounted) return false;
    final needsPermissionFlow =
        !readiness.isReady ||
        !readiness.preciseLocationGranted ||
        !readiness.backgroundLocationGranted;
    if (needsPermissionFlow) {
      if (!prominentDisclosureAccepted) {
        final disclosure = await showAppConfirm(
          context,
          title: MovementTracker.locationDisclosureTitle,
          message: MovementTracker.locationDisclosureMessage,
          confirmLabel: 'Continue to Android',
        );
        if (!disclosure.confirmed || !mounted) return false;
      }
      readiness = await MovementTracker.requestPermissions(
        prominentDisclosureAccepted: true,
      );
      if (!mounted) return false;
    }
    if (readiness.isReady && readiness.preciseLocationGranted) {
      if (!readiness.backgroundLocationGranted) {
        AppSnack.warning(
          context,
          readiness.message ??
              'Tracking can continue. After a reboot, tap the recovery notification to resume.',
        );
      }
      return true;
    }
    if (readiness.isReady) {
      AppSnack.error(
        context,
        'Enable precise location for Anvatrix, then try again.',
      );
      return false;
    }
    final message = switch (readiness.status) {
      MovementTrackingReadinessStatus.permissionDenied =>
        'Allow precise location permission for Anvatrix, then try again.',
      MovementTrackingReadinessStatus.notificationDenied =>
        'Allow Anvatrix notifications so Android can show the live-tracking indicator, then try again.',
      MovementTrackingReadinessStatus.locationDisabled =>
        'Turn on phone Location (GPS), then try again.',
      MovementTrackingReadinessStatus.prominentDisclosureRequired =>
        'Review and accept the active-trip location disclosure first.',
      MovementTrackingReadinessStatus.permissionRequestInProgress =>
        'Finish the Android permission request, then try again.',
      MovementTrackingReadinessStatus.backgroundLocationDenied ||
      MovementTrackingReadinessStatus.backgroundLocationSettingsRequired =>
        readiness.message ??
            'Background recovery is unavailable. You can continue with tap-to-resume recovery.',
      MovementTrackingReadinessStatus.bridgeUnavailable =>
        'Update the Anvatrix Android app before starting live tracking.',
      MovementTrackingReadinessStatus.unsupportedPlatform =>
        'Live tracking starts only from the Anvatrix Android app.',
      _ =>
        readiness.message ??
            'The phone is not ready for live tracking. Check Location and try again.',
    };
    AppSnack.error(context, message);
    return false;
  }

  Future<void> _reconnect() async {
    if (_busy) return;
    // Same latch-first rule as _start(): no concurrent preflight double-fire.
    setState(() => _busy = true);
    try {
      if (!await _ensurePhoneReady()) return;
      if (!mounted) return;
      final api = context.read<MovementApi>();
      final baseUrl = context.read<ApiClient>().dio.options.baseUrl;
      final r = await api.start(widget.id);
      final native = await MovementTracker.start(
        sessionId: r.sessionId,
        baseUrl: baseUrl,
        token: r.movementToken,
        intervalMs: r.intervalMs,
        batchMax: r.batchMax,
        purpose: _request?.purpose ?? 'Field movement',
      );
      if (!mounted) return;
      if (!native.accepted) {
        await _reportCollectorStartFailure(api, r.sessionId, native);
        if (!mounted) return;
        setState(() => _reconnectNeeded = true);
        AppSnack.error(
          context,
          native.message ?? 'Phone tracking could not reconnect. Try again.',
        );
        return;
      }
      _reconnectNeeded = false;
      _markChanged();
      AppSnack.success(context, 'Phone tracking reconnected.');
      await _fetch();
    } on DioException catch (e) {
      if (!mounted) return;
      final code = e.response?.data is Map
          ? (e.response!.data as Map)['error']?.toString()
          : null;
      AppSnack.error(context, _friendly(code, e));
      if (e.response?.statusCode == 409) await _fetch();
    } on StateError catch (e) {
      if (!mounted) return;
      AppSnack.error(context, e.message);
    } catch (_) {
      if (mounted) {
        AppSnack.error(
          context,
          'Phone tracking could not reconnect. Try again.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _reportCollectorStartFailure(
    MovementApi api,
    String sessionId,
    MovementTrackingStartResult result,
  ) async {
    final code = result.startFailedWireCode;
    if (code == null) return;
    try {
      await api.reportCollectorStartFailed(sessionId, code: code);
    } catch (_) {
      // Guarded and idempotent server reconciliation retries on the next app
      // resume; failure reporting must not mask the actionable phone message.
    }
  }

  Future<void> _forceStop() async {
    final r = await showAppConfirm(
      context,
      title: 'Force-stop this movement?',
      message:
          'Use this only in an emergency. It ends the trip and revokes the device’s tracking.',
      confirmLabel: 'Force-stop',
      danger: true,
    );
    // Manager force-stop runs on the manager's device (no collector there → stop() is a no-op); the
    // employee's collector self-stops on its next 401. Still call stop() for the self-force-stop edge.
    if (r.confirmed) {
      await _run((api) => api.forceStop(widget.id), 'Movement force-stopped');
    }
  }

  Future<void> _review() async {
    final r = await showAppConfirm(
      context,
      title: 'Mark this movement reviewed',
      message:
          '${_request?.employeeName ?? 'Employee'} · ${_request?.purpose ?? ''}',
      confirmLabel: 'Mark reviewed',
      requireNote: true,
      noteLabel: 'Review note',
      noteHint: 'Anything to record about this trip…',
    );
    if (r.confirmed) {
      await _run(
        (api) => api.review(widget.id, note: r.note),
        'Marked reviewed',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // As a side-sheet the page keeps its own compact close-X chrome; as a full route it adopts the
    // shared app shell (sidebar + topbar). Deep links (/app/movement/:id) always use the full route.
    if (widget.inSheet) {
      return AppSideSheetScaffold(
        title: 'Movement',
        onClose: () => Navigator.of(context).maybePop(_changed),
        body: _body(context),
      );
    }
    final currentUser = context.watch<AppState>().currentUser;
    final role = currentUser?.role ?? '';
    final ownTrip = _request?.requestedByUserId == currentUser?.id;
    final managerSurface =
        const {'super_admin', 'admin', 'manager'}.contains(role) && !ownTrip;
    return AppShell(
      activeNav: managerSurface ? 'movement-live' : 'movement-my',
      // Trip details only open from a widget (queue/list/live rows) — Back
      // pops to that exact origin; a cold deep link falls back to the matching
      // movement surface (§4.7).
      showBack: true,
      backFallback: managerSurface ? '/app/movement/live' : '/app/movement/my',
      child: Builder(builder: _body),
    );
  }

  Widget _body(BuildContext context) {
    if (_loading) return const BrandLoadingView();
    if (_error != null) return AppErrorState(message: _error!, onRetry: _fetch);
    final req = _request!;
    final session = _trail?.session;
    final points = _trail?.points ?? const <MovementTrailPoint>[];

    final me = context.read<AppState>().currentUser;
    final myId = me?.id;
    final role = me?.role ?? '';
    final isOwner = req.requestedByUserId == myId;
    final isManager =
        role == 'super_admin' || role == 'admin' || role == 'manager';
    final hasActive = session != null && session.isActive;

    final canStart = isOwner && req.status == 'approved' && session == null;
    final canComplete = isOwner && hasActive;
    final canReconnect = isOwner && hasActive && _reconnectNeeded;
    final canForceStop = isManager && !isOwner && hasActive;
    final canReview =
        isManager &&
        !isOwner &&
        session != null &&
        !session.isActive &&
        session.reviewedAt == null;
    final action = _actionBar(
      canStart: canStart,
      canComplete: canComplete,
      canReconnect: canReconnect,
      canForceStop: canForceStop,
      canReview: canReview,
    );

    return Column(
      children: [
        Expanded(
          child: RefreshIndicator(
            onRefresh: _fetch,
            child: ListView(
              physics: const AlwaysScrollableScrollPhysics(),
              // The page-level gutter is the W4 workforce body (`D-401`). The
              // list spends nothing of its own: the header owns the top pad and
              // the section gap below it, the body owns the bottom pad, and both
              // share one gutter so they line up.
              //
              // This screen's only frames are at 390 (`505:2548` light /
              // `505:2672` dark), so the MOBILE row (16/16/16/12 — byte-identical
              // to the `EdgeInsets.all(AppSpacing.lg)` + `SizedBox(md)` this
              // replaces) is the frame-backed one. The wide rows are the wave's
              // measured 28/24/16 convention rather than a frame, which is the
              // right call because the route really does open in a desktop window
              // inside the nav shell, where a 16px gutter would sit wrong beside
              // every other adopted screen.
              padding: EdgeInsets.zero,
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 720),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          key: movementDetailHeaderKey,
                          padding: context.workforceHeaderPadding,
                          child: const MovementPageHeader(
                            title: 'Trip details',
                            icon: Icons.route_outlined,
                          ),
                        ),
                        Padding(
                          key: movementDetailBodyKey,
                          padding: context.workforceBodyPadding,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              MovementWorkspaceNav(
                                active: isOwner
                                    ? 'movement-my'
                                    : 'movement-live',
                              ),
                              const SizedBox(height: AppSpacing.md),
                              MovementWorkflowStrip(
                                currentStep: _workflowStep(req, session),
                                failed:
                                    req.status == 'rejected' ||
                                    req.status == 'cancelled' ||
                                    session?.status == 'force_stopped',
                              ),
                              const SizedBox(height: AppSpacing.lg),
                              _headerCard(context, req, session, isOwner),
                              const SizedBox(height: AppSpacing.lg),
                              if (session != null) ...[
                                MovementTrailMap(
                                  branchLat: session.branchLat,
                                  branchLng: session.branchLng,
                                  points: points,
                                  routePoints: _trail?.routePoints ?? const [],
                                  routeSegments:
                                      _trail?.routeSegments ?? const [],
                                  stops: [
                                    for (final e
                                        in (_trail?.activity ??
                                            const <MovementActivityEvent>[]))
                                      if (e.type == 'stop' &&
                                          e.lat != null &&
                                          e.lng != null)
                                        (
                                          lat: e.lat!,
                                          lng: e.lng!,
                                          isLong: e.isLong,
                                        ),
                                  ],
                                  isActive: session.isActive,
                                  expectedIntervalS:
                                      _trail?.expectedIntervalS ?? 5,
                                  interactive:
                                      MediaQuery.sizeOf(context).width >= 1024,
                                ),
                                const SizedBox(height: AppSpacing.lg),
                                _statsCard(session),
                                if (isOwner &&
                                    session.isActive &&
                                    _collectorSetupNeedsAction) ...[
                                  const SizedBox(height: AppSpacing.lg),
                                  _phoneReadinessCallout(),
                                ],
                                if (_trail?.integrity.needsReview == true) ...[
                                  const SizedBox(height: AppSpacing.lg),
                                  _integrityCallout(_trail!.integrity),
                                ],
                                if ((_trail?.activity ?? const [])
                                    .isNotEmpty) ...[
                                  const SizedBox(height: AppSpacing.lg),
                                  _timelineHeader(context, session),
                                  const SizedBox(height: AppSpacing.md),
                                  MovementTimeline(
                                    events: _trail?.activity ?? const [],
                                  ),
                                ],
                              ] else ...[
                                _notStartedCard(req),
                                if (canStart && _readinessAttempted) ...[
                                  const SizedBox(height: AppSpacing.lg),
                                  _startReadinessCard(),
                                ],
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        ?action,
      ],
    );
  }

  Widget _headerCard(
    BuildContext context,
    MovementRequest req,
    MovementSession? session,
    bool isOwner,
  ) {
    final colors = context.colors;
    final status = session?.completionReviewRequired == true
        ? 'review_required'
        : session?.isActive == true
        ? session!.collectorState
        : session?.status ?? req.status;
    final style = _statusStyle(status, colors);
    return Container(
      clipBehavior: Clip.antiAlias,
      decoration: movementClayDecoration(context, accent: style.color),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 4,
            child: DecoratedBox(decoration: BoxDecoration(color: style.color)),
          ),
          Padding(
            padding: const EdgeInsets.all(AppSpacing.lg),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Text(
                        req.purpose,
                        style: TextStyle(
                          color: colors.textPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          height: 1.25,
                        ),
                      ),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    AppChip(label: style.label, variant: style.variant),
                  ],
                ),
                if (!isOwner) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Row(
                    children: [
                      if ((req.employeeCode ?? '').trim().isNotEmpty) ...[
                        EmployeeCodeChip(req.employeeCode, dense: true),
                        const SizedBox(width: AppSpacing.sm),
                      ],
                      Flexible(
                        child: Text(
                          req.employeeName ?? 'Employee',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: colors.textSecondary,
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: AppSpacing.md),
                if ((req.plannedDestination ?? '').trim().isNotEmpty)
                  _kv('Destination', req.plannedDestination!.trim()),
                if (req.plannedStartAt != null)
                  _kv('Planned departure', formatDateTime(req.plannedStartAt!)),
                if (req.plannedEndAt != null)
                  _kv('Expected return', formatDateTime(req.plannedEndAt!)),
                if (req.createdAt != null)
                  _kv('Requested', formatDateTime(req.createdAt!)),
                if ((req.branchName ?? '').trim().isNotEmpty)
                  _kv('Branch', req.branchName!.trim()),
                if ((req.decisionNote ?? '').trim().isNotEmpty)
                  _kv('Approver note', req.decisionNote!.trim()),
                if ((session?.completionNote ?? '').trim().isNotEmpty)
                  _kv('Completion note', session!.completionNote!.trim()),
                if ((session?.reviewNote ?? '').trim().isNotEmpty)
                  _kv('Review note', session!.reviewNote!.trim()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _notStartedCard(MovementRequest req) {
    final colors = context.colors;
    final approved = req.status == 'approved';
    return MovementClayCard(
      padding: const EdgeInsets.all(AppSpacing.lg),
      accent: approved ? AppColors.primary : AppColors.warning,
      child: Row(
        children: [
          Icon(
            approved
                ? Icons.play_circle_outline_rounded
                : Icons.hourglass_empty_rounded,
            color: colors.textSecondary,
          ),
          const SizedBox(width: AppSpacing.md),
          Expanded(
            child: Text(
              approved
                  ? 'Approved — not started yet. Tap Start when you leave the branch (tracking runs on your phone).'
                  : 'Tracking begins once this request is approved and you start the trip.',
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// Pre-start readiness — the three facts Start needs (on duty, consent,
  /// phone), each with an honest status chip and, when actionable, a tap-through.
  Widget _startReadinessCard() {
    final colors = context.colors;
    final rows = <Widget>[
      _dutyReadinessRow(),
      _consentReadinessRow(),
      _phoneReadinessRow(),
    ];
    return MovementClayCard(
      padding: const EdgeInsets.all(AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                Icons.checklist_rounded,
                size: 18,
                color: colors.textSecondary,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  'Start readiness',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: colors.textPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) Divider(height: AppSpacing.lg, color: colors.softBorder),
            rows[i],
          ],
        ],
      ),
    );
  }

  Widget _dutyReadinessRow() {
    final today = _dutyToday;
    final (chip, variant, detail, toAttendance) = switch (today?.state) {
      'punched_in' => ('Punched in', AppChipVariant.success, null, false),
      // A break keeps the attendance row OPEN, so the server accepts Start —
      // the row must not claim a resume-first precondition that doesn't exist.
      'on_break' => (
        'Day open',
        AppChipVariant.success,
        "You're on a break — you can still start this trip.",
        false,
      ),
      'not_punched_in' => (
        'Punch in first',
        AppChipVariant.warning,
        'Punch in at your branch, then start this trip.',
        true,
      ),
      'punched_out' => (
        'Day ended',
        AppChipVariant.warning,
        'Tracking needs an open shift — this trip can start tomorrow.',
        false,
      ),
      _ => ('Could not check', AppChipVariant.neutral, null, false),
    };
    return _readinessRow(
      icon: Icons.fingerprint_rounded,
      label: 'On duty',
      chipLabel: chip,
      variant: variant,
      detail: detail,
      onTap: toAttendance ? _openAttendanceForDuty : null,
    );
  }

  /// §4.7: PUSH with a validated source so the trip stays in history and the
  /// attendance page renders the in-body context back. In-sheet, close the
  /// sheet first so the route never opens behind the modal.
  Future<void> _openAttendanceForDuty() async {
    final router = GoRouter.of(context);
    if (widget.inSheet) {
      await Navigator.of(context).maybePop(_changed);
    }
    router.push(withNavSource('/app/attendance', 'movement-my'));
  }

  Widget _consentReadinessRow() {
    final consent = _consent;
    final (chip, variant, detail) = switch (consent) {
      (consented: true, available: true) => (
        'Active',
        AppChipVariant.success,
        null,
      ),
      (consented: false, available: true) => (
        'Asked at Start',
        AppChipVariant.warning,
        'You review and give tracking consent when you tap Start.',
      ),
      (consented: _, available: false) => (
        'Setup incomplete',
        AppChipVariant.danger,
        'Ask an admin to finish the DPDP consent migration.',
      ),
      null => ('Could not check', AppChipVariant.neutral, null),
    };
    return _readinessRow(
      icon: Icons.privacy_tip_outlined,
      label: 'Tracking consent',
      chipLabel: chip,
      variant: variant,
      detail: detail,
    );
  }

  Widget _phoneReadinessRow() {
    if (!MovementTracker.isAndroidSupported) {
      return _readinessRow(
        icon: Icons.smartphone_rounded,
        label: 'Phone tracking',
        chipLabel: 'Android app',
        variant: AppChipVariant.neutral,
        detail: 'Open this trip in the Anvatrix Android app to start tracking.',
      );
    }
    final phone = _phonePreflight;
    if (phone == null) {
      return _readinessRow(
        icon: Icons.smartphone_rounded,
        label: 'Phone tracking',
        chipLabel: 'Could not check',
        variant: AppChipVariant.neutral,
      );
    }
    if (phone.isReady && phone.preciseLocationGranted) {
      return _readinessRow(
        icon: Icons.smartphone_rounded,
        label: 'Phone tracking',
        chipLabel: 'Ready',
        variant: AppChipVariant.success,
      );
    }
    // Unified badge vocabulary (owner redesign 23-Jul-2026): Allowed/Required
    // for permissions, On/Off for the GPS provider, Ready for the whole row —
    // the imperative action lives in the detail line, never the chip.
    final (chip, detail) = switch (phone.status) {
      MovementTrackingReadinessStatus.locationDisabled => (
        'Off',
        'Turn on phone Location, then come back and tap Start.',
      ),
      MovementTrackingReadinessStatus.permissionDenied => (
        'Required',
        'Precise location permission is requested when you tap Start.',
      ),
      MovementTrackingReadinessStatus.notificationDenied => (
        'Required',
        'Android needs notifications to show the live-tracking indicator.',
      ),
      _ => (
        'Required',
        phone.message ?? 'Check phone Location settings, then tap Start.',
      ),
    };
    return _readinessRow(
      icon: Icons.smartphone_rounded,
      label: 'Phone tracking',
      chipLabel: chip,
      variant: AppChipVariant.warning,
      detail: detail,
      onTap: _openMovementAppSettings,
    );
  }

  Widget _readinessRow({
    required IconData icon,
    required String label,
    required String chipLabel,
    required AppChipVariant variant,
    String? detail,
    VoidCallback? onTap,
  }) {
    final colors = context.colors;
    // Detail spans the FULL card width below the label/chip line — squeezed
    // beside the chip it truncated the actionable instruction at 320/360px.
    final row = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(icon, size: 20, color: colors.textSecondary),
            const SizedBox(width: AppSpacing.md),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: colors.textPrimary,
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
            const SizedBox(width: AppSpacing.sm),
            AppChip(label: chipLabel, variant: variant),
            if (onTap != null) ...[
              const SizedBox(width: AppSpacing.xs),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: colors.textSecondary,
              ),
            ],
          ],
        ),
        if (detail != null)
          Padding(
            padding: const EdgeInsets.only(
              left: 20 + AppSpacing.md,
              top: AppSpacing.xs,
            ),
            child: Text(
              detail,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
      ],
    );
    if (onTap == null) return row;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(AppRadius.sm),
        onTap: onTap,
        child: row,
      ),
    );
  }

  Widget _statsCard(MovementSession s) {
    final trail = _trail;
    final derivedGaps = trail == null
        ? 0
        : MovementRouteSegmenter.build(
            trail.points,
            expectedIntervalS: trail.expectedIntervalS,
          ).gaps.length;
    final gapCount = trail?.gapCount ?? derivedGaps;
    final coverage = trail?.coveragePercent?.clamp(0, 100);
    return StatGrid(
      children: [
        StatTile(
          label: 'Distance',
          value: _distance(_trail?.routeDistanceM ?? s.distanceM),
          color: AppColors.accentBlue,
          icon: Icons.route_outlined,
        ),
        StatTile(
          label: 'Duration',
          value: _duration(s),
          color: AppColors.accentViolet,
          icon: Icons.timer_outlined,
        ),
        StatTile(
          label: 'GPS points',
          value: '${s.pointCount}',
          color: AppColors.secondary,
          icon: Icons.place_outlined,
        ),
        if (coverage != null || gapCount > 0)
          StatTile(
            label: coverage == null ? 'GPS gaps' : 'GPS coverage',
            value: coverage == null
                ? '$gapCount'
                : '${_percent(coverage)} · $gapCount ${gapCount == 1 ? 'gap' : 'gaps'}',
            color: gapCount > 0 ? AppColors.warning : AppColors.success,
            icon: gapCount > 0
                ? Icons.signal_wifi_connected_no_internet_4_rounded
                : Icons.gps_fixed_rounded,
          ),
        if (s.maxDistanceFromBranchM != null)
          StatTile(
            label: 'Farthest',
            value: _distance(s.maxDistanceFromBranchM!),
            color: AppColors.tertiary,
            icon: Icons.social_distance_outlined,
          ),
        if (s.lastPointAt != null)
          StatTile(
            label: 'Last update',
            value: formatTime(s.lastPointAt!),
            color: AppColors.success,
            icon: Icons.update_rounded,
          ),
      ],
    );
  }

  Widget _timelineHeader(BuildContext context, MovementSession s) {
    final colors = context.colors;
    final timelineInk = context.isHrmsClay
        ? context.hrmsClay.semanticInk(
            AppColors.primary,
            background: context.hrmsClay.porcelain,
          )
        : AppColors.primary;
    final startedDate = s.startedAt == null ? '' : formatDate(s.startedAt);
    return Row(
      children: [
        Icon(Icons.timeline_rounded, size: 18, color: timelineInk),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            'Timeline',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: colors.textPrimary,
              fontSize: 16,
              fontWeight: FontWeight.w900,
            ),
          ),
        ),
        if (startedDate.isNotEmpty) ...[
          const SizedBox(width: AppSpacing.sm),
          Flexible(
            child: Text(
              startedDate,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.right,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _integrityCallout(MovementRouteIntegrity integrity) {
    final facts = <String>[
      if (integrity.mockPointCount > 0)
        '${integrity.mockPointCount} mock-provider ${integrity.mockPointCount == 1 ? 'fix' : 'fixes'}',
      if (integrity.impossibleJumpCount > 0)
        '${integrity.impossibleJumpCount} implausible ${integrity.impossibleJumpCount == 1 ? 'jump' : 'jumps'}',
      if (integrity.lowAccuracyPointCount > 0)
        '${integrity.lowAccuracyPointCount} low-accuracy ${integrity.lowAccuracyPointCount == 1 ? 'fix' : 'fixes'}',
    ];
    return MovementNextAction(
      title: 'Location integrity needs review',
      message:
          '${facts.join(' · ')}. These are quality indicators, not proof of spoofing.',
      icon: Icons.fact_check_outlined,
      accent: AppColors.warning,
    );
  }

  bool get _collectorSetupNeedsAction {
    final health = _collectorHealth;
    return health?.batteryOptimizationIgnored == false ||
        health?.backgroundRestricted == true ||
        health?.backgroundLocationGranted == false ||
        health?.providerEnabled == false ||
        health?.queueHighWater == true;
  }

  Widget _phoneReadinessCallout() {
    final health = _collectorHealth;
    final appSettingsNeeded =
        health?.providerEnabled == false ||
        health?.backgroundLocationGranted == false;
    final batterySettingsNeeded =
        health?.batteryOptimizationIgnored == false ||
        health?.backgroundRestricted == true;
    final messages = <String>[
      if (health?.providerEnabled == false) 'Turn on phone Location (GPS).',
      if (health?.backgroundLocationGranted == false)
        'Allow background location for automatic recovery after reboot; otherwise tap the recovery notification.',
      if (health?.batteryOptimizationIgnored == false ||
          health?.backgroundRestricted == true)
        'Set Anvatrix battery usage to Unrestricted so screen-off fixes are not delayed.',
      if (health?.queueHighWater == true)
        'The encrypted offline queue is nearly full; connect this phone to the internet before collection pauses.',
    ];
    return MovementNextAction(
      title: 'Phone setup needs attention',
      message: messages.join(' '),
      icon: Icons.phonelink_setup_rounded,
      accent: AppColors.warning,
      action: !appSettingsNeeded && !batterySettingsNeeded
          ? null
          // Owner ask 22-Aug-2026: one action row (icon-only on a phone), never stacked.
          : AppActionRow(
              items: [
                if (appSettingsNeeded)
                  AppActionItem(
                    label: 'App settings',
                    icon: Icons.settings_outlined,
                    onPressed: _openMovementAppSettings,
                  ),
                if (batterySettingsNeeded)
                  AppActionItem(
                    label: 'Battery settings',
                    icon: Icons.battery_saver_outlined,
                    onPressed: _openMovementBatterySettings,
                  ),
                if (batterySettingsNeeded)
                  AppActionItem(
                    label: 'Auto-start',
                    icon: Icons.restart_alt_rounded,
                    variant: AppButtonVariant.tertiary,
                    onPressed: _openMovementAutostartSettings,
                  ),
              ],
            ),
    );
  }

  Future<void> _openMovementAppSettings() async {
    final opened = await context.read<CallLogBridge>().openAppSettings();
    if (mounted && !opened) {
      AppSnack.warning(context, 'Open Android Settings → Apps → Anvatrix.');
    }
  }

  Future<void> _openMovementBatterySettings() async {
    final bridge = context.read<CallLogBridge>();
    final opened = await bridge.openBatteryOptimizationSettings();
    if (!opened) await bridge.openAppSettings();
  }

  Future<void> _openMovementAutostartSettings() async {
    final bridge = context.read<CallLogBridge>();
    final opened = await bridge.openOemAutostartSettings();
    if (!opened) await bridge.openAppSettings();
  }

  Widget _kv(String label, String value) {
    final colors = context.colors;
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 120,
            child: Text(
              label,
              style: TextStyle(
                color: colors.textSecondary,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                color: colors.textPrimary,
                fontSize: 13,
                fontWeight: FontWeight.w600,
                height: 1.3,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget? _actionBar({
    required bool canStart,
    required bool canComplete,
    required bool canReconnect,
    required bool canForceStop,
    required bool canReview,
  }) {
    final buttons = <Widget>[];
    if (canStart) {
      buttons.add(
        AppButton(
          label: 'Start trip on phone',
          icon: Icons.play_arrow_rounded,
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: _busy,
          onPressed: _busy ? null : _start,
        ),
      );
    }
    if (canReconnect) {
      buttons.add(
        AppButton(
          label: 'Reconnect phone tracking',
          icon: Icons.sync_rounded,
          variant: AppButtonVariant.secondary,
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: _busy,
          onPressed: _busy ? null : _reconnect,
        ),
      );
    }
    if (canComplete) {
      buttons.add(
        AppButton(
          label: 'Complete',
          icon: Icons.flag_rounded,
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: _busy,
          onPressed: _busy ? null : _complete,
        ),
      );
    }
    if (canForceStop) {
      buttons.add(
        AppButton(
          label: 'Force-stop',
          icon: Icons.stop_circle_outlined,
          variant: AppButtonVariant.danger,
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: _busy,
          onPressed: _busy ? null : _forceStop,
        ),
      );
    }
    if (canReview) {
      buttons.add(
        AppButton(
          label: 'Mark reviewed',
          icon: Icons.rate_review_outlined,
          variant: AppButtonVariant.secondary,
          fullWidth: true,
          keepLabelOnMobile: true,
          loading: _busy,
          onPressed: _busy ? null : _review,
        ),
      );
    }
    if (buttons.isEmpty) return null;
    final colors = context.colors;
    return HrmsClayControlBar(
      safeBottom: true,
      fallbackBorderColor: colors.softBorder,
      padding: const EdgeInsets.all(AppSpacing.md),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < buttons.length; i++) ...[
                if (i > 0) const SizedBox(height: AppSpacing.sm),
                buttons[i],
              ],
            ],
          ),
        ),
      ),
    );
  }

  // ── formatting ────────────────────────────────────────────────────────────────────
  int _workflowStep(MovementRequest request, MovementSession? session) {
    if (session != null && !session.isActive) return 3;
    if (session?.isActive == true || request.status == 'approved') return 2;
    return 1;
  }

  static String _distance(int m) =>
      m >= 1000 ? '${(m / 1000).toStringAsFixed(1)} km' : '$m m';

  static String _percent(num value) {
    final rounded = value.toDouble();
    return '${rounded == rounded.roundToDouble() ? rounded.toStringAsFixed(0) : rounded.toStringAsFixed(1)}%';
  }

  String _duration(MovementSession session) {
    if (session.startedAt == null) return '—';
    final seconds = elapsedSessionSeconds(
      startedAt: session.startedAt,
      endedAt: session.endedAt,
      now: _serverNow,
      authoritativeSeconds: _trail?.durationS,
    );
    return formatElapsedMinutes(seconds);
  }

  _MvStatusStyle _statusStyle(String status, AppPalette colors) {
    switch (status) {
      case 'collector_pending':
        return const _MvStatusStyle(
          AppColors.warning,
          'Starting phone tracking',
          AppChipVariant.warning,
        );
      case 'running':
        return const _MvStatusStyle(
          AppColors.success,
          'Live',
          AppChipVariant.success,
        );
      case 'degraded':
        return const _MvStatusStyle(
          AppColors.warning,
          'Tracking degraded',
          AppChipVariant.warning,
        );
      case 'failed':
        return const _MvStatusStyle(
          AppColors.error,
          'Phone tracking failed',
          AppChipVariant.danger,
        );
      case 'stopped':
        return _MvStatusStyle(
          colors.textSecondary,
          'Tracking stopped',
          AppChipVariant.neutral,
        );
      case 'active':
        return const _MvStatusStyle(
          AppColors.warning,
          'Starting phone tracking',
          AppChipVariant.warning,
        );
      case 'completed':
      case 'auto_completed':
        return const _MvStatusStyle(
          AppColors.success,
          'Completed',
          AppChipVariant.success,
        );
      case 'review_required':
        return const _MvStatusStyle(
          AppColors.warning,
          'Awaiting review',
          AppChipVariant.warning,
        );
      case 'force_stopped':
        return const _MvStatusStyle(
          AppColors.error,
          'Force-stopped',
          AppChipVariant.danger,
        );
      case 'approved':
        return const _MvStatusStyle(
          AppColors.success,
          'Approved',
          AppChipVariant.success,
        );
      case 'pending':
        return const _MvStatusStyle(
          AppColors.warning,
          'Pending review',
          AppChipVariant.warning,
        );
      case 'rejected':
        return const _MvStatusStyle(
          AppColors.error,
          'Rejected',
          AppChipVariant.danger,
        );
      case 'cancelled':
        return _MvStatusStyle(
          colors.textSecondary,
          'Cancelled',
          AppChipVariant.neutral,
        );
      default:
        return _MvStatusStyle(
          colors.textSecondary,
          'Processing',
          AppChipVariant.neutral,
        );
    }
  }
}

class _MvStatusStyle {
  const _MvStatusStyle(this.color, this.label, this.variant);
  final Color color;
  final String label;
  final AppChipVariant variant;
}
